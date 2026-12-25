# =============================================================================
# test_launch.mojo -- LaunchedChild.spawn: given descriptors, a new session,
# ids, and the macOS responsibility disclaim.
# =============================================================================
#
#   test_a_failure_in_the_child_comes_back_as_its_errno
#       A missing program answers -ENOENT, a missing working directory
#       -ENOENT, a directory as the program -EACCES, and no child is left
#       behind (the probe finds none). Catches: the exec failure lost (a pid
#       returned for a child that only exits 127), or the failed child never
#       reaped.
#   test_refusals_before_any_child
#       A negative descriptor is -EBADF, a spec with a stdin pipe -EINVAL, a
#       second spawn on one handle -EINVAL, and off macOS a disclaim -ENOTSUP;
#       signal and signal_group with no child answer -ESRCH, wait_exit the
#       all -1 ExitInfo, and a second wait_exit the first one's result. Catches: a disclaim silently ignored where it means
#       nothing, or a handle reused over a child it still holds.
#   test_the_child_reads_and_writes_the_given_descriptors
#       The child reads its stdin from the pipe the test gave and writes its
#       stdout and stderr to the two pipes given, each to its own; the test's
#       descriptors stay open after the spawn. Catches: streams swapped or not
#       wired, or the caller's descriptors closed by the spawn.
#   test_one_descriptor_serves_two_streams
#       stdout and stderr given the same pipe both land in it, in the order
#       written; the spec's closed environment reaches the child. Catches:
#       the source closed after its first copy.
#   test_a_standard_descriptor_lands_where_asked
#       With the test's own fd 0 made a pipe's write end and given as the
#       child's stdout and stderr (and another pipe as its stdin), the child's
#       output still reaches that pipe. Catches: copying in place, where the
#       child's new fd 0 overwrites the source of its fd 1 before it is read.
#   test_a_new_session_is_led_by_the_child
#       With set_new_session the child's session and process group (fields 6
#       and 5 of its /proc stat) are its pid, and process_group() is the pid;
#       with only the spec's own process group the group is its pid and the
#       session is not; with neither, the session is not the child's.
#       Catches: setsid not called, or setpgid called after setsid (refused).
#   test_signal_group_reaches_what_stays_in_the_session
#       A child that started a grandchild in its new session is ended with the
#       grandchild by one signal_group(SIGKILL): the shared pipe reaches end of
#       file (the grandchild held it); signal after the reap is -ESRCH.
#       Catches: the group signal sent to the pid alone (the read never ends).
#   test_ids_are_those_asked_for (root only)
#       The child runs with the uid, gid and supplementary groups asked for
#       (real and effective, and on Linux saved too), with no groups when none
#       are asked for, and a working directory only root may enter is refused
#       with -EACCES because it is entered after the drop. Catches: a step of
#       the drop skipped, the groups kept from this process, or the directory
#       entered as root.
#   test_ids_a_non_root_caller_cannot_take_are_refused (not root only)
#       Asking for uid 0 and gid 0 without the privilege is -EPERM and the
#       program does not run (nothing reaches its stdout). Catches: a failed
#       drop ignored and the program run as this user.
#   test_a_disclaimed_child_is_responsible_for_itself (macOS only)
#       With set_disclaim_responsibility the child's responsible pid is its
#       own; without it, not its own. Catches: the attribute not set.
#
# The root and non-root cases each skip with the reason printed when the test
# runs as the other (and both when root may not take another user's ids); the session case reads /proc and skips off Linux; the
# disclaim case is macOS's and runs in the beta stage's macOS run.
# =============================================================================

from std.ffi import external_call
from std.os import getenv, mkdir
from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_false, assert_true

from supervisor.launch import (
    ChildIds,
    ChildStdio,
    Launch,
    LaunchedChild,
    responsible_pid,
)
from supervisor.proc_ffi import (
    SIGKILL,
    proc_close,
    proc_probe_children,
    proc_write,
)
from supervisor.supervisor import ChildSpec, Supervisor


comptime _ENOENT = Int32(-2)
comptime _ESRCH = Int32(-3)
comptime _EBADF = Int32(-9)
comptime _EACCES = Int32(-13)
comptime _EPERM = Int32(-1)
comptime _EINVAL = Int32(-22)


def _pipe() raises -> Tuple[Int32, Int32]:
    """A pipe: (read end, write end)."""
    var fds: List[Int32] = [Int32(-1), Int32(-1)]
    # SAFETY: `fds` is a local list of two Int32 that outlives the call;
    # pipe(2) writes two descriptors into it and keeps no pointer.
    var rc = external_call["pipe", Int32](fds.unsafe_ptr())
    if rc != Int32(0):
        raise Error("pipe() failed")
    return (fds[0], fds[1])


def _is_open(fd: Int32) -> Bool:
    return external_call["fcntl", Int32](fd, Int32(1)) >= Int32(0)  # F_GETFD


def _read_all(fd: Int32) -> String:
    """Every byte until end of file, then the descriptor is closed."""
    var sup = Supervisor()
    var text = sup.drain_pipe(fd)
    proc_close(fd)
    return text


def _euid() raises -> String:
    var sup = Supervisor()
    assert_true(sup.spawn(ChildSpec.shell("id -u")) > Int32(0))
    var out = sup.drain_pipe(sup.stdout_fd())
    _ = sup.drain_pipe(sup.stderr_fd())
    _ = sup.wait_exit()
    sup.close()
    return String(out.strip())


def _run_on_one_pipe(var spec: ChildSpec, var launch_ids: Optional[ChildIds]) raises -> Tuple[Int32, String]:
    """Run `spec` with stdin and both output streams on one pipe of the
    test's (the stdin end is the read end, which the child does not read).
    Returns (spawn's result, what the child wrote)."""
    var p = _pipe()
    var launch = Launch(ChildStdio(p[0], p[1], p[1]))
    if launch_ids:
        launch.set_ids(launch_ids.take())
    var child = LaunchedChild()
    var rc = child.spawn(spec, launch)
    proc_close(p[1])
    var text = _read_all(p[0])
    if rc > Int32(0):
        assert_equal(child.wait_exit().exit_code, Int32(0), text)
    return (rc, text)


def test_a_failure_in_the_child_comes_back_as_its_errno() raises:
    var missing = _run_on_one_pipe(ChildSpec("/nonexistent/komira-launch"), None)
    assert_equal(missing[0], _ENOENT, "a missing program")
    assert_equal(missing[1], String(""))
    var spec = ChildSpec.shell("echo ran")
    spec.set_cwd("/nonexistent/komira-launch-dir")
    var no_dir = _run_on_one_pipe(spec^, None)
    assert_equal(no_dir[0], _ENOENT, "a missing working directory")
    assert_equal(no_dir[1], String(""), "nothing ran")
    var dir = _run_on_one_pipe(ChildSpec("/"), None)
    assert_equal(dir[0], _EACCES, "a directory is not a program")
    assert_false(proc_probe_children().any_child, "every failed child reaped")
    print("  test_a_failure_in_the_child_comes_back_as_its_errno: PASS")


def test_refusals_before_any_child() raises:
    var p = _pipe()
    var bad = Launch(ChildStdio(p[0], Int32(-1), p[1]))
    var child = LaunchedChild()
    assert_equal(child.spawn(ChildSpec.shell("true"), bad), _EBADF)
    var piped = ChildSpec.shell("true")
    piped.set_stdin_pipe()
    var good = Launch(ChildStdio(p[0], p[1], p[1]))
    assert_equal(child.spawn(piped, good), _EINVAL, "a stdin pipe")
    assert_equal(child.signal(SIGKILL), _ESRCH, "no child yet")
    assert_equal(child.signal_group(SIGKILL), _ESRCH, "no group")
    assert_equal(child.pid(), Int32(-1))
    assert_equal(child.wait_exit().exit_code, Int32(-1), "nothing to wait for")
    comptime if not CompilationTarget.is_macos():
        var disclaim = Launch(ChildStdio(p[0], p[1], p[1]))
        disclaim.set_disclaim_responsibility()
        assert_equal(child.spawn(ChildSpec.shell("true"), disclaim), Int32(-95))
        assert_equal(responsible_pid(Int32(1)), Int32(-95), "ENOTSUP")
    var pid = child.spawn(ChildSpec.shell("true"), good)
    assert_true(pid > Int32(0), String(pid))
    assert_equal(child.spawn(ChildSpec.shell("true"), good), _EINVAL, "again")
    assert_equal(child.pid(), pid, "the first child is kept")
    assert_equal(child.process_group(), Int32(-1), "no group asked for")
    proc_close(p[1])
    _ = _read_all(p[0])
    assert_equal(child.wait_exit().exit_code, Int32(0))
    assert_equal(child.wait_exit().exit_code, Int32(0), "the cached result")
    assert_equal(child.signal(SIGKILL), _ESRCH, "reaped")
    print("  test_refusals_before_any_child: PASS")


def test_the_child_reads_and_writes_the_given_descriptors() raises:
    var input = _pipe()
    var out = _pipe()
    var err = _pipe()
    var spec = ChildSpec.shell('read l; echo "out $l"; echo "err $l" >&2')
    var child = LaunchedChild()
    var pid = child.spawn(spec, Launch(ChildStdio(input[0], out[1], err[1])))
    assert_true(pid > Int32(0), String(pid))
    for fd in [input[0], out[1], err[1]]:
        assert_true(_is_open(fd), "the caller's descriptor stays open")
        proc_close(fd)
    assert_equal(proc_write(input[1], "ping\n".as_bytes()), 5)
    proc_close(input[1])
    assert_equal(_read_all(out[0]), String("out ping\n"))
    assert_equal(_read_all(err[0]), String("err ping\n"))
    assert_equal(child.wait_exit().exit_code, Int32(0))
    print("  test_the_child_reads_and_writes_the_given_descriptors: PASS")


def test_one_descriptor_serves_two_streams() raises:
    var spec = ChildSpec.shell('echo a; echo b >&2; echo "$WORD"')
    var env: List[String] = ["WORD=c"]
    spec.set_env(env^)
    var r = _run_on_one_pipe(spec^, None)
    assert_true(r[0] > Int32(0), String(r[0]))
    assert_equal(r[1], String("a\nb\nc\n"))
    print("  test_one_descriptor_serves_two_streams: PASS")


def test_a_standard_descriptor_lands_where_asked() raises:
    var input = _pipe()
    var out = _pipe()
    var saved = external_call["dup", Int32](Int32(0))
    assert_true(saved >= Int32(0), "the test runs with fd 0 open")
    _ = external_call["dup2", Int32](out[1], Int32(0))
    var child = LaunchedChild()
    var pid = child.spawn(
        ChildSpec.shell("echo hi; echo err >&2"),
        Launch(ChildStdio(input[0], Int32(0), Int32(0))),
    )
    _ = external_call["dup2", Int32](saved, Int32(0))
    proc_close(saved)
    proc_close(out[1])
    proc_close(input[0])
    proc_close(input[1])
    assert_true(pid > Int32(0), String(pid))
    assert_equal(_read_all(out[0]), String("hi\nerr\n"))
    assert_equal(child.wait_exit().exit_code, Int32(0))
    print("  test_a_standard_descriptor_lands_where_asked: PASS")


def _session_of_child(new_session: Bool, own_group: Bool) raises -> Tuple[Int32, String, Int32]:
    var p = _pipe()
    var launch = Launch(ChildStdio(p[0], p[1], p[1]))
    if new_session:
        launch.set_new_session()
    var spec = ChildSpec.shell("cut -d' ' -f5,6 /proc/$$/stat")
    if own_group:
        spec.set_own_process_group()
    var child = LaunchedChild()
    var pid = child.spawn(spec, launch)
    proc_close(p[1])
    var text = _read_all(p[0])
    assert_true(pid > Int32(0), String(pid))
    assert_equal(child.wait_exit().exit_code, Int32(0), text)
    return (pid, String(text.strip()), child.process_group())


def test_a_new_session_is_led_by_the_child() raises:
    var own = _session_of_child(True, True)
    assert_equal(own[1], String(own[0]) + " " + String(own[0]), "pgid and sid")
    assert_equal(own[2], own[0], "process_group() is the pid")
    var group = _session_of_child(False, True)
    assert_true(group[1].startswith(String(group[0]) + " "), "own group")
    assert_false(group[1].endswith(" " + String(group[0])), "not a session")
    assert_equal(group[2], group[0], "process_group() is the pid")
    var shared = _session_of_child(False, False)
    assert_false(
        shared[1].endswith(" " + String(shared[0])),
        "CONTROL: without a new session the session is not the child's",
    )
    assert_equal(shared[2], Int32(-1), "CONTROL: no group of its own")
    print("  test_a_new_session_is_led_by_the_child: PASS")


def test_signal_group_reaches_what_stays_in_the_session() raises:
    var p = _pipe()
    var launch = Launch(ChildStdio(p[0], p[1], p[1]))
    launch.set_new_session()
    var child = LaunchedChild()
    var pid = child.spawn(ChildSpec.shell("sleep 1000 & echo started; wait"), launch)
    proc_close(p[1])
    assert_true(pid > Int32(0), String(pid))
    var sup = Supervisor()
    assert_equal(sup.read_blocking(p[0]).text, String("started\n"))
    assert_equal(child.signal_group(SIGKILL), Int32(0))
    assert_equal(child.wait_exit().signal, SIGKILL)
    assert_equal(_read_all(p[0]), String(""), "the grandchild ended too")
    assert_equal(child.signal(SIGKILL), _ESRCH, "reaped")
    print("  test_signal_group_reaches_what_stays_in_the_session: PASS")


def _ids_of_child(var ids: ChildIds) raises -> String:
    var cmd = String("id -u; id -ru; id -g; id -rg; id -G")
    comptime if CompilationTarget.is_linux():
        cmd += "; grep -E '^(Uid|Gid):' /proc/self/status | tr -s '\\t' ' '"
    var r = _run_on_one_pipe(ChildSpec.shell(cmd), Optional(ids^))
    assert_true(r[0] > Int32(0), String(r[0]))
    return r[1]


def test_ids_are_those_asked_for() raises:
    var saved_ids = String("")
    comptime if CompilationTarget.is_linux():
        saved_ids = "Uid: 4242 4242 4242 4242\nGid: 4243 4243 4243 4243\n"
    var groups: List[UInt32] = [UInt32(4244), UInt32(4245)]
    assert_equal(
        _ids_of_child(ChildIds(UInt32(4242), UInt32(4243), groups^)),
        "4242\n4242\n4243\n4243\n4243 4244 4245\n" + saved_ids,
    )
    assert_equal(
        _ids_of_child(ChildIds(UInt32(4242), UInt32(4243), List[UInt32]())),
        "4242\n4242\n4243\n4243\n4243\n" + saved_ids,
        "no supplementary groups",
    )
    var root = getenv("TEST_TMPDIR")
    assert_true(root.byte_length() > 0, "TEST_TMPDIR is set by the runner")
    var private = root + "/launch_root_only"
    mkdir(private, mode=0o700)
    var spec = ChildSpec.shell("echo ran")
    spec.set_cwd(private)
    var refused = _run_on_one_pipe(
        spec^, Optional(ChildIds(UInt32(4242), UInt32(4243), List[UInt32]()))
    )
    assert_equal(refused[0], _EACCES, "entered as the new user")
    assert_equal(refused[1], String(""), "nothing ran")
    print("  test_ids_are_those_asked_for: PASS")


def test_ids_a_non_root_caller_cannot_take_are_refused() raises:
    var r = _run_on_one_pipe(
        ChildSpec.shell("echo ran"),
        Optional(ChildIds(UInt32(0), UInt32(0), [UInt32(0)])),
    )
    assert_equal(r[0], _EPERM)
    assert_equal(r[1], String(""), "the program did not run")
    print("  test_ids_a_non_root_caller_cannot_take_are_refused: PASS")


def _responsible_of_child(disclaim: Bool) raises -> Tuple[Int32, Int32]:
    var input = _pipe()
    var out = _pipe()
    var launch = Launch(ChildStdio(input[0], out[1], out[1]))
    if disclaim:
        launch.set_disclaim_responsibility()
    var child = LaunchedChild()
    var pid = child.spawn(ChildSpec("/bin/cat"), launch)
    proc_close(input[0])
    proc_close(out[1])
    assert_true(pid > Int32(0), String(pid))
    var responsible = responsible_pid(pid)
    proc_close(input[1])
    _ = _read_all(out[0])
    assert_equal(child.wait_exit().exit_code, Int32(0))
    return (pid, responsible)


def test_a_disclaimed_child_is_responsible_for_itself() raises:
    var own = _responsible_of_child(True)
    assert_equal(own[1], own[0], "disclaimed: responsible for itself")
    var kept = _responsible_of_child(False)
    assert_true(kept[1] > Int32(0), String(kept[1]))
    assert_true(kept[1] != kept[0], "CONTROL: kept: another is responsible")
    print("  test_a_disclaimed_child_is_responsible_for_itself: PASS")


def _may_take_ids() raises -> Int32:
    """0 when this process may take another user's ids, else what a launch
    as uid 4242 answered (-EPERM or -EINVAL for root in a user namespace or
    without CAP_SETUID and CAP_SETGID)."""
    var r = _run_on_one_pipe(
        ChildSpec.shell("true"),
        Optional(ChildIds(UInt32(4242), UInt32(4243), List[UInt32]())),
    )
    return Int32(0) if r[0] > Int32(0) else r[0]


def main() raises:
    # First: it asserts this process has no child at all.
    test_a_failure_in_the_child_comes_back_as_its_errno()
    test_refusals_before_any_child()
    test_the_child_reads_and_writes_the_given_descriptors()
    test_one_descriptor_serves_two_streams()
    test_a_standard_descriptor_lands_where_asked()
    comptime if CompilationTarget.is_linux():
        test_a_new_session_is_led_by_the_child()
    else:
        print("  SKIP (not Linux: no /proc): test_a_new_session_is_led_by_the_child")
    test_signal_group_reaches_what_stays_in_the_session()
    var euid = _euid()
    var may = _may_take_ids() if euid == "0" else Int32(-1)
    if euid == "0" and may != Int32(0):
        print(
            "  SKIP test_ids_are_those_asked_for and"
            " test_ids_a_non_root_caller_cannot_take_are_refused: euid 0"
            " without the privilege to take another user's ids (a user"
            " namespace or no CAP_SETUID and CAP_SETGID; a launch answered "
            + String(may)
            + ")"
        )
    elif euid == "0":
        test_ids_are_those_asked_for()
        print(
            "  SKIP test_ids_a_non_root_caller_cannot_take_are_refused: runs"
            " as root (euid 0), which may take any id"
        )
    else:
        print(
            "  SKIP test_ids_are_those_asked_for: not root (euid "
            + euid
            + "), which may not take another user's ids"
        )
        test_ids_a_non_root_caller_cannot_take_are_refused()
    comptime if CompilationTarget.is_macos():
        test_a_disclaimed_child_is_responsible_for_itself()
    else:
        print(
            "  SKIP (not macOS: TCC is macOS's; the beta stage's macOS run"
            " runs it): test_a_disclaimed_child_is_responsible_for_itself"
        )
    print("PASS test_launch")
