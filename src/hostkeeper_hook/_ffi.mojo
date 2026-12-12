# =============================================================================
# hostkeeper_hook/_ffi.mojo -- the calls into _hook_shim.c.
# =============================================================================
#
# FFI-BOUNDARY: this module is the package's only caller of its C shim
#   (`_hook_shim.c`, cxx_library `komira_hostkeeper_hook_posix`). Every
#   pointer it passes is one of three things, each owned here and valid for
#   the synchronous call only: a NUL-terminated copy of a path, held in a
#   local `var` across the call; a local out-slot (`UnsafePointer(to=local)`);
#   or a local `List[UInt8]` buffer the shim writes at most `len` bytes of.
#   The shim allocates nothing and keeps no pointer. A descriptor the shim
#   returns is the caller's, closed with `_close`; the callers in this package
#   own each one in a struct or close it on every path. No wildcard origin, no
#   address cast, nothing here is public.
#
# Each function returns what the shim returns: 0, a descriptor or a count on
# success, -errno on failure. `_os_error` turns -errno into an `OsError`.
# =============================================================================

from std.ffi import external_call

from hostkeeper_hook.os_error import OsError

# `how` of komira_hostkeeper_hook_open_file_at (HOOK_OPEN_* in the shim).
comptime _OPEN_READ: Int32 = 0
comptime _OPEN_CREATE: Int32 = 1
comptime _OPEN_TRUNCATE: Int32 = 2

# The kinds komira_hostkeeper_hook_fstat writes (HOOK_KIND_* in the shim).
comptime _KIND_DIR: Int64 = 1
comptime _KIND_REGULAR: Int64 = 2

# The longest path or link target read back; one byte more than Linux's
# PATH_MAX, so a target that fills it is refused rather than cut.
comptime _PATH_CAP = 4097


def _errno_of(which: Int32) -> Int:
    """The platform's value of one errno (HOOK_E* in the shim)."""
    return Int(external_call["komira_hostkeeper_hook_errno", Int32](which))


def _enoent() -> Int:
    return _errno_of(0)


def _eloop() -> Int:
    return _errno_of(1)


def _enotdir() -> Int:
    return _errno_of(2)


def _eexist() -> Int:
    return _errno_of(3)


def _enametoolong() -> Int:
    return _errno_of(4)


def _os_error(rc: Int) -> OsError:
    """The `OsError` of a shim's `-errno`: the system's text and
    ` (os error N)`, as Rust's `io::Error` writes it."""
    var errno = -rc
    var buf = List[UInt8](length=256, fill=UInt8(0))
    # SAFETY: `buf` is a local buffer of 256 bytes; the shim writes at most
    # that many during the call and keeps no pointer.
    var n = external_call["komira_hostkeeper_hook_strerror", Int64](
        Int32(errno), buf.unsafe_ptr(), Int64(len(buf))
    )
    var text = String(from_utf8_lossy=Span(buf)[0 : Int(n)])
    return OsError(errno, text + " (os error " + String(errno) + ")")


def _dir_path(path: String, pass_only: Bool) -> Int32:
    var p = path
    # SAFETY: `p` pins the NUL-terminated path for the synchronous call.
    return external_call["komira_hostkeeper_hook_open_dir_path", Int32](
        p.as_c_string_slice().unsafe_ptr(), Int32(1) if pass_only else Int32(0)
    )


def _dir_at(dirfd: Int32, name: String, pass_only: Bool) -> Int32:
    var n = name
    # SAFETY: `n` pins the NUL-terminated name for the synchronous call.
    return external_call["komira_hostkeeper_hook_open_dir_at", Int32](
        dirfd,
        n.as_c_string_slice().unsafe_ptr(),
        Int32(1) if pass_only else Int32(0),
    )


def _open_dir_path(path: String) -> Int32:
    """The folder `path`, opened read-only: it can be locked and synced."""
    return _dir_path(path, False)


def _open_dir_at(dirfd: Int32, name: String) -> Int32:
    """The folder `name` of `dirfd`, opened read-only."""
    return _dir_at(dirfd, name, False)


def _pass_dir_path(path: String) -> Int32:
    """The folder `path`, opened for search alone: it can be looked at and
    opened in, and needs no right to list it."""
    return _dir_path(path, True)


def _pass_dir_at(dirfd: Int32, name: String) -> Int32:
    """The folder `name` of `dirfd`, opened for search alone."""
    return _dir_at(dirfd, name, True)


def _open_file_at(dirfd: Int32, name: String, how: Int32) -> Int32:
    var n = name
    # SAFETY: `n` pins the NUL-terminated name for the synchronous call.
    return external_call["komira_hostkeeper_hook_open_file_at", Int32](
        dirfd, n.as_c_string_slice().unsafe_ptr(), how
    )


def _fstat(fd: Int32, mut out: List[Int64]) -> Int32:
    """Fills `out` (four slots: kind, uid, gid, mode) from `fstat(fd)`."""
    out.resize(4, Int64(0))
    # SAFETY: `out` holds at least four slots the shim writes during the
    # synchronous call only.
    return external_call["komira_hostkeeper_hook_fstat", Int32](
        fd, out.unsafe_ptr()
    )


def _is_symlink_at(dirfd: Int32, name: String) -> Int32:
    var n = name
    # SAFETY: `n` pins the NUL-terminated name for the synchronous call.
    return external_call["komira_hostkeeper_hook_is_symlink_at", Int32](
        dirfd, n.as_c_string_slice().unsafe_ptr()
    )


def _mkdirat(dirfd: Int32, name: String, mode: Int) -> Int32:
    var n = name
    # SAFETY: `n` pins the NUL-terminated name for the synchronous call.
    return external_call["komira_hostkeeper_hook_mkdirat", Int32](
        dirfd, n.as_c_string_slice().unsafe_ptr(), Int32(mode)
    )


def _fchown_egid(fd: Int32) -> Int32:
    return external_call["komira_hostkeeper_hook_fchown_egid", Int32](fd)


def _fchmod(fd: Int32, mode: Int) -> Int32:
    return external_call["komira_hostkeeper_hook_fchmod", Int32](fd, Int32(mode))


def _renameat(dirfd: Int32, src: String, dst: String, noreplace: Bool) -> Int32:
    var a = src
    var b = dst
    # SAFETY: `a` and `b` pin the two NUL-terminated names for the
    # synchronous call.
    return external_call["komira_hostkeeper_hook_renameat", Int32](
        dirfd,
        a.as_c_string_slice().unsafe_ptr(),
        b.as_c_string_slice().unsafe_ptr(),
        Int32(1) if noreplace else Int32(0),
    )


def _unlinkat(dirfd: Int32, name: String) -> Int32:
    var n = name
    # SAFETY: `n` pins the NUL-terminated name for the synchronous call.
    return external_call["komira_hostkeeper_hook_unlinkat", Int32](
        dirfd, n.as_c_string_slice().unsafe_ptr()
    )


def _fsync(fd: Int32) -> Int32:
    return external_call["komira_hostkeeper_hook_fsync", Int32](fd)


def _fsync_dir_at(dirfd: Int32) -> Int32:
    """Syncs the folder `dirfd`, which may be open for search alone."""
    return external_call["komira_hostkeeper_hook_fsync_dir_at", Int32](dirfd)


def _sync_all(fd: Int32) -> Int32:
    """Rust's `File::sync_all`: `fsync`, `fcntl(F_FULLFSYNC)` on macOS."""
    return external_call["komira_hostkeeper_hook_sync_all", Int32](fd)


def _flock(fd: Int32, lock: Bool) -> Int32:
    return external_call["komira_hostkeeper_hook_flock", Int32](
        fd, Int32(1) if lock else Int32(0)
    )


def _close(fd: Int32) -> Int32:
    return external_call["komira_hostkeeper_hook_close", Int32](fd)


def _read_up_to(fd: Int32, cap: Int, mut out: List[UInt8]) -> Int:
    """Reads at most `cap` bytes of `fd` into `out` (replacing what it held):
    the count, or -errno."""
    out.resize(cap, UInt8(0))
    # SAFETY: `out` holds `cap` bytes the shim writes at most during the
    # synchronous call only.
    var n = Int(
        external_call["komira_hostkeeper_hook_read", Int64](
            fd, out.unsafe_ptr(), Int64(cap)
        )
    )
    out.resize(n if n > 0 else 0, UInt8(0))
    return n


def _write_all(fd: Int32, data: Span[UInt8, _]) -> Int32:
    # SAFETY: `data` is the caller's borrowed span, alive for the call; the
    # shim reads `len(data)` bytes of it and keeps no pointer.
    return external_call["komira_hostkeeper_hook_write_all", Int32](
        fd, data.unsafe_ptr(), Int64(len(data))
    )


def _symlink(target: String, path: String) -> Int32:
    var t = target
    var p = path
    # SAFETY: `t` and `p` pin the two NUL-terminated strings for the
    # synchronous call.
    return external_call["komira_hostkeeper_hook_symlink", Int32](
        t.as_c_string_slice().unsafe_ptr(), p.as_c_string_slice().unsafe_ptr()
    )


def _rename(src: String, dst: String) -> Int32:
    var a = src
    var b = dst
    # SAFETY: `a` and `b` pin the two NUL-terminated paths for the
    # synchronous call.
    return external_call["komira_hostkeeper_hook_rename", Int32](
        a.as_c_string_slice().unsafe_ptr(), b.as_c_string_slice().unsafe_ptr()
    )


def _unlink(path: String) -> Int32:
    var p = path
    # SAFETY: `p` pins the NUL-terminated path for the synchronous call.
    return external_call["komira_hostkeeper_hook_unlink", Int32](
        p.as_c_string_slice().unsafe_ptr()
    )


def _readlink(path: String, mut out: String) -> Int:
    """The target of the link `path` into `out`: its length, or -errno."""
    var p = path
    var buf = List[UInt8](length=_PATH_CAP, fill=UInt8(0))
    # SAFETY: `p` pins the NUL-terminated path and `buf` is a local buffer of
    # `_PATH_CAP` bytes, both for the synchronous call only.
    var n = Int(
        external_call["komira_hostkeeper_hook_readlink", Int64](
            p.as_c_string_slice().unsafe_ptr(), buf.unsafe_ptr(), Int64(len(buf))
        )
    )
    if n >= 0:
        out = String(from_utf8_lossy=Span(buf)[0:n])
    return n


def _realpath(path: String, mut out: String) -> Int:
    """The real path of `path` into `out`: its length, or -errno."""
    var p = path
    var buf = List[UInt8](length=_PATH_CAP, fill=UInt8(0))
    # SAFETY: `p` pins the NUL-terminated path and `buf` is a local buffer of
    # `_PATH_CAP` bytes, both for the synchronous call only.
    var n = Int(
        external_call["komira_hostkeeper_hook_realpath", Int64](
            p.as_c_string_slice().unsafe_ptr(), buf.unsafe_ptr(), Int64(len(buf))
        )
    )
    if n >= 0:
        out = String(from_utf8_lossy=Span(buf)[0:n])
    return n


def _sync_dir(path: String) -> Int32:
    var p = path
    # SAFETY: `p` pins the NUL-terminated path for the synchronous call.
    return external_call["komira_hostkeeper_hook_sync_dir", Int32](
        p.as_c_string_slice().unsafe_ptr()
    )
