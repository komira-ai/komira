# =============================================================================
# macos_sys/processes.mojo -- the process table through libproc.
# =============================================================================
#
#   * `all_pids`: every process's pid (`proc_listallpids`), read into room
#     for 256 more than the kernel counted; a listing that fills the room is
#     refused, since it may have left processes out.
#   * `short_info`: a process's pid, effective and real uid, whether it has
#     exited and waits to be reaped, and its command name
#     (`proc_pidinfo(PROC_PIDT_SHORTBSDINFO)`, which the kernel gives for any
#     process).
#   * `start_time_usec`: when a live process started, in microseconds since
#     the Unix epoch (`proc_pidinfo(PROC_PIDTBSDINFO)`): with its pid, what
#     names a process to a later one.
#   * `rusage_of`: what a process has used (`proc_pid_rusage`,
#     `RUSAGE_INFO_V2`): its CPU times in ticks of the Mach clock
#     (`timebase` gives their ratio to nanoseconds) and its resident and physical
#     footprint sizes.
#   * `open_files_of`: how many descriptors a process holds open
#     (`proc_pidinfo(PROC_PIDLISTFDS)`).
#
# A process that is not there (ESRCH) is `None`; every other failure is
# raised, so a caller never takes an unread process for a gone one.
#
# Each public function makes its calls and hands every answer to one
# function below it (`_listed`, `_short_answer`, ...), which decides; those
# are pure and are tested with made-up answers on any system.
# =============================================================================

from macos_sys._ffi import (
    _SHORT,
    _list_pids,
    _open_files,
    _pid_count,
    _rusage,
    _short_info,
    _start_time,
)
from libc.sys_error import Errno

from macos_sys.error import MacSysError, _checked

comptime _PID_HEADROOM = 256
"""The pids of room beyond the kernel's count, for processes started since."""

comptime _NAME_CAP = 17
"""The bytes of a command name: MAXCOMLEN (16) and its NUL."""


@fieldwise_init
struct ProcShortInfo(Copyable, Movable, Writable):
    """What `short_info` reads of one process."""

    var pid: Int32
    """The process's id."""
    var uid: UInt32
    """Its effective user id."""
    var ruid: UInt32
    """Its real user id."""
    var zombie: Bool
    """Whether it has exited and waits to be reaped."""
    var name: String
    """Its command name, at most 16 bytes."""

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            "ProcShortInfo(pid=",
            self.pid,
            ", uid=",
            self.uid,
            ", ruid=",
            self.ruid,
            ", zombie=",
            self.zombie,
            ", name=",
            self.name,
            ")",
        )


@fieldwise_init
struct ProcRusage(Copyable, Movable, Writable):
    """What `rusage_of` reads of one process: CPU times in ticks of the Mach
    clock (`timebase()` gives their ratio to nanoseconds), sizes in bytes."""

    var user_ticks: UInt64
    """CPU time in user mode."""
    var system_ticks: UInt64
    """CPU time in the kernel."""
    var child_user_ticks: UInt64
    """CPU time in user mode of its reaped children."""
    var child_system_ticks: UInt64
    """CPU time in the kernel of its reaped children."""
    var resident_bytes: UInt64
    """Its resident set."""
    var footprint_bytes: UInt64
    """Its physical footprint."""

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            "ProcRusage(user_ticks=",
            self.user_ticks,
            ", system_ticks=",
            self.system_ticks,
            ", child_user_ticks=",
            self.child_user_ticks,
            ", child_system_ticks=",
            self.child_system_ticks,
            ", resident_bytes=",
            self.resident_bytes,
            ", footprint_bytes=",
            self.footprint_bytes,
            ")",
        )


def _c_text(bytes: List[UInt8]) -> String:
    """The text of `bytes` up to its first NUL (all of it when it has none);
    bytes that are not UTF-8 read as U+FFFD."""
    var n = 0
    while n < len(bytes) and bytes[n] != 0:
        n += 1
    return String(from_utf8_lossy=Span(bytes)[0:n])


def _pid_room(count: Int64) -> Int:
    """The pids to read into: the kernel's `count` (none when it failed) and
    `_PID_HEADROOM` more."""
    return max(Int(count), 0) + _PID_HEADROOM


def _listed(count: Int64, got: Int64, var pids: List[Int32]) raises MacSysError -> List[Int32]:
    """The listing `proc_listallpids` gave into `pids` (`got` of them) after
    it counted `count`: either failure raised, and a listing that filled the
    room refused, since processes may have been left out."""
    _ = _checked("proc_listallpids(NULL, 0)", count)
    _ = _checked("proc_listallpids", got)
    if Int(got) >= len(pids):
        raise MacSysError.refused(
            "proc_listallpids",
            "more than "
            + String(len(pids) - Int(count))
            + " processes started while the pids were read",
        )
    pids.resize(Int(got), Int32(0))
    return pids^


def all_pids() raises MacSysError -> List[Int32]:
    """Every process's pid, as `proc_listallpids` lists them.

    Raises a `MacSysError`: a failed call by its errno (ENOSYS on a system
    that is not Darwin), and a listing that filled its room, as its reason.
    """
    var count = _pid_count()
    var pids = List[Int32](length=_pid_room(count), fill=Int32(0))
    var got = _list_pids(pids)
    return _listed(count, got, pids^)


def _pidinfo_call(pid: Int32, flavor: String) -> String:
    return "proc_pidinfo(" + String(pid) + ", " + flavor + ")"


def _answered(call: String, rc: Int64) raises MacSysError -> Bool:
    """Whether a proc_pidinfo answered (rc 0); False for a process that is
    not there (ESRCH); a short answer, and every other errno, raised."""
    if rc == _SHORT:
        raise MacSysError.refused(call, "an answer shorter than its struct")
    try:
        _ = _checked(call, rc)
    except e:
        if e.errno == Errno.ESRCH:
            return False
        raise e^
    return True


def _short_answer(
    pid: Int32, rc: Int64, words: List[Int64], name: List[UInt8]
) raises MacSysError -> Optional[ProcShortInfo]:
    """The short info the shim answered `rc` with, in `words` (pid, uid,
    ruid, zombie) and `name`."""
    if not _answered(_pidinfo_call(pid, "PROC_PIDT_SHORTBSDINFO"), rc):
        return None
    return ProcShortInfo(
        Int32(words[0]),
        UInt32(words[1]),
        UInt32(words[2]),
        words[3] != 0,
        _c_text(name),
    )


def short_info(pid: Int32) raises MacSysError -> Optional[ProcShortInfo]:
    """The short BSD info of process `pid`; `None` when it is not there.

    Raises a `MacSysError`: a failed call by its errno, and an answer shorter
    than its struct, as its reason.
    """
    var words = List[Int64](length=4, fill=Int64(0))
    var name = List[UInt8](length=_NAME_CAP, fill=UInt8(0))
    var rc = _short_info(pid, words, name)
    return _short_answer(pid, rc, words, name)


def _start_answer(pid: Int32, rc: Int64, words: List[Int64]) raises MacSysError -> Optional[UInt64]:
    """The start time the shim answered `rc` with, in `words` (seconds,
    microseconds, zombie): `None` for a process gone or waiting to be
    reaped; the microseconds saturate at the top of UInt64."""
    if not _answered(_pidinfo_call(pid, "PROC_PIDTBSDINFO"), rc):
        return None
    if words[2] != 0:
        return None
    var seconds = UInt64(words[0])
    var micros = UInt64(words[1])
    comptime top = UInt64.MAX
    if seconds > top // 1_000_000:
        return top
    var whole = seconds * 1_000_000
    if micros > top - whole:
        return top
    return whole + micros


def start_time_usec(pid: Int32) raises MacSysError -> Optional[UInt64]:
    """When the live process `pid` started, in microseconds since the Unix
    epoch; `None` when there is no such process or it has exited and waits
    to be reaped. A pid below 1 names no process here (0 is the kernel's
    own task): `None`, with no call.

    Raises a `MacSysError`: a failed call by its errno, and an answer shorter
    than its struct, as its reason.
    """
    if pid < 1:
        return None
    var words = List[Int64](length=3, fill=Int64(0))
    var rc = _start_time(pid, words)
    return _start_answer(pid, rc, words)


def _rusage_answer(pid: Int32, rc: Int64, words: List[Int64]) raises MacSysError -> Optional[ProcRusage]:
    """The usage the shim answered `rc` with, in `words`."""
    if not _answered(
        "proc_pid_rusage(" + String(pid) + ", RUSAGE_INFO_V2)", rc
    ):
        return None
    return ProcRusage(
        UInt64(words[0]),
        UInt64(words[1]),
        UInt64(words[2]),
        UInt64(words[3]),
        UInt64(words[4]),
        UInt64(words[5]),
    )


def rusage_of(pid: Int32) raises MacSysError -> Optional[ProcRusage]:
    """What process `pid` has used; `None` when it is not there.

    Raises a `MacSysError`: a failed call by its errno.
    """
    var words = List[Int64](length=6, fill=Int64(0))
    var rc = _rusage(pid, words)
    return _rusage_answer(pid, rc, words)


def _open_files_answer(pid: Int32, rc: Int64) raises MacSysError -> Optional[UInt64]:
    """The count the shim answered (`rc` >= 0), or why not."""
    if not _answered(_pidinfo_call(pid, "PROC_PIDLISTFDS"), min(rc, Int64(0))):
        return None
    return UInt64(rc)


def open_files_of(pid: Int32) raises MacSysError -> Optional[UInt64]:
    """How many descriptors process `pid` holds open; `None` when it is not
    there. The list is asked for twice, its room and then its entries: a
    descriptor opened in between, past the room, is not counted.

    Raises a `MacSysError`: a failed call by its errno.
    """
    return _open_files_answer(pid, _open_files(pid))
