# =============================================================================
# hostkeeper_hook tests: the readers of `systemctl show` and `launchctl
# print` (`unit_text.mojo`).
# =============================================================================
#
# What these tests hold, ported from the parsing cases of hostkeeper's
# `crates/hostkeeper-observe/tests/adapters.rs`, `tests/restarts.rs` and
# `crates/hostkeeper-launchd/tests/launchctl.rs` (the cases that run a
# program are the ports' tests):
#   * `systemctl show`: the states and the main process id, the restarts
#     (count, result, exit code), every text that is an error and the exact
#     message it gives, a key printed twice, a line with no `=`;
#   * `launchctl print`: every state and fixture, the numbers (pid, exit
#     code with or without a name, signal, runs), nested blocks, duplicates,
#     missing parts, indentation, and the texts of the errors.
# The fixtures are the Rust crate's `print-*.txt` with their `# ` header
# lines left out, as its helper leaves them out.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from hostkeeper_hook.unit_text import (
    JobState,
    JobStateKind,
    PrintedJob,
    SYSTEMCTL_SHOW_PROPERTIES,
    ShownActive,
    ShownRestarts,
    ShownUnit,
    UnitTextError,
    UnitTextErrorKind,
    read_launchctl_print,
    read_systemctl_show,
)

comptime _RUNNING = (
    "system/dev.hostkeeper.hostkeeper = {\n"
    "\tactive count = 1\n"
    "\tpath = /Library/LaunchDaemons/dev.hostkeeper.hostkeeper.plist\n"
    "\tstate = running\n"
    "\n"
    "\tprogram = /usr/local/bin/hostkeeper\n"
    "\targuments = {\n"
    "\t\t/usr/local/bin/hostkeeper\n"
    "\t\tdaemon\n"
    "\t}\n"
    "\n"
    "\tpid = 4242\n"
    "\tlast exit code = (never exited)\n"
    "}\n"
)
comptime _RUNNING_HEADER = (
    "# A hand-written sample of the `launchctl print` format, to be replaced"
    " by output captured on a\n"
    "# device.\n"
)
comptime _WAITING_0 = (
    "system/dev.hostkeeper.hostkeeper.step.web.cutover.7 = {\n"
    "\tactive count = 0\n"
    "\tstate = waiting\n"
    "\n"
    "\tprogram = /var/lib/hostkeeper/packages/web/current/bin/web\n"
    "\tlast exit code = 0\n"
    "}\n"
)
comptime _WAITING_3 = (
    "system/dev.hostkeeper.hostkeeper.step.web.cutover.7 = {\n"
    "\tactive count = 0\n"
    "\tstate = waiting\n"
    "\n"
    "\tprogram = /var/lib/hostkeeper/packages/web/current/bin/web\n"
    "\tlast exit code = 3\n"
    "}\n"
)
comptime _SIGNAL = (
    "system/dev.hostkeeper.hostkeeper.step.web.cutover.7 = {\n"
    "\tactive count = 0\n"
    "\tstate = not running\n"
    "\n"
    "\tprogram = /var/lib/hostkeeper/packages/web/current/bin/web\n"
    "\tlast terminating signal = Killed: 9\n"
    "}\n"
)
comptime _SPAWN_SCHEDULED = (
    "system/dev.hostkeeper.hostkeeper = {\n"
    "\tactive count = 0\n"
    "\tstate = spawn scheduled\n"
    "\n"
    "\tprogram = /usr/local/bin/hostkeeper\n"
    "\tlast exit code = 1\n"
    "}\n"
)
comptime _UNKNOWN_LINES = (
    "system/dev.hostkeeper.hostkeeper = {\n"
    "\n"
    "\n"
    "    active count = 1\n"
    "    a line without an equals sign\n"
    "    path = /Library/LaunchDaemons/dev.hostkeeper.hostkeeper.plist\n"
    "    endpoints = {\n"
    '        "dev.hostkeeper.socket" = {\n'
    "            port = 0\n"
    "            state = active\n"
    "        }\n"
    "    }\n"
    "    future key = some future value\n"
    "    state = running\n"
    "\n"
    "      properties = keepalive | runatload\n"
    "    event triggers = {\n"
    "        example.trigger => {\n"
    "            state = active\n"
    "        }\n"
    "    }\n"
    "\n"
    "    pid = 4242\n"
    "\n"
    "    last exit code = (never exited)\n"
    "}\n"
    "this line follows the closing brace and is ignored\n"
)
comptime _UNKNOWN_STATE = (
    "system/dev.hostkeeper.hostkeeper = {\n"
    "\tstate = frobnicating\n"
    "\tpid = 17\n"
    "}\n"
)
comptime _TRUNCATED = (
    "system/dev.hostkeeper.hostkeeper = {\n"
    "\tstate = running\n"
    "\tpid = 4242\n"
    "\targuments = {\n"
    "\t\t/usr/local/bin/hostkeeper\n"
    "\t}\n"
)


# -- helpers ---------------------------------------------------------------------


def _some(value: Int) -> Optional[Int]:
    return Optional[Int](value)


def _none() -> Optional[Int]:
    return Optional[Int]()


def _restarts(
    count: Int, result: String, exit_status: Optional[Int]
) -> Optional[ShownRestarts]:
    return Optional[ShownRestarts](
        ShownRestarts(count, String(result), exit_status)
    )


def _no_restarts() -> Optional[ShownRestarts]:
    return Optional[ShownRestarts]()


def _unit(
    active: ShownActive,
    sub: String,
    main_pid: Optional[Int],
    var restarts: Optional[ShownRestarts],
) -> ShownUnit:
    return ShownUnit(active, String(sub), main_pid, restarts^)


def _shown(text: String) raises -> ShownUnit:
    var unit: ShownUnit
    try:
        unit = read_systemctl_show(text)
    except e:
        raise Error("read_systemctl_show raised: " + e.message)
    return unit^


def _show_error(text: String) -> String:
    """The message `read_systemctl_show` raises; a marker when it raises
    none."""
    try:
        _ = read_systemctl_show(text)
    except e:
        return e.message
    return String("<read_systemctl_show did not raise>")


def _expect_shown(text: String, want: ShownUnit, label: String) raises:
    var got = _shown(text)
    assert_true(got == want, label + ": " + String(got) + " != " + String(want))


def _printed(text: String) raises -> PrintedJob:
    var job: PrintedJob
    try:
        job = read_launchctl_print(text)
    except e:
        raise Error("read_launchctl_print raised: " + e.message)
    return job^


def _print_error(text: String) -> UnitTextError:
    """The error `read_launchctl_print` raises; a `show` marker when it
    raises none."""
    try:
        _ = read_launchctl_print(text)
    except e:
        return UnitTextError(e.kind, e.message, e.key, e.value)
    return UnitTextError.show("<read_launchctl_print did not raise>")


def _info(
    var state: JobState,
    pid: Optional[Int],
    exit_status: Optional[Int],
    signal: Optional[Int],
) -> PrintedJob:
    return PrintedJob(state^, pid, exit_status, signal, _none())


def _expect_printed(text: String, want: PrintedJob, label: String) raises:
    var got = _printed(text)
    assert_true(got == want, label + ": " + String(got) + " != " + String(want))


def _expect_print_error(text: String, want: UnitTextError, label: String) raises:
    var got = _print_error(text)
    assert_true(got == want, label + ": " + String(got) + " != " + String(want))


def _job(
    first: String,
    second: String = "",
    third: String = "",
    fourth: String = "",
    fifth: String = "",
) -> String:
    """A job block holding the given lines (tab indented) after its
    header."""
    var out = String("system/x = {\n")
    if first.byte_length() > 0:
        out += "\t" + first + "\n"
    if second.byte_length() > 0:
        out += "\t" + second + "\n"
    if third.byte_length() > 0:
        out += "\t" + third + "\n"
    if fourth.byte_length() > 0:
        out += "\t" + fourth + "\n"
    if fifth.byte_length() > 0:
        out += "\t" + fifth + "\n"
    out += "}\n"
    return out^


def _exit_of(line: String) raises -> Optional[Int]:
    return _printed(_job("state = waiting", line)).last_exit_status


def _signal_of(line: String) raises -> Optional[Int]:
    return _printed(_job("state = waiting", line)).last_terminating_signal


def _same(a: Optional[Int], b: Optional[Int]) -> Bool:
    if a:
        return Bool(b) and a.value() == b.value()
    return not b


# -- systemctl show (adapters.rs) -----------------------------------------------


# Ports `systemd_asks_for_the_state_and_restart_properties_of_one_unit`: the
# properties asked for, and a systemd that prints no `NRestarts` gives none.
def test_systemd_asks_for_the_state_and_restart_properties_of_one_unit() raises:
    assert_equal(
        String(SYSTEMCTL_SHOW_PROPERTIES),
        "--property=ActiveState,SubState,MainPID,LoadState,NRestarts,Result,ExecMainCode,ExecMainStatus",
    )
    _expect_shown(
        "ActiveState=active\nSubState=running\nMainPID=4242\nLoadState=loaded\n",
        _unit(ShownActive.ACTIVE, "running", _some(4242), _no_restarts()),
        "no NRestarts",
    )


def _show(load: String, active: String, pid: String) -> String:
    return (
        "LoadState="
        + load
        + "\nActiveState="
        + active
        + "\nSubState=sub\nMainPID="
        + pid
        + "\n"
    )


def _expect_state(
    load: String,
    active: String,
    pid: String,
    want: ShownActive,
    want_pid: Optional[Int],
) raises:
    _expect_shown(
        _show(load, active, pid),
        _unit(want, "sub", want_pid, _no_restarts()),
        load + " " + active + " " + pid,
    )


# Ports `systemd_states_map_to_the_port_states`.
def test_systemd_states_map_to_the_port_states() raises:
    _expect_state("loaded", "active", "7", ShownActive.ACTIVE, _some(7))
    _expect_state("loaded", "reloading", "7", ShownActive.ACTIVE, _some(7))
    _expect_state("loaded", "refreshing", "7", ShownActive.ACTIVE, _some(7))
    _expect_state("loaded", "active", "0", ShownActive.ACTIVE, _none())
    _expect_state("loaded", "inactive", "0", ShownActive.INACTIVE, _none())
    _expect_state("loaded", "failed", "0", ShownActive.FAILED, _none())
    _expect_state("loaded", "activating", "9", ShownActive.ACTIVATING, _some(9))
    _expect_state(
        "loaded", "deactivating", "9", ShownActive.DEACTIVATING, _some(9)
    )
    _expect_state("not-found", "inactive", "0", ShownActive.NOT_FOUND, _none())
    _expect_state("masked", "inactive", "0", ShownActive.INACTIVE, _none())


# Ports `systemd_failures_are_errors_never_states`, its cases that are a text
# (the cases of a runner that timed out, exited badly or was capped are the
# port's; a `String` is never invalid UTF-8).
def test_systemd_failures_are_errors_never_states() raises:
    assert_equal(
        _show_error("ActiveState=active\nSubState=running\nMainPID=1\n"),
        "systemctl show printed no LoadState",
    )
    assert_equal(
        _show_error("LoadState=loaded\nSubState=running\nMainPID=1\n"),
        "systemctl show printed no ActiveState",
    )
    assert_equal(
        _show_error("LoadState=loaded\nActiveState=active\nMainPID=1\n"),
        "systemctl show printed no SubState",
    )
    assert_equal(
        _show_error("LoadState=loaded\nActiveState=active\nSubState=running\n"),
        "systemctl show printed no MainPID",
    )
    assert_equal(
        _show_error(
            "LoadState=loaded\nActiveState=active\nSubState=running\nMainPID=-1\n"
        ),
        'MainPID "-1" is not a number',
    )
    assert_equal(
        _show_error(
            "LoadState=loaded\nActiveState=maintenance\nSubState=x\nMainPID=0\n"
        ),
        'ActiveState "maintenance" is not one this daemon knows',
    )
    assert_equal(_show_error(""), "systemctl show printed no LoadState")


# Ports `systemd_reads_the_restarts_of_a_crash_loop_a_start_limit_and_a_healthy_unit`.
def test_systemd_reads_the_restarts_of_a_crash_loop_a_start_limit_and_a_healthy_unit() raises:
    _expect_shown(
        "Result=exit-code\nNRestarts=89\nExecMainCode=1\nExecMainStatus=1\n"
        "MainPID=0\nLoadState=loaded\nActiveState=activating\n"
        "SubState=auto-restart\n",
        _unit(
            ShownActive.ACTIVATING,
            "auto-restart",
            _none(),
            _restarts(89, "exit-code", _some(1)),
        ),
        "crash loop",
    )
    _expect_shown(
        "Result=start-limit-hit\nNRestarts=5\nExecMainCode=1\nExecMainStatus=1\n"
        "MainPID=0\nLoadState=loaded\nActiveState=failed\nSubState=failed\n",
        _unit(
            ShownActive.FAILED,
            "failed",
            _none(),
            _restarts(5, "start-limit-hit", _some(1)),
        ),
        "start limit",
    )
    _expect_shown(
        "Result=success\nNRestarts=0\nExecMainCode=0\nExecMainStatus=0\n"
        "MainPID=4242\nLoadState=loaded\nActiveState=active\nSubState=running\n",
        _unit(
            ShownActive.ACTIVE,
            "running",
            _some(4242),
            _restarts(0, "success", _none()),
        ),
        "healthy",
    )


comptime _BOUNDARY_BASE = (
    "LoadState=loaded\nActiveState=failed\nSubState=failed\nMainPID=0\n"
)


def _expect_boundary(
    extra: String, want: Optional[ShownRestarts]
) raises:
    _expect_shown(
        String(_BOUNDARY_BASE) + extra,
        _unit(ShownActive.FAILED, "failed", _none(), want.copy()),
        extra,
    )


# Ports `systemd_restarts_boundaries`.
def test_systemd_restarts_boundaries() raises:
    _expect_boundary(
        "NRestarts=3\nResult=signal\nExecMainCode=2\nExecMainStatus=9\n",
        _restarts(3, "signal", _none()),
    )
    _expect_boundary(
        "NRestarts=3\nResult=core-dump\nExecMainCode=3\nExecMainStatus=11\n",
        _restarts(3, "core-dump", _none()),
    )
    _expect_boundary(
        "NRestarts=4294967295\nResult=exit-code\nExecMainCode=1\n"
        "ExecMainStatus=255\n",
        _restarts(4294967295, "exit-code", _some(255)),
    )
    _expect_boundary(
        "NRestarts=1\nResult=exit-code\nExecMainCode=1\nExecMainStatus=-2\n",
        _restarts(1, "exit-code", _some(-2)),
    )
    _expect_boundary("NRestarts=2\n", _restarts(2, "", _none()))
    _expect_boundary(
        "Result=exit-code\nExecMainCode=1\nExecMainStatus=1\n", _no_restarts()
    )
    _expect_boundary("", _no_restarts())
    _expect_shown(
        "LoadState=not-found\nActiveState=inactive\nSubState=dead\nMainPID=0\n"
        "NRestarts=0\nResult=success\nExecMainCode=0\nExecMainStatus=0\n",
        _unit(ShownActive.NOT_FOUND, "dead", _none(), _no_restarts()),
        "not found",
    )


comptime _RESTARTS_BASE = (
    "LoadState=loaded\nActiveState=active\nSubState=running\nMainPID=7\n"
)


# Ports `systemd_restart_properties_it_cannot_read_are_errors`.
def test_systemd_restart_properties_it_cannot_read_are_errors() raises:
    assert_equal(
        _show_error(String(_RESTARTS_BASE) + "NRestarts=-1\n"),
        'NRestarts "-1" is not a number',
    )
    assert_equal(
        _show_error(String(_RESTARTS_BASE) + "NRestarts=4294967296\n"),
        'NRestarts "4294967296" is not a number',
    )
    assert_equal(
        _show_error(String(_RESTARTS_BASE) + "NRestarts=1\nExecMainCode=1\n"),
        'ExecMainStatus "" is not a number',
    )
    assert_equal(
        _show_error(
            String(_RESTARTS_BASE)
            + "NRestarts=1\nExecMainCode=1\nExecMainStatus=x\n"
        ),
        'ExecMainStatus "x" is not a number',
    )


# Reading rules the Rust reader has in its body: a key printed twice keeps its
# last value, a line without `=` is ignored, a value may hold `=` or be empty
# and is not trimmed, a CRLF ends a line, an unknown property is ignored.
def test_a_duplicated_key_keeps_the_last_and_odd_lines_are_read_as_rust_reads_them() raises:
    _expect_shown(
        "LoadState=loaded\nActiveState=failed\nActiveState=active\n"
        "SubState=a\nSubState=b=c\nMainPID=3\nno equals sign here\nFuture=1\n",
        _unit(ShownActive.ACTIVE, "b=c", _some(3), _no_restarts()),
        "last of a duplicated key",
    )
    _expect_shown(
        "LoadState=loaded\r\nActiveState=active\r\nSubState=\r\nMainPID=0\r\n",
        _unit(ShownActive.ACTIVE, "", _none(), _no_restarts()),
        "crlf and an empty value",
    )
    assert_equal(
        _show_error("LoadState=loaded\nActiveState=active\nSubState=x\nMainPID= 7\n"),
        'MainPID " 7" is not a number',
    )
    assert_equal(
        _show_error(
            "LoadState=not-found\nActiveState=maintenance\nSubState=x\nMainPID=0\n"
        ),
        "<read_systemctl_show did not raise>",
    )
    assert_equal(
        _show_error("LoadState=loaded\nActiveState=active\nSubState=x\nMainPID=+7\n"),
        "<read_systemctl_show did not raise>",
    )


# -- launchctl print (launchctl.rs) ----------------------------------------------


# Ports `a_running_job_has_its_pid`.
def test_a_running_job_has_its_pid() raises:
    _expect_printed(
        _RUNNING,
        _info(JobState(JobStateKind.RUNNING), _some(4242), _none(), _none()),
        "running",
    )


# Ports `a_waiting_job_that_exited_zero`.
def test_a_waiting_job_that_exited_zero() raises:
    _expect_printed(
        _WAITING_0,
        _info(JobState(JobStateKind.WAITING), _none(), _some(0), _none()),
        "waiting, exit 0",
    )


# Ports `a_waiting_job_that_exited_three`.
def test_a_waiting_job_that_exited_three() raises:
    _expect_printed(
        _WAITING_3,
        _info(JobState(JobStateKind.WAITING), _none(), _some(3), _none()),
        "waiting, exit 3",
    )


# Ports `a_job_killed_by_a_signal_has_no_exit_code`.
def test_a_job_killed_by_a_signal_has_no_exit_code() raises:
    var parsed = _printed(_SIGNAL)
    assert_true(_same(parsed.last_terminating_signal, _some(9)))
    assert_true(_same(parsed.last_exit_status, _none()))
    assert_true(parsed.state.kind == JobStateKind.NOT_RUNNING)


def _runs_job(runs: Optional[Int]) -> PrintedJob:
    return PrintedJob(
        JobState(JobStateKind.RUNNING), _some(4242), _none(), _none(), runs
    )


# Ports `a_jobs_runs_are_read_when_printed`.
def test_a_jobs_runs_are_read_when_printed() raises:
    _expect_printed(
        _job("state = running", "pid = 4242", "runs = 17"),
        _runs_job(_some(17)),
        "runs 17",
    )
    _expect_printed(
        _job("state = running", "pid = 4242", "runs = 0"),
        _runs_job(_some(0)),
        "runs 0",
    )
    _expect_printed(
        _job("state = running", "pid = 4242"), _runs_job(_none()), "no runs"
    )
    _expect_printed(
        _job("state = running", "pid = 4242", "endpoints = {", "runs = 9", "}"),
        _runs_job(_none()),
        "runs in a nested block",
    )
    _expect_print_error(
        _job("state = running", "runs = many"),
        UnitTextError.bad_value("runs", "many"),
        "runs many",
    )
    _expect_print_error(
        _job("state = running", "runs = -1"),
        UnitTextError.bad_value("runs", "-1"),
        "runs -1",
    )
    _expect_print_error(
        _job("state = running", "runs = 2", "runs = 3"),
        UnitTextError.duplicate("runs"),
        "runs twice",
    )


# Ports `a_spawn_scheduled_job`.
def test_a_spawn_scheduled_job() raises:
    _expect_printed(
        _SPAWN_SCHEDULED,
        _info(
            JobState(JobStateKind.SPAWN_SCHEDULED), _none(), _some(1), _none()
        ),
        "spawn scheduled",
    )


# Ports `an_unknown_state_keeps_its_word`.
def test_an_unknown_state_keeps_its_word() raises:
    var parsed = _printed(_UNKNOWN_STATE)
    assert_true(
        parsed.state == JobState(JobStateKind.OTHER, String("frobnicating"))
    )
    assert_equal(parsed.state.word(), "frobnicating")
    assert_true(_same(parsed.pid, _some(17)))


# Ports `a_truncated_print_is_refused`.
def test_a_truncated_print_is_refused() raises:
    _expect_print_error(_TRUNCATED, UnitTextError.truncated(), "truncated")


# Ports `an_unknown_extra_line_in_print_output_is_ignored`.
def test_an_unknown_extra_line_in_print_output_is_ignored() raises:
    assert_true(_printed(_UNKNOWN_LINES) == _printed(_RUNNING))
    _expect_printed(
        _UNKNOWN_LINES,
        _info(JobState(JobStateKind.RUNNING), _some(4242), _none(), _none()),
        "unknown lines",
    )


# Ports `a_fixture_header_is_not_a_job_header`: the comment lines a fixture
# starts with are what the Rust helper strips; unstripped they are no header.
def test_a_fixture_header_is_not_a_job_header() raises:
    var with_header = String(_RUNNING_HEADER) + String(_RUNNING)
    assert_true(with_header.startswith("# "))
    assert_false(String(_RUNNING).startswith("#"))
    _expect_print_error(
        with_header, UnitTextError.no_header(), "a fixture with its header"
    )


# Ports `no_text_is_empty`.
def test_no_text_is_empty() raises:
    _expect_print_error("", UnitTextError.empty(), "no text")
    _expect_print_error("  \n\t\n\n", UnitTextError.empty(), "blank lines")


# Ports `text_without_a_header_is_refused`.
def test_text_without_a_header_is_refused() raises:
    _expect_print_error(
        "state = running\n", UnitTextError.no_header(), "a bare line"
    )
    _expect_print_error(
        "Could not find service\n", UnitTextError.no_header(), "not loaded"
    )


# Ports `a_job_without_a_state`.
def test_a_job_without_a_state() raises:
    _expect_print_error(
        _job("pid = 3"), UnitTextError.no_state(), "a pid and no state"
    )
    _expect_print_error(
        "system/x = {\n}\n", UnitTextError.no_state(), "an empty job"
    )


# Ports `a_known_key_twice_is_refused`.
def test_a_known_key_twice_is_refused() raises:
    _expect_print_error(
        _job("state = running", "state = waiting"),
        UnitTextError.duplicate("state"),
        "state",
    )
    _expect_print_error(
        _job("state = running", "pid = 1", "pid = 2"),
        UnitTextError.duplicate("pid"),
        "pid",
    )
    _expect_print_error(
        _job("state = waiting", "last exit code = 1", "last exit status = 1"),
        UnitTextError.duplicate("last exit status"),
        "last exit status",
    )
    _expect_print_error(
        _job(
            "state = waiting",
            "last terminating signal = 9",
            "last terminating signal = 9",
        ),
        UnitTextError.duplicate("last terminating signal"),
        "last terminating signal",
    )


# Ports `values_that_are_not_numbers_are_refused`.
def test_values_that_are_not_numbers_are_refused() raises:
    _expect_print_error(
        _job("state = running", "pid = abc"),
        UnitTextError.bad_value("pid", "abc"),
        "pid abc",
    )
    _expect_print_error(
        _job("state = running", "pid = -4"),
        UnitTextError.bad_value("pid", "-4"),
        "pid -4",
    )
    _expect_print_error(
        _job("state = waiting", "last exit code = soon"),
        UnitTextError.bad_value("last exit code", "soon"),
        "exit soon",
    )
    _expect_print_error(
        _job("state = waiting", "last exit code = x: EX_CONFIG"),
        UnitTextError.bad_value("last exit code", "x: EX_CONFIG"),
        "exit x: EX_CONFIG",
    )
    _expect_print_error(
        _job("state = waiting", "last terminating signal = Killed: nine"),
        UnitTextError.bad_value("last terminating signal", "Killed: nine"),
        "signal Killed: nine",
    )


# Ports `an_exit_code_may_carry_a_name_and_either_spelling`.
def test_an_exit_code_may_carry_a_name_and_either_spelling() raises:
    assert_true(_same(_exit_of("last exit code = 78: EX_CONFIG"), _some(78)))
    assert_true(_same(_exit_of("last exit status = 78: EX_CONFIG"), _some(78)))
    assert_true(_same(_exit_of("last exit status = 5"), _some(5)))
    assert_true(_same(_exit_of("last exit code = (never exited)"), _none()))
    assert_true(_same(_exit_of("last exit status = (never exited)"), _none()))


# Ports `a_signal_is_a_name_and_number_or_a_number`.
def test_a_signal_is_a_name_and_number_or_a_number() raises:
    assert_true(_same(_signal_of("last terminating signal = Killed: 9"), _some(9)))
    assert_true(_same(_signal_of("last terminating signal = 15"), _some(15)))


# Ports `spaces_and_tabs_indent_alike`.
def test_spaces_and_tabs_indent_alike() raises:
    var spaces = "system/x = {\n    state = running\n    pid = 7\n}\n"
    var tabs = "system/x = {\n\t\tstate = running\n\t pid = 7\n}\n"
    var flat = "system/x = {\nstate = running\npid = 7\n}\n"
    var want = _info(
        JobState(JobStateKind.RUNNING), _some(7), _none(), _none()
    )
    _expect_printed(spaces, want, "spaces")
    _expect_printed(tabs, want, "tabs")
    _expect_printed(flat, want, "no indentation")


# Ports `nested_blocks_are_skipped_and_the_text_after_the_close_is_ignored`.
def test_nested_blocks_are_skipped_and_the_text_after_the_close_is_ignored() raises:
    var text = (
        "system/x = {\n\tstate = waiting\n\tinner = {\n\t\tstate = running\n"
        "\t\tdeeper = {\n\t\t\tpid = 9\n\t\t}\n\t\tpid = 8\n\t}\n}\n"
        "state = running\npid = 5\n"
    )
    _expect_printed(
        text,
        _info(JobState(JobStateKind.WAITING), _none(), _none(), _none()),
        "nested blocks",
    )


# Ports `a_line_without_an_equals_sign_is_ignored`.
def test_a_line_without_an_equals_sign_is_ignored() raises:
    _expect_printed(
        _job("just words", "state = exited", "key=nospaces"),
        _info(JobState(JobStateKind.NOT_RUNNING), _none(), _none(), _none()),
        "words and a key with no spaces",
    )


def _expect_word(
    word: String, kind: JobStateKind, other: String, printed: String
) raises:
    var parsed = _printed(_job("state = " + word))
    assert_true(
        parsed.state == JobState(kind, String(other)), word + ": " + String(parsed.state)
    )
    assert_equal(parsed.state.word(), printed, word)


# Ports `state_words_round_trip`.
def test_state_words_round_trip() raises:
    _expect_word("running", JobStateKind.RUNNING, "", "running")
    _expect_word("waiting", JobStateKind.WAITING, "", "waiting")
    _expect_word(
        "spawn scheduled",
        JobStateKind.SPAWN_SCHEDULED,
        "",
        "spawn scheduled",
    )
    _expect_word("xpcproxy", JobStateKind.SPAWNING, "", "xpcproxy")
    _expect_word("not running", JobStateKind.NOT_RUNNING, "", "not running")
    _expect_word("exited", JobStateKind.NOT_RUNNING, "", "not running")
    _expect_word("odd", JobStateKind.OTHER, "odd", "odd")


# Ports the parse part of `error_messages`: the text of each error of the
# reader, as an operator reads it, and the kind that says which it is.
def test_error_messages() raises:
    assert_equal(String(UnitTextError.empty()), "launchctl print wrote nothing")
    assert_equal(
        String(UnitTextError.no_header()),
        "launchctl print did not start with a job header",
    )
    assert_equal(
        String(UnitTextError.truncated()),
        "launchctl print ended before the job's closing brace",
    )
    assert_equal(
        String(UnitTextError.no_state()), "launchctl print has no state line"
    )
    assert_equal(
        String(UnitTextError.bad_value("pid", "x")),
        'launchctl print has "x" for "pid", which is not a number',
    )
    assert_equal(
        String(UnitTextError.duplicate("pid")),
        'launchctl print has "pid" more than once',
    )
    assert_true(UnitTextError.empty().kind == UnitTextErrorKind.EMPTY)
    assert_true(UnitTextError.no_header().kind == UnitTextErrorKind.NO_HEADER)
    assert_true(UnitTextError.truncated().kind == UnitTextErrorKind.TRUNCATED)
    assert_true(UnitTextError.no_state().kind == UnitTextErrorKind.NO_STATE)
    assert_true(
        UnitTextError.bad_value("a", "b").kind == UnitTextErrorKind.BAD_VALUE
    )
    assert_true(UnitTextError.duplicate("a").kind == UnitTextErrorKind.DUPLICATE)
    assert_true(UnitTextError.show("x").kind == UnitTextErrorKind.SYSTEMCTL_SHOW)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
