# =============================================================================
# nfs3_server/nfs3.mojo — the NFS program, version 3 (RFC 1813): the
# procedures, each as `nfsserve` answers it on a read-only file system.
# =============================================================================
#
# `nfsserve` (the Rust crate tierstore's NFS front runs on today) dispatches
# NULL, GETATTR, LOOKUP, ACCESS, READLINK, READ, READDIR, READDIRPLUS,
# FSSTAT, FSINFO and PATHCONF, and answers each procedure that would change
# a file (SETATTR, WRITE, CREATE, MKDIR, SYMLINK, REMOVE, RMDIR, RENAME)
# `NFS3ERR_ROFS` with an empty `wcc_data`, before reading its arguments.
# MKNOD, LINK and COMMIT, and procedures past 21, are PROC_UNAVAIL. The
# server does the same, with these differences, each the RFC's answer
# where `nfsserve` gives none or another:
#
#   * The empty failure body of RENAME is its two `wcc_data` (four words;
#     `nfsserve` writes one).
#   * A procedure the server does not answer is PROC_UNAVAIL before the
#     caller is authorized, so a refused caller is not answered a result
#     body the procedure does not have.
#   * READ sizes the reply from the file's attributes: a READ at or past the
#     end answers no bytes and `eof`; one that runs past it answers the bytes
#     to the end and `eof`; at most `rtmax` bytes are answered. A READ of a
#     directory is `NFS3ERR_ISDIR`, of any other non-regular file
#     `NFS3ERR_INVAL`, and of a file whose attributes cannot be had that
#     error. The file system is asked only for bytes inside the file.
#   * READDIR resumes after its cookie, as READDIRPLUS does (readdir.mojo).
#
# Before any procedure but NULL the file system's `authorize` is asked; a
# refusal answers the status and the procedure's failure body as zeros: none
# for GETATTR, one word of `post_op_attr`, two of `wcc_data` for a change,
# four for RENAME.
#
# A handle longer than 64 bytes, a name longer than the call, or an argument
# cut short is GARBAGE_ARGS (the server, server.mojo).
# =============================================================================

from nfs3_server.attr import FileAttr, FileId, FileType, _put_fattr3, _put_post_op_attr
from nfs3_server.config import NfsConfig
from nfs3_server.error import NfsStatus
from nfs3_server.filesystem import NfsFileSystem
from nfs3_server.nfs3_common import (
    _attr_of,
    _attr_or_fail,
    _read_handle,
    _read_name,
    _resolve,
)
from nfs3_server.readdir import _readdir, _readdirplus
from nfs3_server.rpc import _Call, _put_proc_unavail, _put_success
from nfs3_server.xdr import (
    _Cursor,
    _Garbage,
    _put_bool,
    _put_opaque,
    _put_pad,
    _put_u32,
    _put_u64,
    _set_u32,
)

comptime NFS_PROGRAM: UInt32 = 100003
"""The NFS program's number."""
comptime NFS_VERSION: UInt32 = 3
"""The one version of it the server serves."""

comptime NFSPROC3_NULL: UInt32 = 0
comptime NFSPROC3_GETATTR: UInt32 = 1
comptime NFSPROC3_SETATTR: UInt32 = 2
comptime NFSPROC3_LOOKUP: UInt32 = 3
comptime NFSPROC3_ACCESS: UInt32 = 4
comptime NFSPROC3_READLINK: UInt32 = 5
comptime NFSPROC3_READ: UInt32 = 6
comptime NFSPROC3_WRITE: UInt32 = 7
comptime NFSPROC3_CREATE: UInt32 = 8
comptime NFSPROC3_MKDIR: UInt32 = 9
comptime NFSPROC3_SYMLINK: UInt32 = 10
comptime NFSPROC3_MKNOD: UInt32 = 11
comptime NFSPROC3_REMOVE: UInt32 = 12
comptime NFSPROC3_RMDIR: UInt32 = 13
comptime NFSPROC3_RENAME: UInt32 = 14
comptime NFSPROC3_LINK: UInt32 = 15
comptime NFSPROC3_READDIR: UInt32 = 16
comptime NFSPROC3_READDIRPLUS: UInt32 = 17
comptime NFSPROC3_FSSTAT: UInt32 = 18
comptime NFSPROC3_FSINFO: UInt32 = 19
comptime NFSPROC3_PATHCONF: UInt32 = 20
comptime NFSPROC3_COMMIT: UInt32 = 21


def _failure_words(proc: UInt32) -> Int:
    """The zero words of a served procedure's failure body after its status:
    none for GETATTR, two `wcc_data` (four) for RENAME, one (two) for the
    other procedures that change a file, and a `post_op_attr` (one)
    otherwise."""
    if proc == NFSPROC3_GETATTR:
        return 0
    if proc == NFSPROC3_RENAME:
        return 4
    if _changes_a_file(proc):
        return 2
    return 1


def _answered(proc: UInt32) -> Bool:
    """The procedures the server answers: every one up to PATHCONF but MKNOD
    and LINK."""
    if proc > NFSPROC3_PATHCONF:
        return False
    if proc == NFSPROC3_MKNOD or proc == NFSPROC3_LINK:
        return False
    return True


def _changes_a_file(proc: UInt32) -> Bool:
    """The procedures a read-only server answers `NFS3ERR_ROFS`."""
    if (
        proc == NFSPROC3_SETATTR
        or proc == NFSPROC3_WRITE
        or proc == NFSPROC3_CREATE
        or proc == NFSPROC3_MKDIR
        or proc == NFSPROC3_SYMLINK
        or proc == NFSPROC3_REMOVE
        or proc == NFSPROC3_RMDIR
        or proc == NFSPROC3_RENAME
    ):
        return True
    return False


def _nfs3[
    F: NfsFileSystem
](
    mut fs: F,
    config: NfsConfig,
    call: _Call,
    record: Span[UInt8, _],
    mut at: _Cursor,
    mut out: List[UInt8],
) raises _Garbage:
    """Answers a call of the NFS program, version 3, into `out`."""
    var proc = call.proc
    if proc == NFSPROC3_NULL:
        _put_success(out, call.xid)
        return
    if not _answered(proc):
        _put_proc_unavail(out, call.xid)
        return
    try:
        fs.authorize(call.auth)
    except e:
        _put_success(out, call.xid)
        _put_u32(out, e.status.value)
        for _ in range(_failure_words(proc)):
            _put_u32(out, 0)
        return
    if _changes_a_file(proc):
        _put_success(out, call.xid)
        _put_u32(out, NfsStatus.ROFS.value)
        for _ in range(_failure_words(proc)):
            _put_u32(out, 0)  # wcc_data: no attributes before, none after
        return
    if proc == NFSPROC3_GETATTR:
        _getattr(fs, call.xid, record, at, out)
    elif proc == NFSPROC3_LOOKUP:
        _lookup(fs, call.xid, record, at, out)
    elif proc == NFSPROC3_ACCESS:
        _access(fs, call, record, at, out)
    elif proc == NFSPROC3_READLINK:
        _readlink(fs, call.xid, record, at, out)
    elif proc == NFSPROC3_READ:
        _read(fs, config, call.xid, record, at, out)
    elif proc == NFSPROC3_READDIR:
        _readdir(fs, config, call.xid, record, at, out)
    elif proc == NFSPROC3_READDIRPLUS:
        _readdirplus(fs, config, call.xid, record, at, out)
    elif proc == NFSPROC3_FSSTAT:
        _fsstat(fs, call.xid, record, at, out)
    elif proc == NFSPROC3_FSINFO:
        _fsinfo(fs, config, call.xid, record, at, out)
    else:
        _pathconf(fs, call.xid, record, at, out)


def _getattr[
    F: NfsFileSystem
](mut fs: F, xid: UInt32, record: Span[UInt8, _], mut at: _Cursor, mut out: List[UInt8]) raises _Garbage:
    var handle = _read_handle(record, at)
    _put_success(out, xid)
    var id = _resolve(fs, handle, out, 0)
    if not id:
        return
    try:
        var attr = fs.getattr(id.value())
        _put_u32(out, NfsStatus.OK.value)
        _put_fattr3(out, attr)
    except e:
        _put_u32(out, e.status.value)


def _lookup[
    F: NfsFileSystem
](mut fs: F, xid: UInt32, record: Span[UInt8, _], mut at: _Cursor, mut out: List[UInt8]) raises _Garbage:
    var handle = _read_handle(record, at)
    var name = _read_name(record, at)
    _put_success(out, xid)
    var dir = _resolve(fs, handle, out, 1)
    if not dir:
        return
    var dir_attr = _attr_of(fs, dir.value())
    try:
        var found = fs.lookup(dir.value(), name)
        var found_attr = _attr_of(fs, found)
        var found_handle = fs.handle_of(found)
        _put_u32(out, NfsStatus.OK.value)
        _put_opaque(out, Span(found_handle))
        _put_post_op_attr(out, found_attr)
        _put_post_op_attr(out, dir_attr)
    except e:
        _put_u32(out, e.status.value)
        _put_post_op_attr(out, dir_attr)


def _access[
    F: NfsFileSystem
](mut fs: F, call: _Call, record: Span[UInt8, _], mut at: _Cursor, mut out: List[UInt8]) raises _Garbage:
    var handle = _read_handle(record, at)
    var requested = at.u32(record, "the access bits")
    _put_success(out, call.xid)
    var id = _resolve(fs, handle, out, 1)
    if not id:
        return
    var attr = _attr_of(fs, id.value())
    try:
        var granted = fs.access(id.value(), call.auth, requested)
        _put_u32(out, NfsStatus.OK.value)
        _put_post_op_attr(out, attr)
        _put_u32(out, granted)
    except e:
        _put_u32(out, e.status.value)
        _put_post_op_attr(out, attr)


def _readlink[
    F: NfsFileSystem
](mut fs: F, xid: UInt32, record: Span[UInt8, _], mut at: _Cursor, mut out: List[UInt8]) raises _Garbage:
    var handle = _read_handle(record, at)
    _put_success(out, xid)
    var id = _resolve(fs, handle, out, 1)
    if not id:
        return
    var attr = _attr_or_fail(fs, id.value(), out)
    if not attr:
        return
    var target = List[UInt8]()
    try:
        fs.readlink(id.value(), target)
        _put_u32(out, NfsStatus.OK.value)
        _put_post_op_attr(out, attr)
        _put_opaque(out, Span(target))
    except e:
        _put_u32(out, e.status.value)
        _put_post_op_attr(out, attr)


def _read[
    F: NfsFileSystem
](
    mut fs: F,
    config: NfsConfig,
    xid: UInt32,
    record: Span[UInt8, _],
    mut at: _Cursor,
    mut out: List[UInt8],
) raises _Garbage:
    var handle = _read_handle(record, at)
    var offset = at.u64(record, "the offset")
    var count = at.u32(record, "the count")
    _put_success(out, xid)
    var id = _resolve(fs, handle, out, 1)
    if not id:
        return
    var found = _attr_or_fail(fs, id.value(), out)
    if not found:
        return
    var attr = found.value()
    if attr.kind != FileType.REG:
        if attr.kind == FileType.DIR:
            _put_u32(out, NfsStatus.ISDIR.value)
        else:
            _put_u32(out, NfsStatus.INVAL.value)
        _put_post_op_attr(out, attr)
        return
    var wanted = _read_len(attr.size, offset, count, config.rtmax)
    var status_at = len(out)
    _put_u32(out, NfsStatus.OK.value)
    _put_post_op_attr(out, attr)
    var count_at = len(out)
    _put_u32(out, 0)  # count, set below
    _put_u32(out, 0)  # eof, set below
    _put_u32(out, 0)  # the data's length, set below
    var data_at = len(out)
    if wanted > 0:
        try:
            fs.read(id.value(), offset, wanted, out)
        except e:
            out.resize(status_at, 0)
            _put_u32(out, e.status.value)
            _put_post_op_attr(out, attr)
            return
    var got = min(len(out) - data_at, wanted)
    out.resize(data_at + got, 0)
    _put_pad(out, got)
    _set_u32(out, count_at, UInt32(got))
    if offset >= attr.size or attr.size - offset <= UInt64(got):
        _set_u32(out, count_at + 4, 1)  # eof
    _set_u32(out, count_at + 8, UInt32(got))


def _read_len(size: UInt64, offset: UInt64, count: UInt32, rtmax: UInt32) -> Int:
    """The bytes a READ of `count` at `offset` of a file of `size` bytes is
    answered with: those before the end, at most `count` and `rtmax`."""
    if offset >= size:
        return 0
    var left = size - offset
    var most = UInt64(min(count, rtmax))
    return Int(min(left, most))


def _fsstat[
    F: NfsFileSystem
](mut fs: F, xid: UInt32, record: Span[UInt8, _], mut at: _Cursor, mut out: List[UInt8]) raises _Garbage:
    """`nfsserve`'s answer: 1 TiB of bytes and 1 Gi files, all free, and an
    `invarsec` of the most seconds."""
    var handle = _read_handle(record, at)
    _put_success(out, xid)
    var id = _resolve(fs, handle, out, 1)
    if not id:
        return
    var attr = _attr_of(fs, id.value())
    _put_u32(out, NfsStatus.OK.value)
    _put_post_op_attr(out, attr)
    comptime TIB: UInt64 = 1024 * 1024 * 1024 * 1024
    comptime GI: UInt64 = 1024 * 1024 * 1024
    _put_u64(out, TIB)  # tbytes
    _put_u64(out, TIB)  # fbytes
    _put_u64(out, TIB)  # abytes
    _put_u64(out, GI)  # tfiles
    _put_u64(out, GI)  # ffiles
    _put_u64(out, GI)  # afiles
    _put_u32(out, UInt32.MAX)  # invarsec


def _fsinfo[
    F: NfsFileSystem
](
    mut fs: F,
    config: NfsConfig,
    xid: UInt32,
    record: Span[UInt8, _],
    mut at: _Cursor,
    mut out: List[UInt8],
) raises _Garbage:
    var handle = _read_handle(record, at)
    _put_success(out, xid)
    var id = _resolve(fs, handle, out, 1)
    if not id:
        return
    var attr = _attr_of(fs, id.value())
    _put_u32(out, NfsStatus.OK.value)
    _put_post_op_attr(out, attr)
    _put_u32(out, config.rtmax)
    _put_u32(out, config.rtpref)
    _put_u32(out, config.rtmult)
    _put_u32(out, config.wtmax)
    _put_u32(out, config.wtpref)
    _put_u32(out, config.wtmult)
    _put_u32(out, config.dtpref)
    _put_u64(out, config.maxfilesize)
    _put_u32(out, config.time_delta.seconds)
    _put_u32(out, config.time_delta.nseconds)
    _put_u32(out, config.properties)


def _pathconf[
    F: NfsFileSystem
](mut fs: F, xid: UInt32, record: Span[UInt8, _], mut at: _Cursor, mut out: List[UInt8]) raises _Garbage:
    """`nfsserve`'s answer: no link count limit, names of up to 32768 bytes,
    long names refused rather than cut, `chown` restricted, case kept and
    told apart."""
    var handle = _read_handle(record, at)
    _put_success(out, xid)
    var id = _resolve(fs, handle, out, 1)
    if not id:
        return
    var attr = _attr_of(fs, id.value())
    _put_u32(out, NfsStatus.OK.value)
    _put_post_op_attr(out, attr)
    _put_u32(out, 0)  # linkmax
    _put_u32(out, 32768)  # name_max
    _put_bool(out, True)  # no_trunc
    _put_bool(out, True)  # chown_restricted
    _put_bool(out, False)  # case_insensitive
    _put_bool(out, True)  # case_preserving
