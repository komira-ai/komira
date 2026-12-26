# =============================================================================
# test_process_identity.mojo -- a process named by its pid and start time, and
# the alive check by that identity.
# =============================================================================
#
#   test_a_running_child_is_alive_by_its_identity
#       A running child has an identity with its pid and a start time that
#       reads the same twice, and that identity is alive. Catches: a start
#       time read from a field that changes while the process runs.
#   test_a_reused_pid_answers_gone
#       The identity of a running child with any other start time (as a new
#       process that got the old pid would have) is not alive. Catches: an
#       alive check by the pid alone.
#   test_a_zombie_and_a_reaped_process_answer_gone
#       Once the child has ended its identity is not alive, both while it is a
#       zombie (on Linux its entry still says Z) and after it is reaped.
#       Catches: a zombie counted as running.
#   test_no_process_has_no_identity
#       Pid 0, -1 and a pid above any Linux pid_max have no identity and
#       none is alive. Catches: pid 0 or a negative pid read as a process.
#   test_the_start_time_is_field_22_of_the_stat (Linux)
#       The start time equals field 22 of the child's /proc stat as `cut`
#       reads it. Catches: the fields counted wrongly on a real line.
#   test_the_stat_line_is_read_from_the_last_parenthesis
#       A name holding `)`, `(` and spaces does not move the fields; the
#       state Z is a zombie; a line ending at field 22 with no newline parses;
#       the largest 64-bit start parses. Catches: the fields counted from the
#       first `)`.
#   test_a_malformed_stat_line_is_refused
#       No `)`, an empty line, too few fields, a start time with a letter or
#       a sign, and one past 64 bits each give None. Catches: a garbage or wrapped start
#       time taken as an identity.
# =============================================================================

from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_false, assert_true

from supervisor.process_identity import (
    ProcessIdentity,
    _parse_proc_stat,
    _proc_stat_of,
    process_identity,
)
from supervisor.proc_ffi import (
    proc_close,
    proc_kqueue_exit_wait,
    proc_pidfd_open,
    proc_pidfd_wait,
)
from supervisor.supervisor import ChildSpec, Supervisor


# A pid no process has: above the largest pid_max Linux allows (2^22).
comptime _NO_SUCH_PID = Int32(2147483646)


def _running_cat(mut sup: Supervisor) raises -> Int32:
    """A child that runs until its stdin is closed."""
    var spec = ChildSpec("/bin/cat")
    spec.set_stdin_pipe()
    var pid = sup.spawn(spec)
    assert_true(pid > Int32(0), String(pid))
    return pid


def _wait_ended_unreaped(pid: Int32) raises:
    """Block until `pid` has ended, leaving it unreaped (a zombie)."""
    comptime if CompilationTarget.is_linux():
        var pidfd = proc_pidfd_open(pid)
        assert_true(pidfd >= Int32(0), "pidfd_open: " + String(pidfd))
        assert_equal(proc_pidfd_wait(pidfd, Int32(-1)), Int32(1))
        proc_close(pidfd)
    else:
        # 1: the exit was seen; -1: the pid is a zombie already, which the
        # kernel refuses to watch.
        var r = proc_kqueue_exit_wait(pid, Int32(600000))
        assert_true(r == Int32(1) or r == Int32(-1), String(r))


def _stat_line(name: String, state: String, start: String, tail: String) -> List[UInt8]:
    """A /proc stat line: pid, `(name)`, the state, 18 fields, the start
    time (field 22), then `tail`."""
    var s = "4242 (" + name + ") " + state
    for i in range(18):
        s += " " + String(i + 1)
    s += " " + start + tail
    var out = List[UInt8]()
    out.extend(s.as_bytes())
    return out^


def test_a_running_child_is_alive_by_its_identity() raises:
    var sup = Supervisor()
    var pid = _running_cat(sup)
    var first = process_identity(pid)
    assert_true(Bool(first), "a running child has an identity")
    var id = first.value()
    assert_equal(id.pid, pid)
    assert_true(id.start > UInt64(0), "a start time")
    assert_equal(process_identity(pid).value().start, id.start, "stable")
    assert_true(id.alive())
    sup.close_stdin()
    _ = sup.drain_pipe(sup.stdout_fd())
    _ = sup.drain_pipe(sup.stderr_fd())
    _ = sup.wait_exit()
    sup.close()
    print("  test_a_running_child_is_alive_by_its_identity: PASS")


def test_a_reused_pid_answers_gone() raises:
    var sup = Supervisor()
    var pid = _running_cat(sup)
    var id = process_identity(pid).value()
    assert_true(id.alive())
    assert_false(ProcessIdentity(pid=pid, start=id.start + 1).alive(), "later")
    assert_false(ProcessIdentity(pid=pid, start=id.start - 1).alive(), "earlier")
    sup.close_stdin()
    _ = sup.drain_pipe(sup.stdout_fd())
    _ = sup.drain_pipe(sup.stderr_fd())
    _ = sup.wait_exit()
    sup.close()
    print("  test_a_reused_pid_answers_gone: PASS")


def test_a_zombie_and_a_reaped_process_answer_gone() raises:
    var sup = Supervisor()
    var pid = _running_cat(sup)
    var id = process_identity(pid).value()
    sup.close_stdin()
    _ = sup.drain_pipe(sup.stdout_fd())
    _ = sup.drain_pipe(sup.stderr_fd())
    _wait_ended_unreaped(pid)
    assert_false(id.alive(), "a zombie is not alive")
    comptime if CompilationTarget.is_linux():
        var stat = _proc_stat_of(pid)
        assert_true(Bool(stat), "a zombie is still in /proc")
        assert_true(stat.value().zombie, "its state is Z")
        assert_equal(stat.value().start, id.start)
    assert_equal(sup.wait_exit().exit_code, Int32(0))
    assert_false(id.alive(), "a reaped process is not alive")
    sup.close()
    print("  test_a_zombie_and_a_reaped_process_answer_gone: PASS")


def test_no_process_has_no_identity() raises:
    for pid in [Int32(0), Int32(-1), _NO_SUCH_PID]:
        assert_false(Bool(process_identity(pid)), String(pid))
        assert_false(ProcessIdentity(pid=pid, start=UInt64(1)).alive())
    print("  test_no_process_has_no_identity: PASS")


def test_the_start_time_is_field_22_of_the_stat() raises:
    var spec = ChildSpec.shell("cut -d' ' -f22 /proc/$$/stat; read l; exit 0")
    spec.set_stdin_pipe()
    var sup = Supervisor()
    var pid = sup.spawn(spec)
    assert_true(pid > Int32(0), String(pid))
    var line = sup.read_blocking(sup.stdout_fd()).text
    assert_equal(String(process_identity(pid).value().start) + "\n", line)
    sup.close_stdin()
    _ = sup.drain_pipe(sup.stdout_fd())
    _ = sup.drain_pipe(sup.stderr_fd())
    assert_equal(sup.wait_exit().exit_code, Int32(0))
    sup.close()
    print("  test_the_start_time_is_field_22_of_the_stat: PASS")


def test_the_stat_line_is_read_from_the_last_parenthesis() raises:
    var odd = _parse_proc_stat(_stat_line("a) (b c) d", "S", "987654", " 20 21\n"))
    assert_true(Bool(odd))
    assert_equal(odd.value().start, UInt64(987654))
    assert_false(odd.value().zombie)
    var zombie = _parse_proc_stat(_stat_line("z", "Z", "77", " 1\n"))
    assert_true(zombie.value().zombie, "state Z")
    assert_equal(zombie.value().start, UInt64(77))
    var short = _parse_proc_stat(_stat_line("e", "R", "12", ""))
    assert_equal(short.value().start, UInt64(12), "ends at field 22")
    var top = _parse_proc_stat(_stat_line("m", "S", "18446744073709551615", "\n"))
    assert_equal(top.value().start, UInt64.MAX, "the largest start")
    print("  test_the_stat_line_is_read_from_the_last_parenthesis: PASS")


def test_a_malformed_stat_line_is_refused() raises:
    var no_paren = List[UInt8]()
    no_paren.extend("4242 cat S 1 2 3".as_bytes())
    assert_false(Bool(_parse_proc_stat(no_paren)), "no )")
    assert_false(Bool(_parse_proc_stat(List[UInt8]())), "empty")
    var few = List[UInt8]()
    few.extend("4242 (cat) S 1 2 3\n".as_bytes())
    assert_false(Bool(_parse_proc_stat(few)), "too few fields")
    assert_false(
        Bool(_parse_proc_stat(_stat_line("c", "S", "12a", "\n"))), "a letter"
    )
    assert_false(
        Bool(_parse_proc_stat(_stat_line("c", "S", "-5", "\n"))), "a sign"
    )
    assert_false(
        Bool(_parse_proc_stat(_stat_line("c", "S", "18446744073709551616", "\n"))),
        "past 64 bits",
    )
    print("  test_a_malformed_stat_line_is_refused: PASS")


def main() raises:
    test_a_running_child_is_alive_by_its_identity()
    test_a_reused_pid_answers_gone()
    test_a_zombie_and_a_reaped_process_answer_gone()
    test_no_process_has_no_identity()
    comptime if CompilationTarget.is_linux():
        test_the_start_time_is_field_22_of_the_stat()
    else:
        print("  SKIP (not Linux: no /proc): test_the_start_time_is_field_22_of_the_stat")
    test_the_stat_line_is_read_from_the_last_parenthesis()
    test_a_malformed_stat_line_is_refused()
    print("PASS test_process_identity")
