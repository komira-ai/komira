# =============================================================================
# macos_sys/audit.mojo -- audit sessions.
# =============================================================================
#
#   * `new_audit_session`: opens a new audit session for this process, with
#     the kernel picking its id (`getaudit_addr`, then `setaudit_addr` with
#     `AU_ASSIGN_ASID`, then `getaudit_addr` again for the id it picked).
#     The processes this one starts after are in it too, so a job and every
#     process it starts can be told by their session. Only root may.
#   * `audit_session_of`: the audit session of a process, by pid (`auditon`,
#     `A_GETPINFO_ADDR`), for the sweep that ends a job's processes; `None`
#     when there is no such process. Only root may ask (EPERM otherwise).
# =============================================================================

from libc.sys_error import Errno

from macos_sys._ffi import _audit_new_session, _audit_session_of
from macos_sys.error import MacSysError, _checked


def _session_answer(auid: UInt32, rc: Int64, words: List[Int64]) raises MacSysError -> Int32:
    _ = _checked(
        "setaudit_addr(auid " + String(auid) + ", AU_ASSIGN_ASID)", rc
    )
    return Int32(words[0])


def new_audit_session(auid: UInt32) raises MacSysError -> Int32:
    """Opens a new audit session for this process, with `auid` as its audit
    user; answers its id.

    Raises a `MacSysError`: EPERM for a process that is not root, ENOSYS on
    a system that is not Darwin.
    """
    var words = List[Int64](length=1, fill=Int64(0))
    var rc = _audit_new_session(auid, words)
    return _session_answer(auid, rc, words)


def _session_of_answer(pid: Int32, rc: Int64, words: List[Int64]) raises MacSysError -> Optional[Int32]:
    try:
        _ = _checked("auditon(A_GETPINFO_ADDR, " + String(pid) + ")", rc)
    except e:
        if e.errno == Errno.ESRCH:
            return None
        raise e^
    return Int32(words[0])


def audit_session_of(pid: Int32) raises MacSysError -> Optional[Int32]:
    """The audit session of process `pid`; `None` when there is no such
    process.

    Raises a `MacSysError`: EPERM for a process that is not root, ENOSYS on
    a system that is not Darwin.
    """
    var words = List[Int64](length=1, fill=Int64(0))
    var rc = _audit_session_of(pid, words)
    return _session_of_answer(pid, rc, words)
