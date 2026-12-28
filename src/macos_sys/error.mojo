# =============================================================================
# macos_sys/error.mojo -- the error every call of the package raises.
# =============================================================================
#
# `MacSysError` names the Darwin call that failed, with its arguments, and
# why: the errno it answered (`code`, and `errno`, libc's `Errno`, the same
# on every platform, which a caller compares to tell the answers it acts on
# apart: ESRCH for a process that is gone, EPERM for a call only root may
# make, ENOSYS for a call on a system that is not Darwin), or, when there is
# no errno, the reason in words (a Mach call's kern_return_t, the sandbox's
# own message, an answer shorter than its struct). It writes as libc's
# `SysError` does, "proc_listallpids: ENOSYS (errno 38)", or
# "<call>: <reason>".
#
# `_checked` and `_mach_checked` turn a shim's answer into the error; they
# are what every function of the package calls once its call has returned.
# =============================================================================

from libc.sys_error import Errno, SysError


struct MacSysError(Copyable, Movable, Writable):
    """A Darwin call that failed: `call` names it with its arguments; `code`
    is the errno it answered and `errno` that errno on every platform, or
    `code` is 0, `errno` is `Errno.OTHER` and `reason` says why."""

    var call: String
    """The call, with its arguments: `proc_pidinfo(41, PROC_PIDTBSDINFO)`."""
    var code: Int32
    """The platform's errno, or 0 for a failure that has none."""
    var errno: Errno
    """`code` as libc's `Errno`; `Errno.OTHER` when `code` is 0."""
    var reason: String
    """Why, in words, when `code` is 0; empty otherwise."""

    def __init__(out self, var call: String, code: Int32):
        """The failure of `call` with the errno `code` (> 0)."""
        var system = SysError(call.copy(), code)
        self.call = call^
        self.code = code
        self.errno = system.errno
        self.reason = String()

    def __init__(
        out self, var call: String, code: Int32, errno: Errno, var reason: String
    ):
        self.call = call^
        self.code = code
        self.errno = errno
        self.reason = reason^

    @staticmethod
    def refused(var call: String, var reason: String) -> MacSysError:
        """The failure of `call` that has no errno, with its reason."""
        return MacSysError(call^, Int32(0), Errno.OTHER, reason^)

    def write_to(self, mut writer: Some[Writer]):
        if self.code == 0:
            writer.write(self.call, ": ", self.reason)
        else:
            writer.write(SysError(self.call.copy(), self.code))


def _checked(call: String, rc: Int64) raises MacSysError -> Int64:
    """`rc` when it is a success (0 or more); a negative `rc` (-errno) raised
    as the failure of `call`."""
    if rc < 0:
        raise MacSysError(call.copy(), Int32(-rc))
    return rc


def _mach_checked(call: String, rc: Int64) raises MacSysError:
    """A Mach call's answer: 0 is done, -errno (the shim's ENOSYS) is raised
    by its errno, and a positive kern_return_t by its number."""
    if rc > 0:
        raise MacSysError.refused(call.copy(), "kern_return_t " + String(rc))
    _ = _checked(call, rc)


def _no_nul(call: String, what: String, text: String) raises MacSysError:
    """Refuses `text` (a path, a name, a profile) that holds a NUL byte,
    which C would read as its end, before any call: `<call>: <what> holds a
    NUL byte`."""
    for b in text.as_bytes():
        if b == 0:
            raise MacSysError.refused(call.copy(), what + " holds a NUL byte")
