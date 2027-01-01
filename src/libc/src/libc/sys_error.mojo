# =============================================================================
# sys_error.mojo: the error the system calls of libc raise, and its errno
# =============================================================================
#
# Every call of `at_calls`, `file_calls`, `process_calls`, `namespaces`,
# `mount_calls` and `xfs_quota`, and `fd_calls.close_on_exec`, raises a
# `SysError`, and so do the writes of `fd_write_all` (`write_all_fd`) and
# `posix_io` (`RawWriteFd`'s `write_bytes`, `pwrite_at` and
# `writev_addr_len`): `call`
# names the call and its arguments, `code` is the platform's errno and
# `errno` its `Errno`, the same on every platform, which a caller compares
# to tell the answers it acts on apart (a missing name, a link refused, a
# path that leads out of its directory, a full disk or quota). It writes as
# the errors of `path_calls` do: "openat(fd 5, 'link'): ELOOP (errno 40)".
#
# An argument that cannot reach the kernel intact (a path or a name that
# holds a NUL byte, which C would read as its end) is refused before any
# call, with EINVAL; a descriptor the caller knows is closed, with EBADF. A
# write that makes no progress and sets no errno is reported with EIO.
#
# FFI-BOUNDARY: `komira_libc_errno_kind(int) -> int`,
# `komira_libc_einval(void) -> int`, `komira_libc_ebadf(void) -> int` and
# `komira_libc_eio(void) -> int` (native/komira_libc_at.c) take and return
# integers only.
# =============================================================================

from std.ffi import external_call

from libc.errno_text import _errno_text


@fieldwise_init
struct Errno(Equatable, ImplicitlyCopyable):
    """Which errno a `SysError` carries, the same on every platform: the C
    shim maps the platform's number to one of these. `OTHER` is any errno
    not named here; `SysError.code` still holds it."""

    var _kind: Int32

    comptime OTHER = Errno(0)
    comptime EACCES = Errno(1)
    comptime EAGAIN = Errno(2)
    comptime EBADF = Errno(3)
    comptime EEXIST = Errno(4)
    comptime EINVAL = Errno(5)
    comptime EIO = Errno(6)
    comptime ELOOP = Errno(7)
    comptime ENOENT = Errno(8)
    comptime ENOSYS = Errno(9)
    comptime ENOTBLK = Errno(10)
    comptime ENOTCONN = Errno(11)
    comptime ENOTDIR = Errno(12)
    comptime ENOTTY = Errno(13)
    comptime EPERM = Errno(14)
    comptime ESRCH = Errno(15)
    comptime ESTALE = Errno(16)
    comptime EXDEV = Errno(17)
    comptime ENOSPC = Errno(18)
    comptime EDQUOT = Errno(19)

    def __eq__(self, other: Self) -> Bool:
        return self._kind == other._kind


struct SysError(Copyable, Movable, Writable):
    """A system call that failed. `call` names it with its arguments, `code`
    is the platform's errno and `errno` the same errno on every platform. It
    writes `<call>: <NAME> (errno <code>)`."""

    var call: String
    var code: Int32
    var errno: Errno

    def __init__(out self, var call: String, code: Int32):
        self.call = call^
        self.code = code
        self.errno = Errno(external_call["komira_libc_errno_kind", Int32](code))

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.call, ": ", _errno_text(self.code))


def _einval() -> Int32:
    return external_call["komira_libc_einval", Int32]()


def _ebadf() -> Int32:
    return external_call["komira_libc_ebadf", Int32]()


def _eio() -> Int32:
    return external_call["komira_libc_eio", Int32]()


def _quoted(text: String) -> String:
    return "'" + text + "'"


def _fd_name(fd: Int32) -> String:
    return "fd " + String(Int(fd))


def _check_no_nul(call: String, what: String, text: String) raises SysError:
    """Refuses `text` (a path or a name) that holds a NUL byte, which C would
    read as its end, before any call: `<call>: <what> holds a NUL byte`,
    EINVAL."""
    for b in text.as_bytes():
        if b == 0:
            raise SysError(call + ": " + what + " holds a NUL byte", _einval())
