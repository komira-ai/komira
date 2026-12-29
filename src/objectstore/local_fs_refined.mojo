# =============================================================================
# objectstore/local_fs_refined.mojo
#   The refining verbs (refined_store.mojo) of LocalFsConditionalStore.
# =============================================================================
#
# `LocalFsConditionalStore` forwards each refining verb to a function here,
# with its root directory. The layout under the root:
#
#   <root>/<flat-encoded key>      an object (local_fs_conditional_store.mojo)
#   <root>/%staging/<nonce>        a body being written, not yet an object
#   <root>/%uploads/<id>/key       the key an open multipart upload is for
#   <root>/%uploads/<id>/part-<n>  part <n> of that upload
#
# No key encodes to `%staging` or `%uploads` (the encoder writes `%` only as
# `%XX` with two hex digits), and a listing reads regular files only, so
# neither directory is ever an object, listed or read.
#
# BODIES IN CHUNKS. A streamed write copies its body, one buffer of
# `chunk_bytes` at a time, into a file under `%staging`, synced, then makes
# it the object in one step: `link(2)` for a create (EEXIST is
# ALREADY_EXISTS, and an object is never replaced), `rename(2)` otherwise. A
# body that raises leaves no object and no staged file. A streamed read
# reads the object's file through one buffer of `chunk_bytes` from one open
# descriptor, so the bytes and the etag are those of one object even when a
# rename replaces it meanwhile; it reads the whole file, as `head` does,
# because the etag is a hash of every byte (an FNV-1a-64 hex, the same one
# `_content_etag` gives).
#
# THE WINDOW. An `if_match` write and `delete_if_match` read the etag, then
# act: two steps, the window the store's `If-Match` write already has (its
# module header says why that is enough for one process). A create is one
# step (`link(2)`).
#
# USER METADATA. An object is a plain file, with nowhere to keep user
# metadata, so `put_stream` and `create_upload` refuse a non-empty one with
# NOT_IMPLEMENTED before they stage or create anything (`_refuse_metadata`),
# and `head` answers none.
#
# KEYS. A key whose encoded file name is longer than NAME_MAX_BYTES cannot be
# held: a write of one raises INVALID_KEY, a read or delete of one NOT_FOUND
# (no object can have it).
#
# FFI-BOUNDARY: the calls go to `_objectstore_shim.c`, which reads errno right
# after the failing call and allocates nothing. The descriptor from
# `komira_objstore_open_for_read` is owned by the function that opened it and
# closed by `komira_objstore_close` on every path (a `finally`). Every pointer
# passed is a local out-param or a local `List`'s buffer, valid for the
# synchronous call only; C keeps none.
# =============================================================================

from std.ffi import external_call

from libc.posix_io import RawWriteFd

from objectstore.local_fs_conditional_store import (
    _FNV1A_64_OFFSET_BASIS,
    _FNV1A_64_PRIME,
    _decode_fname_to_key,
    _encode_key_to_fname,
    _hex_nibble,
    _is_temp_fname,
    _list_dir_fnames,
    _unique_suffix,
    _write_atomic,
)
from objectstore.local_fs_file_read import (
    _STAGE_OPEN,
    _STAGE_READ,
    _eexist,
    _enoent,
    _errno_name,
    _io_error,
    _object_file_present,
    _read_whole_file,
    _remove_object_file,
    _root_is_listable,
)
from objectstore.path import Path
from objectstore.refined_store import (
    ChunkSink,
    ChunkSource,
    CompletedPart,
    ListCursor,
    ListPage,
    UploadId,
    check_chunk_bytes,
    check_completed_order,
    check_part_number,
    check_source_count,
    page_of,
    resolve_window,
    starts_with,
)
from objectstore.types import GetRange, ObjectMeta, StoreError, WritePrecondition
from objectstore.user_metadata import PutOptions


comptime NAME_MAX_BYTES = 255
"""The longest file name an object may have (NAME_MAX on Linux and macOS)."""

comptime _STAGING_DIR = "%staging"
comptime _UPLOADS_DIR = "%uploads"
comptime _SCAN_CHUNK = 65536
"""The buffer of a read the caller gives no chunk size for (a hash of a
file to learn its etag, a copy of one file into another)."""


# =============================================================================
# Hashing and file primitives
# =============================================================================


def _fnv_update[o: Origin](h: UInt64, bytes: Span[UInt8, o]) -> UInt64:
    var x = h
    for i in range(len(bytes)):
        x = x ^ UInt64(Int(bytes[i]))
        x = x * _FNV1A_64_PRIME
    return x


def _etag_of(h: UInt64) -> String:
    """The quoted hex of an FNV-1a-64 state, as `_content_etag` writes it."""
    var out = String('"')
    var shift = 60
    while shift >= 0:
        out += _hex_nibble(Int((h >> UInt64(shift)) & UInt64(0xF)))
        shift -= 4
    out += '"'
    return out^


def _errno_error(call: String, path: String, e: Int32) -> Error:
    return Error(
        "LocalFsConditionalStore: " + call + " of '" + path + "' failed with errno "
        + String(Int(e)) + " (" + _errno_name(e) + ")"
    )


@fieldwise_init
struct _OpenFile(Copyable, Movable):
    var fd: Int32
    var size: Int64


def _open_for_read(path: String) raises -> Optional[_OpenFile]:
    """Open `path` to read; nothing if it does not exist (ENOENT). Any other
    failure raises the store's I/O error. The caller closes the fd."""
    var p = path
    var fd = Int32(-1)
    var size = Int64(0)
    var stage = Int32(0)
    # SAFETY: `p` pins the NUL-terminated path; `fd`, `size` and `stage` are
    # locals the shim writes through during this synchronous call only.
    var rc = external_call["komira_objstore_open_for_read", Int32](
        p.as_c_string_span().ptr(),
        UnsafePointer(to=fd),
        UnsafePointer(to=size),
        UnsafePointer(to=stage),
    )
    if rc != 0:
        if stage == _STAGE_OPEN and rc == _enoent():
            return None
        raise _io_error(path, stage, rc)
    return _OpenFile(fd, size)


def _read_some[o: Origin[mut=True]](fd: Int32, buf: Span[UInt8, o], path: String) raises -> Int:
    """Fill `buf` from `fd`; fewer bytes only at the end of the file."""
    var got = Int64(0)
    # SAFETY: `buf` is a span of a caller-owned List that outlives this
    # synchronous call; the shim writes at most `len(buf)` bytes into it and
    # `got` is a local out-param. C keeps neither pointer.
    var rc = external_call["komira_objstore_read_some", Int32](
        fd, buf.unsafe_ptr(), Int64(len(buf)), UnsafePointer(to=got)
    )
    if rc != 0:
        raise _io_error(path, _STAGE_READ, rc)
    return Int(got)


def _close(fd: Int32):
    """Close a read descriptor. A read-only close reports nothing worth
    acting on, so its answer is dropped."""
    _ = external_call["komira_objstore_close", Int32](fd)


def _remove_quietly(path: String):
    """remove(3) on a path this module made, on a path already failing."""
    var p = path
    # SAFETY: `p` pins the NUL-terminated path across the synchronous call.
    _ = external_call["komira_objstore_remove", Int32](p.as_c_string_span().ptr())


def _ensure_dir(dir: String) raises:
    """mkdir `dir`; an existing name there is taken as the directory."""
    var d = dir
    # SAFETY: `d` pins the NUL-terminated path across the synchronous call.
    var rc = external_call["komira_objstore_mkdir", Int32](d.as_c_string_span().ptr())
    if rc != 0 and rc != _eexist():
        raise _errno_error("mkdir", dir, rc)


@fieldwise_init
struct _FileSum(Copyable, Movable):
    """The size and etag of an object file, from one read of it."""

    var size: Int64
    var etag: String


def _sum_file(path: String) raises -> Optional[_FileSum]:
    """The size and etag of the object file at `path`, read through one
    descriptor, or nothing if there is no file."""
    var opened = _open_for_read(path)
    if not opened:
        return None
    var fd = opened.value().fd
    var buf = List[UInt8](length=_SCAN_CHUNK, fill=UInt8(0))
    var h = _FNV1A_64_OFFSET_BASIS
    var size = Int64(0)
    try:
        while True:
            var n = _read_some(fd, Span(buf), path)
            if n == 0:
                break
            h = _fnv_update(h, Span(buf)[:n])
            size += Int64(n)
    finally:
        _close(fd)
    return _FileSum(size, _etag_of(h))


def _object_path(root: String, key: String) -> Optional[String]:
    """The file of `key` under `root`, or nothing for a key whose file name
    would be longer than NAME_MAX_BYTES."""
    var fname = _encode_key_to_fname(key)
    if fname.byte_length() > NAME_MAX_BYTES:
        return None
    return root + "/" + fname


def _writable_path(root: String, key: String, verb: String) raises -> String:
    """`_object_path`, raising INVALID_KEY for a key it cannot hold."""
    var p = _object_path(root, key)
    if not p:
        raise StoreError.invalid_key(
            verb + ": the file name of the key is longer than "
            + String(NAME_MAX_BYTES) + " bytes: " + key
        ).to_error()
    return p.value()


# =============================================================================
# Staging: a body written beside the objects, then made one in one step
# =============================================================================


struct _Stager(Movable):
    """A file under `%staging` being written: its descriptor, and the size
    and hash of the bytes written so far. Dropping it closes the file;
    `abandon` also removes it."""

    var path: String
    var _w: RawWriteFd
    var _hash: UInt64
    var size: Int64

    def __init__(out self, root: String) raises:
        var dir = root + "/" + _STAGING_DIR
        _ensure_dir(dir)
        self.path = dir + "/" + _unique_suffix()
        self._w = RawWriteFd.open_create_exclusive(self.path)
        self._hash = _FNV1A_64_OFFSET_BASIS
        self.size = Int64(0)

    def write[o: Origin](mut self, bytes: Span[UInt8, o]) raises:
        self._w.write_bytes(bytes)
        self._hash = _fnv_update(self._hash, bytes)
        self.size += Int64(len(bytes))

    def etag(self) -> String:
        return _etag_of(self._hash)

    def finish(mut self) raises:
        """Sync and close the file, so a link or rename publishes it whole."""
        self._w.fsync()
        self._w.close()

    def abandon(mut self):
        """Close and remove the file: nothing of the body stays."""
        try:
            self._w.close()
        except:
            pass
        _remove_quietly(self.path)


def _stage_body[S: ChunkSource](
    root: String, chunk_bytes: Int, mut body: S, verb: String
) raises -> _Stager:
    """Copy all of `body` into a synced staged file. If the body (or a write)
    raises, the staged file is removed and the error raised unchanged."""
    var st = _Stager(root)
    var buf = List[UInt8](length=chunk_bytes, fill=UInt8(0))
    try:
        while True:
            var n = check_source_count(body.read_chunk(Span(buf)), chunk_bytes, verb)
            if n == 0:
                break
            st.write(Span(buf)[:n])
        st.finish()
    except e:
        st.abandon()
        raise e^
    return st^


def _append_file(mut st: _Stager, path: String) raises -> Optional[String]:
    """Copy the file at `path` onto the end of `st`; return its etag, or
    nothing (and copy nothing) if there is no file."""
    var opened = _open_for_read(path)
    if not opened:
        return None
    var fd = opened.value().fd
    var buf = List[UInt8](length=_SCAN_CHUNK, fill=UInt8(0))
    var h = _FNV1A_64_OFFSET_BASIS
    try:
        while True:
            var n = _read_some(fd, Span(buf), path)
            if n == 0:
                break
            st.write(Span(buf)[:n])
            h = _fnv_update(h, Span(buf)[:n])
    finally:
        _close(fd)
    return _etag_of(h)


def _publish(
    mut st: _Stager, key: String, fpath: String, precond: WritePrecondition, verb: String
) raises -> ObjectMeta:
    """Make the finished staged file the object `key` at `fpath` under
    `precond` (as `put_stream` reads it). The staged file is gone on every
    path; a refusal leaves the key as it was."""
    if precond.is_create():
        var src = st.path
        var dst = fpath
        # SAFETY: `src` and `dst` pin both NUL-terminated paths across the
        # synchronous call; the kernel copies them and C keeps nothing.
        var rc = external_call["komira_objstore_link", Int32](
            src.as_c_string_span().ptr(), dst.as_c_string_span().ptr()
        )
        _remove_quietly(st.path)
        if rc == _eexist():
            raise StoreError.already_exists(verb + ": the key holds an object: " + key).to_error()
        if rc != 0:
            raise _errno_error("link", fpath, rc)
        return ObjectMeta(key, st.size, st.etag(), Int64(-1), String(""))
    if precond.is_if_match():
        var current = _sum_file(fpath)
        if not current:
            _remove_quietly(st.path)
            raise StoreError.not_found(verb + ": If-Match on a key with no object: " + key).to_error()
        if current.value().etag != precond.etag:
            _remove_quietly(st.path)
            raise StoreError.precondition(verb + ": If-Match etag mismatch: " + key).to_error()
    var src = st.path
    var dst = fpath
    # SAFETY: `src` and `dst` pin both NUL-terminated paths across the
    # synchronous call; the kernel copies them and C keeps nothing.
    var rc = external_call["komira_objstore_rename", Int32](
        src.as_c_string_span().ptr(), dst.as_c_string_span().ptr()
    )
    if rc != 0:
        _remove_quietly(st.path)
        raise _errno_error("rename", fpath, rc)
    return ObjectMeta(key, st.size, st.etag(), Int64(-1), String(""))


# =============================================================================
# StreamingStore
# =============================================================================


def local_get_stream[K: ChunkSink](
    root: String,
    path: Path,
    byte_range: Optional[GetRange],
    chunk_bytes: Int,
    mut sink: K,
) raises -> ObjectMeta:
    var verb = String("LocalFsConditionalStore.get_stream")
    check_chunk_bytes(chunk_bytes, verb)
    var key = path.raw()
    var fpath = _object_path(root, key)
    var opened = Optional[_OpenFile]()
    if fpath:
        opened = _open_for_read(fpath.value())
    if not opened:
        raise StoreError.not_found(verb + ": no object at " + key).to_error()
    var fd = opened.value().fd
    var size = opened.value().size
    var buf = List[UInt8](length=chunk_bytes, fill=UInt8(0))
    var h = _FNV1A_64_OFFSET_BASIS
    try:
        var window = resolve_window(byte_range, size, key)
        var pos = Int64(0)
        while True:
            var n = _read_some(fd, Span(buf), fpath.value())
            if n == 0:
                break
            h = _fnv_update(h, Span(buf)[:n])
            var lo = max(pos, window.start)
            var hi = min(pos + Int64(n), window.end)
            if lo < hi:
                sink.take_chunk(Span(buf)[Int(lo - pos) : Int(hi - pos)])
            pos += Int64(n)
    finally:
        _close(fd)
    return ObjectMeta(key, size, _etag_of(h), Int64(-1), String(""))


def _refuse_metadata(opts: PutOptions, key: String, verb: String) raises:
    """Refuse the user metadata of `opts`, unless it is empty
    (NOT_IMPLEMENTED): a file has nowhere to keep it."""
    if not opts.user_metadata.is_empty():
        raise StoreError.not_implemented(
            verb + ": a local store cannot keep user metadata; nothing was written for " + key
        ).to_error()


def local_put_stream[S: ChunkSource](
    root: String,
    path: Path,
    precond: WritePrecondition,
    chunk_bytes: Int,
    mut body: S,
    opts: PutOptions,
) raises -> ObjectMeta:
    var verb = String("LocalFsConditionalStore.put_stream")
    var key = path.raw()
    _refuse_metadata(opts, key, verb)
    check_chunk_bytes(chunk_bytes, verb)
    var fpath = _writable_path(root, key, verb)
    var st = _stage_body(root, chunk_bytes, body, verb)
    return _publish(st, key, fpath, precond, verb)


# =============================================================================
# PagedListStore and ConditionalDeleteStore
# =============================================================================


def local_list_page(
    root: String, prefix: Path, start: Optional[ListCursor], max_keys: Int
) raises -> ListPage:
    var p = prefix.raw()
    var metas = List[ObjectMeta]()
    if _root_is_listable(root):
        var fnames = _list_dir_fnames(root)
        for i in range(len(fnames)):
            if _is_temp_fname(fnames[i]):
                continue
            var key = _decode_fname_to_key(fnames[i])
            if not starts_with(key, p):
                continue
            var sum = _sum_file(root + "/" + fnames[i])
            if not sum:
                continue  # deleted since the directory was read
            metas.append(
                ObjectMeta(key^, sum.value().size, sum.value().etag, Int64(-1), String(""))
            )
    return page_of(metas, start, max_keys)


def local_delete_if_match(root: String, path: Path, etag: String) raises:
    var verb = String("LocalFsConditionalStore.delete_if_match")
    var key = path.raw()
    var fpath = _object_path(root, key)
    var current = Optional[_FileSum]()
    if fpath:
        current = _sum_file(fpath.value())
    if not current:
        raise StoreError.not_found(verb + ": no object at " + key).to_error()
    if current.value().etag != etag:
        raise StoreError.precondition(verb + ": the object has another etag: " + key).to_error()
    _remove_object_file(fpath.value())


# =============================================================================
# MultipartStore
# =============================================================================


def _uploads_dir(root: String) -> String:
    return root + "/" + _UPLOADS_DIR


def _is_upload_id(id: String) -> Bool:
    """True iff `id` could be an id this store made: non-empty, of
    `[0-9A-Za-z-]` only, so it never names a path outside `%uploads`."""
    var b = id.as_bytes()
    if len(b) == 0:
        return False
    for i in range(len(b)):
        var c = Int(b[i])
        var ok = (
            (c >= ord("0") and c <= ord("9"))
            or (c >= ord("a") and c <= ord("z"))
            or (c >= ord("A") and c <= ord("Z"))
            or c == ord("-")
        )
        if not ok:
            return False
    return True


def _open_upload(root: String, key: String, upload: UploadId, verb: String) raises -> String:
    """The directory of the open upload `upload` of `key`; NOT_FOUND if there
    is none."""
    if _is_upload_id(upload.text):
        var dir = _uploads_dir(root) + "/" + upload.text
        var key_file = dir + "/key"
        if _object_file_present(key_file):
            var held = _read_whole_file(key_file)
            if String(StringSlice(unsafe_from_utf8=Span(held))) == key:
                return dir
    raise StoreError.not_found(
        verb + ": no open upload " + upload.text + " of " + key
    ).to_error()


def _remove_upload(dir: String) raises:
    """Remove an upload: its `key` file first, which closes it (no verb finds
    it after that), then its parts, then its directory."""
    _remove_object_file(dir + "/key")
    var fnames = _list_dir_fnames(dir)
    for i in range(len(fnames)):
        _remove_object_file(dir + "/" + fnames[i])
    _remove_object_file(dir)


def _drop_upload(dir: String):
    """`_remove_upload` where the caller's answer is already decided: a part
    renamed in after the listing leaves the directory behind, closed."""
    try:
        _remove_upload(dir)
    except:
        pass


def local_create_upload(root: String, path: Path, opts: PutOptions) raises -> UploadId:
    var verb = String("LocalFsConditionalStore.create_upload")
    var key = path.raw()
    _refuse_metadata(opts, key, verb)
    _ = _writable_path(root, key, verb)
    var parent = _uploads_dir(root)
    _ensure_dir(parent)
    var base = _unique_suffix()
    var n = 0
    while True:
        var id = base + "-" + String(n)
        var dir = parent + "/" + id
        var d = dir
        # SAFETY: `d` pins the NUL-terminated path across the synchronous call.
        var rc = external_call["komira_objstore_mkdir", Int32](d.as_c_string_span().ptr())
        if rc == 0:
            var key_bytes = List[UInt8]()
            key_bytes.extend(Span(key.as_bytes()))
            try:
                _write_atomic(dir, dir + "/key", key_bytes)
            except e:
                _drop_upload(dir)
                raise e^
            return UploadId(id^)
        if rc != _eexist():
            raise _errno_error("mkdir", dir, rc)
        n += 1


def local_upload_part[S: ChunkSource](
    root: String,
    path: Path,
    upload: UploadId,
    number: Int,
    chunk_bytes: Int,
    mut body: S,
) raises -> String:
    var verb = String("LocalFsConditionalStore.upload_part")
    var key = path.raw()
    check_part_number(number, key)
    check_chunk_bytes(chunk_bytes, verb)
    var dir = _open_upload(root, key, upload, verb)
    var st = _stage_body(root, chunk_bytes, body, verb)
    var src = st.path
    var dst = dir + "/part-" + String(number)
    # SAFETY: `src` and `dst` pin both NUL-terminated paths across the
    # synchronous call; the kernel copies them and C keeps nothing.
    var rc = external_call["komira_objstore_rename", Int32](
        src.as_c_string_span().ptr(), dst.as_c_string_span().ptr()
    )
    if rc != 0:
        _remove_quietly(st.path)
        if rc == _enoent():  # the upload was completed or aborted meanwhile
            raise StoreError.not_found(
                verb + ": no open upload " + upload.text + " of " + key
            ).to_error()
        raise _errno_error("rename", dst, rc)
    return st.etag()


def local_complete_upload(
    root: String,
    path: Path,
    upload: UploadId,
    parts: List[CompletedPart],
    precond: WritePrecondition,
) raises -> ObjectMeta:
    var verb = String("LocalFsConditionalStore.complete_upload")
    var key = path.raw()
    check_completed_order(parts, key)
    var dir = _open_upload(root, key, upload, verb)
    var fpath = _writable_path(root, key, verb)
    var st = _Stager(root)
    try:
        for i in range(len(parts)):
            var etag = _append_file(st, dir + "/part-" + String(parts[i].number))
            if not etag or etag.value() != parts[i].etag:
                raise StoreError.invalid_part(
                    verb + ": part " + String(parts[i].number) + " with etag "
                    + parts[i].etag + " was not uploaded to " + upload.text
                ).to_error()
        st.finish()
    except e:
        st.abandon()
        raise e^
    var meta = _publish(st, key, fpath, precond, verb)
    _drop_upload(dir)  # the object is written: completion has succeeded
    return meta^


def local_abort_upload(root: String, path: Path, upload: UploadId) raises:
    var verb = String("LocalFsConditionalStore.abort_upload")
    _remove_upload(_open_upload(root, path.raw(), upload, verb))


# =============================================================================
# CopyStore
# =============================================================================


def local_copy_object(
    root: String, source: Path, source_etag: String, dest: Path
) raises -> ObjectMeta:
    var verb = String("LocalFsConditionalStore.copy_object")
    var src_key = source.raw()
    var dest_key = dest.raw()
    var fpath = _writable_path(root, dest_key, verb)
    var src_path = _object_path(root, src_key)
    var st = _Stager(root)
    try:
        var etag = Optional[String]()
        if src_path:
            etag = _append_file(st, src_path.value())
        if not etag:
            raise StoreError.not_found(verb + ": no source object at " + src_key).to_error()
        if source_etag.byte_length() > 0 and etag.value() != source_etag:
            raise StoreError.precondition(
                verb + ": the source has another etag: " + src_key
            ).to_error()
        st.finish()
    except e:
        st.abandon()
        raise e^
    return _publish(st, dest_key, fpath, WritePrecondition.none(), verb)
