# =============================================================================
# supervisor.process_identity — a pid and a start time, which together name
# one process for as long as the host runs, and an alive check by them.
# =============================================================================
#
# A pid alone is reused once its process is reaped; the start time tells the
# old process from a new one that got its number. Linux reads both from
# `/proc/<pid>/stat`, read in the C shim (the start time in clock ticks since
# boot); macOS from
# `proc_pidinfo(PROC_PIDTBSDINFO)` in the C shim (microseconds since the Unix
# epoch). The unit is the host's, so an identity is compared only with another
# from the same host.
# =============================================================================

from std.sys.info import CompilationTarget

from .proc_ffi import proc_bsd_identity, proc_read_stat


@fieldwise_init
struct _ProcStat(Copyable, ImplicitlyCopyable, Movable):
    """What the process table says of one pid: its start time, and whether it
    is a zombie (ended, not yet reaped)."""

    var start: UInt64
    var zombie: Bool


@fieldwise_init
struct ProcessIdentity(Copyable, ImplicitlyCopyable, Movable):
    """One process: its pid and its start time, in the unit of the host's
    process table."""

    var pid: Int32
    var start: UInt64

    def alive(self) -> Bool:
        """Whether the process it names still runs: the pid is in the process
        table with the same start time, and is not a zombie. A pid reused by
        another process, a zombie and a reaped process all answer False."""
        var found = _proc_stat_of(self.pid)
        if not found:
            return False
        var stat = found.value()
        return stat.start == self.start and not stat.zombie


def process_identity(pid: Int32) -> Optional[ProcessIdentity]:
    """The identity of the process `pid` now; None when the process table has
    no such process (a pid below 1 names none). A zombie still has one on
    Linux; macOS gives none for a zombie."""
    var found = _proc_stat_of(pid)
    if not found:
        return None
    return ProcessIdentity(pid=pid, start=found.value().start)


def _proc_stat_of(pid: Int32) -> Optional[_ProcStat]:
    """The process table's entry for `pid`, None when there is none."""
    if pid <= Int32(0):
        return None
    comptime if CompilationTarget.is_macos():
        var start = UInt64(0)
        var zombie = Int32(0)
        if proc_bsd_identity(pid, start, zombie) != Int32(0):
            return None
        return _ProcStat(start=start, zombie=zombie != Int32(0))
    else:
        # A stat line is a few hundred bytes; a name is at most 64. A line
        # that does not fit is not taken.
        var buf = List[UInt8](length=4096, fill=UInt8(0))
        var n = proc_read_stat(pid, buf)
        if n < 0:
            return None
        buf.resize(n, UInt8(0))
        return _parse_proc_stat(buf)


def _parse_proc_stat(text: List[UInt8]) -> Optional[_ProcStat]:
    """The state (field 3) and the start time (field 22) of a Linux
    `/proc/<pid>/stat` line. The name (field 2) is in parentheses and may hold
    any byte, a `)` and spaces included, so the fields are counted from the
    last `)`. None when the line has no `)`, too few fields, or a start time
    that is not a decimal number that fits 64 bits."""
    var close = -1
    for i in range(len(text)):
        if text[i] == UInt8(ord(")")):
            close = i
    if close < 0:
        return None
    # Fields after the name, split on spaces: [0] is the state (field 3), and
    # the start time (field 22) is [19].
    var field = -1
    var in_field = False
    var state = UInt8(0)
    var start = UInt64(0)
    for i in range(close + 1, len(text)):
        var b = text[i]
        if b == UInt8(ord(" ")) or b == UInt8(ord("\n")):
            if in_field and field == 19:
                break
            in_field = False
            continue
        if not in_field:
            in_field = True
            field += 1
            if field == 0:
                state = b
        if field == 19:
            if b < UInt8(ord("0")) or b > UInt8(ord("9")):
                return None
            var d = UInt64(b - UInt8(ord("0")))
            if start > (UInt64.MAX - d) // UInt64(10):
                return None
            start = start * UInt64(10) + d
    if field < 19:
        return None
    return _ProcStat(start=start, zombie=state == UInt8(ord("Z")))
