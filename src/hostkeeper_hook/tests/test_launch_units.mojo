# =============================================================================
# tests/test_launch_units.mojo -- the `launchctl` unit port: the command lines
# it runs, how it reads `launchctl print`, the labels it refuses, the wait
# after a start and the gate file a kickstart waits for. Every command goes
# through a scripted runner, so nothing here touches a real launchd. The
# starts that launchd refuses are in test_launch_units_start.mojo.
# =============================================================================

from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from runtime_paths import test_tmpdir

from hostkeeper_hook.launch_units import LAUNCHCTL, SETTLE_READS, LaunchUnits
from hostkeeper_hook.ports import (
    Clock,
    PortError,
    PortErrorKind,
    SystemClock,
    UnitState,
)
from hostkeeper_hook.runner import CommandRunner, RunFailed, Streams
from hostkeeper_hook.step import _debug_quoted

comptime LABEL = "js-agent"
comptime GONE = "/bin/launchctl: exit status: 113"


def print_line(label: String) -> String:
    return String(LAUNCHCTL) + " print system/" + label


def bootstrap_line() -> String:
    return String(LAUNCHCTL) + " bootstrap system /Library/LaunchDaemons/" + LABEL + ".plist"


def kick_line() -> String:
    return String(LAUNCHCTL) + " kickstart -k system/" + LABEL


def bootout_line() -> String:
    return String(LAUNCHCTL) + " bootout system/" + LABEL


@fieldwise_init
struct Answer(Copyable, Movable):
    """One scripted answer: the program's output, or its failure."""

    var ok: Bool
    var text: String


def good(text: String) -> Answer:
    return Answer(True, text.copy())


def bad(text: String) -> Answer:
    return Answer(False, text.copy())


struct Rule(Copyable, Movable):
    var line: String
    var answers: List[Answer]
    var at: Int

    def __init__(out self, var line: String, var answers: List[Answer]):
        self.line = line^
        self.answers = answers^
        self.at = 0


struct Script(CommandRunner, Movable):
    """A runner that answers each command line from a script: the answers of
    one line are given in order and the last one repeats. A line nobody
    scripted fails, and every line is recorded in `ran`."""

    var rules: List[Rule]
    var ran: List[String]

    def __init__(out self):
        self.rules = List[Rule]()
        self.ran = List[String]()

    def on(var self, line: String, var answers: List[Answer]) -> Self:
        self.rules.append(Rule(line.copy(), answers^))
        return self^

    def prints(var self, texts: List[String]) -> Self:
        var answers = List[Answer]()
        for text in texts:
            answers.append(good(text))
        self.rules.append(Rule(print_line(LABEL), answers^))
        return self^

    def print_answers(var self, var answers: List[Answer]) -> Self:
        self.rules.append(Rule(print_line(LABEL), answers^))
        return self^

    def ok(var self, line: String) -> Self:
        self.rules.append(Rule(line, [good("")]))
        return self^

    def print_count(self) -> Int:
        var count = 0
        for line in self.ran:
            if line == print_line(LABEL):
                count += 1
        return count

    def run(mut self, program: String, args: List[String]) raises RunFailed -> String:
        var line = program + " " + String(" ").join(args)
        self.ran.append(line)
        for i in range(len(self.rules)):
            if self.rules[i].line == line:
                var last = len(self.rules[i].answers) - 1
                var at = self.rules[i].at
                if at < last:
                    self.rules[i].at += 1
                else:
                    at = last
                var answer = self.rules[i].answers[at].copy()
                if answer.ok:
                    return answer.text.copy()
                raise RunFailed(answer.text.copy())
        raise RunFailed("unscripted command: " + line)

    def run_in(
        mut self, program: String, args: List[String], env: List[String]
    ) raises RunFailed -> String:
        raise RunFailed(program + ": run_in is not used by launchctl")

    def run_streams(
        mut self,
        program: String,
        args: List[String],
        env: List[String],
        keep: Int,
        limit_ms: Int,
    ) raises RunFailed -> Streams:
        raise RunFailed(program + ": run_streams is not used by launchctl")


struct Pauses(Clock, Movable):
    """A clock that waits for nothing and records every pause it was asked
    for, in milliseconds."""

    var spans: List[UInt64]

    def __init__(out self):
        self.spans = List[UInt64]()

    def now_ms(mut self) -> UInt64:
        return 0

    def pause_ms(mut self, ms: UInt64):
        self.spans.append(ms)


comptime Tool = LaunchUnits[Script, Pauses]


def tool(var script: Script) -> Tool:
    return Tool(script^, Pauses())


def print_with(state: String, extra: String) -> String:
    """What `launchctl print` prints of the service in `state`, with `extra`
    lines at the depth of the service's own properties."""
    return "system/" + LABEL + " = {\n\tstate = " + state + "\n" + extra + "}\n"


comptime DIED = "\truns = 2\n\tlast exit code = 1\n"
comptime CONFIG = "\truns = 1\n\tlast exit code = 78: EX_CONFIG\n"
comptime SIGNALLED = (
    "\truns = 2\n\tlast exit code = (never exited)\n\tlast terminating signal ="
    " Killed: 9\n"
)
comptime CLEAN = "\truns = 1\n\tlast exit code = 0\n"
comptime NEVER = "\truns = 0\n\tlast exit code = (never exited)\n"
comptime HELD = "/bin/launchctl: exit status: 5"


def assert_calls(got: List[String], want: List[String]) raises:
    assert_equal(String(" | ").join(got), String(" | ").join(want))
    assert_equal(len(got), len(want))


def show_err(mut units: Tool, label: String) -> Optional[PortError]:
    try:
        _ = units.show(label)
        return None
    except e:
        return Optional[PortError](e.copy())


def stop_err(mut units: Tool, label: String) -> Optional[PortError]:
    try:
        units.stop_no_block(label)
        return None
    except e:
        return Optional[PortError](e.copy())


def start_err(mut units: Tool, label: String) -> Optional[PortError]:
    try:
        units.start(label)
        return None
    except e:
        return Optional[PortError](e.copy())


def shown(mut units: Tool, label: String) raises -> UnitState:
    try:
        return units.show(label)
    except e:
        raise Error("show failed: " + String(e))


def assert_no_error(got: Optional[PortError], note: String) raises:
    if got:
        raise Error(note + ": unexpected error: " + String(got.value()))


def assert_refused(
    got: Optional[PortError], kind: PortErrorKind, message: String, note: String
) raises:
    if not got:
        raise Error(note + ": expected the error: " + message)
    assert_equal(got.value().message, message, note)
    assert_true(got.value().kind == kind, note)


def assert_command(got: Optional[PortError], message: String, note: String) raises:
    assert_refused(got, PortErrorKind.COMMAND, message, note)


def assert_state(got: UnitState, active: String, sub: String, note: String) raises:
    assert_equal(got.active, active, note)
    assert_equal(got.sub, sub, note)


def show_text_state(text: String) raises -> UnitState:
    var units = tool(Script().prints([text]))
    return shown(units, LABEL)


def show_text_err(text: String) -> Optional[PortError]:
    var units = tool(Script().prints([text]))
    return show_err(units, LABEL)


def assert_reads(printed: String, extra: String, active: String, sub: String) raises:
    var got = show_text_state(print_with(printed, extra))
    assert_state(got, active, sub, printed + " " + _debug_quoted(extra))


def test_show_prints_the_service_of_the_system_domain_and_reads_its_state() raises:
    var units = tool(Script().prints(["system/js-agent = {\n\tstate = running\n}\n"]))
    assert_state(shown(units, LABEL), "active", "running", "show")
    assert_calls(units.runner.ran, [print_line(LABEL)])


def test_the_states_launchd_prints_map_to_the_states_the_steps_know() raises:
    assert_reads("running", "", "active", "running")
    assert_reads("not running", "", "inactive", "dead")
    assert_reads("waiting", "", "inactive", "dead")
    assert_reads("exited", "", "inactive", "dead")
    assert_reads("spawn scheduled", "", "activating", "auto-restart")
    assert_reads("spawning", "", "activating", "start")
    assert_reads("xpcproxy", "", "activating", "start")
    assert_reads("SIGTERMed", "", "deactivating", "stop-sigterm")


def test_a_service_that_is_not_running_reads_by_how_it_last_ended() raises:
    assert_reads("not running", DIED, "failed", "failed")
    assert_reads("not running", CONFIG, "failed", "failed")
    assert_reads("not running", SIGNALLED, "failed", "failed")
    assert_reads("exited", DIED, "failed", "failed")
    assert_reads("waiting", DIED, "failed", "failed")
    assert_reads("waiting", SIGNALLED, "failed", "failed")
    assert_reads("not running", CLEAN, "inactive", "dead")
    assert_reads("not running", NEVER, "inactive", "dead")
    assert_reads("not running", "", "inactive", "dead")
    assert_reads("not running", "\tlast exit code = banana\n", "inactive", "dead")
    assert_reads("waiting", CLEAN, "inactive", "dead")
    assert_reads("exited", CLEAN, "inactive", "dead")


def test_a_spawn_scheduled_service_reads_by_how_it_last_ended_and_a_running_one_ignores_it() raises:
    assert_reads("spawn scheduled", DIED, "activating", "auto-restart")
    assert_reads("spawn scheduled", SIGNALLED, "activating", "auto-restart")
    assert_reads("spawn scheduled", NEVER, "activating", "auto-restart")
    assert_reads("spawn scheduled", "", "activating", "auto-restart")
    assert_reads("spawn scheduled", CLEAN, "activating", "start")
    assert_reads("running", DIED, "active", "running")
    assert_reads("running", "", "active", "running")


def test_a_crash_reads_as_crashed_and_a_clean_end_or_a_start_does_not() raises:
    assert_true(show_text_state(print_with("not running", DIED)).crashed())
    assert_true(show_text_state(print_with("spawn scheduled", DIED)).crashed())
    assert_false(show_text_state(print_with("not running", CLEAN)).crashed())
    assert_false(show_text_state(print_with("spawn scheduled", CLEAN)).crashed())
    assert_false(show_text_state(print_with("running", DIED)).crashed())


def test_an_exit_code_of_zero_with_a_terminating_signal_line_reads_as_a_bad_end() raises:
    var both = "\truns = 3\n\tlast exit code = 0\n\tlast terminating signal = Killed: 9\n"
    assert_reads("not running", both, "failed", "failed")
    assert_reads("exited", both, "failed", "failed")
    assert_reads("spawn scheduled", both, "activating", "auto-restart")
    assert_reads("running", both, "active", "running")


def test_a_negative_exit_code_is_a_bad_end() raises:
    for code in ["-1", "-9", "-15: Terminated"]:
        var extra = "\truns = 2\n\tlast exit code = " + String(code) + "\n"
        assert_reads("not running", extra, "failed", "failed")
        assert_reads("spawn scheduled", extra, "activating", "auto-restart")


def test_a_spawning_service_reads_as_a_start_however_it_last_ended() raises:
    for extra in [String(DIED), String(SIGNALLED), String(CLEAN), String(NEVER), String()]:
        assert_reads("spawning", extra, "activating", "start")


def test_a_service_launchd_is_executing_reads_as_a_start_however_it_last_ended() raises:
    for extra in [String(DIED), String(SIGNALLED), String(CLEAN), String(NEVER), String()]:
        assert_reads("xpcproxy", extra, "activating", "start")


def test_a_service_launchd_has_sent_sigterm_reads_as_stopping_however_it_last_ended() raises:
    for extra in [String(DIED), String(SIGNALLED), String(CLEAN), String(NEVER), String()]:
        assert_reads("SIGTERMed", extra, "deactivating", "stop-sigterm")


def test_a_state_launchd_never_printed_before_is_refused_by_name() raises:
    var got = show_text_err(print_with("frobnicating", ""))
    assert_refused(
        got,
        PortErrorKind.PARSE,
        'launchctl print printed the unknown state "frobnicating"',
        "unknown state",
    )


def test_only_the_services_own_state_line_counts_never_one_of_its_endpoints() raises:
    var nested = (
        'system/js-agent = {\n\tendpoints = {\n\t\t"x" = {\n\t\t\tstate ='
        " active\n\t\t}\n\t}\n\tstate = not running\n}\n"
    )
    assert_equal(show_text_state(nested).active, "inactive")
    var only_nested = (
        "system/js-agent = {\n\tendpoints = {\n\t\t\tstate = active\n\t}\n}\n"
    )
    assert_refused(
        show_text_err(only_nested),
        PortErrorKind.PARSE,
        "launchctl print printed no state",
        "endpoint only",
    )
    assert_refused(
        show_text_err(""),
        PortErrorKind.PARSE,
        "launchctl print printed no state",
        "empty",
    )


def test_a_property_that_only_starts_with_the_key_is_not_the_key() raises:
    var both = "system/js-agent = {\n\tstate_note = running\n\tstate = not running\n}\n"
    assert_equal(show_text_state(both).active, "inactive")
    var got = show_text_err("system/js-agent = {\n\tstate_note = running\n}\n")
    assert_true(Bool(got))
    assert_true(got.value().kind == PortErrorKind.PARSE)


def test_the_exit_of_an_endpoint_or_a_trigger_is_not_the_exit_of_the_service() raises:
    var nested = '\tendpoints = {\n\t\t"x" = {\n\t\t\tlast exit code = 1\n\t\t}\n\t}\n'
    assert_reads("not running", nested, "inactive", "dead")


def test_a_line_ending_in_a_carriage_return_is_read_without_it() raises:
    var text = "system/js-agent = {\r\n\tstate = running\r\n}\r\n"
    assert_state(show_text_state(text), "active", "running", "crlf")


def test_a_line_of_a_lone_tab_is_no_property() raises:
    var text = "system/js-agent = {\n\t\n\tstate = running\n\t\n}\n"
    assert_state(show_text_state(text), "active", "running", "lone tab")


def test_a_line_that_starts_with_whitespace_after_its_tab_is_not_the_services_own() raises:
    # A space, a no-break space, a next-line mark, an em space and an
    # ideographic space after the tab put a line a level deeper.
    var deeper = String("system/js-agent = {\n\tstate = not running\n")
    for lead in [String(" "), chr(0xA0), chr(0x85), chr(0x2003), chr(0x3000)]:
        deeper += "\t" + lead + "state = running\n"
    deeper += "\t" + chr(0xE9) + "state = running\n"
    deeper += "\t" + chr(0x2F00) + "state = running\n}\n"
    assert_equal(show_text_state(deeper).active, "inactive")


def test_a_runs_or_exit_code_that_is_not_in_range_is_not_a_number() raises:
    var huge = "99999999999999999999"
    assert_reads(
        "not running", "\tlast exit code = " + huge + "\n", "inactive", "dead"
    )
    assert_reads(
        "not running",
        "\tlast exit code = 9223372036854775808\n",
        "inactive",
        "dead",
    )
    assert_reads(
        "not running",
        "\tlast exit code = 9223372036854775807\n",
        "failed",
        "failed",
    )
    assert_reads(
        "not running",
        "\tlast exit code = -9223372036854775808\n",
        "failed",
        "failed",
    )
    assert_reads(
        "not running",
        "\tlast exit code = -9223372036854775809\n",
        "inactive",
        "dead",
    )
    assert_reads("not running", "\tlast exit code = 1x\n", "inactive", "dead")
    assert_reads("not running", "\tlast exit code = -\n", "inactive", "dead")
    assert_reads("not running", "\tlast exit code = +\n", "inactive", "dead")
    assert_reads("not running", "\tlast exit code = +0\n", "inactive", "dead")
    assert_reads("not running", "\tlast exit code = -0\n", "inactive", "dead")
    assert_reads("spawn scheduled", "\tlast exit code = +0\n", "activating", "start")
    assert_reads("spawn scheduled", "\tlast exit code = -0\n", "activating", "start")


def test_a_runs_value_with_a_plus_sign_is_a_number_and_one_with_a_minus_sign_is_not() raises:
    var after = print_with("not running", "\truns = 1\n")
    var plus = print_with("not running", "\truns = +2\n")
    var tool_plus = tool(
        Script().print_answers([good(plus), good(after)]).ok(kick_line())
    )
    assert_no_error(start_err(tool_plus, LABEL), "plus")
    assert_equal(len(tool_plus.clock.spans), SETTLE_READS)
    var minus = print_with("not running", "\truns = -2\n")
    var tool_minus = tool(
        Script().print_answers([good(minus), good(after)]).ok(kick_line())
    )
    assert_no_error(start_err(tool_minus, LABEL), "minus")
    assert_equal(len(tool_minus.clock.spans), 0)
    var huge = print_with("not running", "\truns = 99999999999999999999\n")
    var tool_huge = tool(
        Script().print_answers([good(huge), good(after)]).ok(kick_line())
    )
    assert_no_error(start_err(tool_huge, LABEL), "huge")
    assert_equal(len(tool_huge.clock.spans), 0)


def test_a_service_launchd_does_not_know_is_inactive_and_any_other_failure_is_an_error() raises:
    var gone = tool(Script().print_answers([bad(GONE)]))
    assert_state(shown(gone, LABEL), "inactive", "dead", "gone")
    for failure in [
        String("/bin/launchctl: exit status: 1"),
        String("/bin/launchctl: timed out after 10s"),
    ]:
        var units = tool(Script().print_answers([bad(failure)]))
        assert_refused(show_err(units, LABEL), PortErrorKind.COMMAND, failure, failure)


def test_only_the_exact_exit_status_113_means_the_service_is_not_loaded() raises:
    var gone = tool(Script().print_answers([bad(GONE)]))
    assert_true(not gone.is_active(LABEL))
    assert_no_error(stop_err(gone, LABEL), "stop of a service not loaded")
    assert_calls(gone.runner.ran, [print_line(LABEL), print_line(LABEL)])
    for other in [
        String("exit status: 11"),
        String("exit status: 1130"),
        String("exit status: 2113"),
        String("exit status: 13"),
    ]:
        var why = "/bin/launchctl: " + other
        var units = tool(Script().print_answers([bad(why)]))
        assert_command(show_err(units, LABEL), why, other)
        assert_command(stop_err(units, LABEL), why, other)
        assert_command(start_err(units, LABEL), why, other)
        assert_calls(
            units.runner.ran,
            [print_line(LABEL), print_line(LABEL), print_line(LABEL)],
        )


def refused_label(label: String) -> String:
    return (
        _debug_quoted(label)
        + " is not a launchd label (1 to 128 visible ASCII characters,"
        " no / or \\, not . or ..)"
    )


def test_a_label_is_one_plain_file_name_of_visible_ascii() raises:
    var labels = List[String]()
    labels.append("")
    labels.append("a/b")
    labels.append("a\\b")
    labels.append("a b")
    labels.append("a\tb")
    labels.append("a\nb")
    labels.append("a\x1fb")
    labels.append("a\x7fb")
    labels.append("a\x00b")
    labels.append("caf" + chr(0xE9))
    labels.append(chr(0x202E) + "gnp")
    labels.append(".")
    labels.append("..")
    labels.append(String("a") * 129)
    for label in labels:
        var units = tool(Script())
        assert_command(show_err(units, label), refused_label(label), "show")
        assert_true(Bool(stop_err(units, label)), "stop " + _debug_quoted(label))
        assert_true(Bool(start_err(units, label)), "start " + _debug_quoted(label))
        assert_false(units.is_active(label), "is_active " + _debug_quoted(label))
        assert_equal(len(units.runner.ran), 0, _debug_quoted(label))
    var fine = List[String]()
    fine.append(LABEL)
    fine.append("-x")
    fine.append("a.b")
    fine.append("..a")
    fine.append("a..")
    fine.append("!")
    fine.append("~")
    fine.append("[")
    fine.append("]")
    fine.append(String("a") * 128)
    for label in fine:
        var units = tool(Script().on(print_line(label), [bad(GONE)]))
        assert_state(shown(units, label), "inactive", "dead", label)


def test_a_label_refusal_quotes_the_label_as_rust_debug_does() raises:
    var units = tool(Script())
    assert_command(
        show_err(units, "a/b"),
        '"a/b" is not a launchd label (1 to 128 visible ASCII characters,'
        " no / or \\, not . or ..)",
        "slash",
    )
    assert_command(
        show_err(units, "a\tb"),
        '"a\\tb" is not a launchd label (1 to 128 visible ASCII characters,'
        " no / or \\, not . or ..)",
        "tab",
    )
    assert_command(
        show_err(units, "a\x1fb"),
        '"a\\u{1f}b" is not a launchd label (1 to 128 visible ASCII characters,'
        " no / or \\, not . or ..)",
        "control",
    )
    # A bidi override is escaped, so the refusal cannot read as another name.
    assert_command(
        show_err(units, chr(0x202E) + "gnp"),
        '"\\u{202e}gnp" is not a launchd label (1 to 128 visible ASCII'
        " characters, no / or \\, not . or ..)",
        "override",
    )


def test_stop_boots_a_loaded_service_out_of_the_system_domain_and_does_nothing_to_one_not_loaded() raises:
    var units = tool(
        Script()
        .print_answers([good(print_with("running", "")), bad(GONE)])
        .ok(bootout_line())
    )
    assert_no_error(stop_err(units, LABEL), "first stop")
    assert_no_error(stop_err(units, LABEL), "second stop")
    assert_calls(
        units.runner.ran, [print_line(LABEL), bootout_line(), print_line(LABEL)]
    )


def test_a_stop_does_not_boot_out_a_service_it_could_not_look_at() raises:
    var units = tool(
        Script().print_answers([bad("/bin/launchctl: exit status: 1")])
    )
    assert_command(
        stop_err(units, LABEL), "/bin/launchctl: exit status: 1", "stop"
    )
    assert_calls(units.runner.ran, [print_line(LABEL)])


def test_a_bootout_that_fails_is_the_error_of_the_stop() raises:
    var units = tool(
        Script()
        .prints([print_with("running", "")])
        .on(bootout_line(), [bad("/bin/launchctl: exit status: 5")])
    )
    assert_command(stop_err(units, LABEL), "/bin/launchctl: exit status: 5", "stop")


def test_bootout_is_run_by_the_stop_runner_and_nothing_else_is() raises:
    var units = tool(Script().prints([print_with("running", "")])).with_stop_runner(
        Script().ok(bootout_line())
    )
    assert_no_error(stop_err(units, LABEL), "stop")
    assert_calls(units.stopper.value().ran, [bootout_line()])
    assert_calls(units.runner.ran, [print_line(LABEL)])
    assert_no_error(start_err(units, LABEL), "start")
    assert_equal(len(units.stopper.value().ran), 1)


def test_a_start_of_a_service_launchd_has_begun_issues_no_kickstart() raises:
    for state in [String("running"), String("spawning"), String("xpcproxy")]:
        var units = tool(Script().prints([print_with(state, "")]))
        assert_no_error(start_err(units, LABEL), state)
        assert_calls(units.runner.ran, [print_line(LABEL)])


def test_a_kickstart_is_run_by_the_stop_runner() raises:
    var units = tool(
        Script().prints(
            [print_with("spawn scheduled", ""), print_with("running", "\truns = 1\n")]
        )
    ).with_stop_runner(Script().ok(kick_line()))
    assert_no_error(start_err(units, LABEL), "start")
    assert_calls(units.stopper.value().ran, [kick_line()])
    for line in units.runner.ran:
        assert_true(line != kick_line(), String(" | ").join(units.runner.ran))


def test_without_a_stop_runner_the_main_runner_boots_out() raises:
    var units = tool(
        Script().prints([print_with("running", "")]).ok(bootout_line())
    )
    assert_no_error(stop_err(units, LABEL), "stop")
    assert_calls(units.runner.ran, [print_line(LABEL), bootout_line()])


def test_start_bootstraps_the_plist_of_the_label_when_nothing_is_loaded() raises:
    var units = tool(
        Script()
        .print_answers([bad(GONE), good(print_with("running", ""))])
        .ok(bootstrap_line())
    )
    assert_no_error(start_err(units, LABEL), "start")
    assert_calls(
        units.runner.ran,
        [print_line(LABEL), bootstrap_line(), print_line(LABEL)],
    )
    assert_equal(len(units.clock.spans), 0)


def test_start_kicks_a_loaded_service_that_is_not_running_and_leaves_a_running_one() raises:
    var idle = print_with("not running", "\truns = 1\n")
    var units = tool(
        Script()
        .print_answers([good(idle), good(print_with("running", "\truns = 2\n"))])
        .ok(kick_line())
    )
    assert_no_error(start_err(units, LABEL), "kick")
    assert_calls(
        units.runner.ran, [print_line(LABEL), kick_line(), print_line(LABEL)]
    )
    var running = tool(Script().prints([print_with("running", "")]))
    assert_no_error(start_err(running, LABEL), "running")
    assert_calls(running.runner.ran, [print_line(LABEL)])


def test_a_start_of_a_service_whose_state_cannot_be_read_changes_nothing() raises:
    var units = tool(Script().prints(["system/x = {\n}\n"]))
    assert_refused(
        start_err(units, LABEL),
        PortErrorKind.PARSE,
        "launchctl print printed no state",
        "start",
    )
    assert_calls(units.runner.ran, [print_line(LABEL)])


def test_a_bootstrap_or_kickstart_that_fails_is_the_error_of_the_start() raises:
    var boot = tool(
        Script()
        .print_answers([bad(GONE)])
        .on(bootstrap_line(), [bad("/bin/launchctl: exit status: 5")])
    )
    assert_command(start_err(boot, LABEL), "/bin/launchctl: exit status: 5", "bootstrap")
    assert_calls(
        boot.runner.ran, [print_line(LABEL), bootstrap_line(), print_line(LABEL)]
    )
    var kick = tool(
        Script()
        .prints([print_with("not running", "")])
        .on(kick_line(), [bad("/bin/launchctl: exit status: 3")])
    )
    assert_command(start_err(kick, LABEL), "/bin/launchctl: exit status: 3", "kick")
    assert_calls(
        kick.runner.ran, [print_line(LABEL), kick_line(), print_line(LABEL)]
    )


def test_is_active_is_true_only_for_a_running_service() raises:
    var running = tool(Script().prints([print_with("running", "")]))
    assert_true(running.is_active(LABEL))
    var idle = tool(Script().prints([print_with("not running", "")]))
    assert_false(idle.is_active(LABEL))
    var scheduled = tool(Script().prints([print_with("spawn scheduled", "")]))
    assert_false(scheduled.is_active(LABEL))
    var stateless = tool(Script().prints(["system/x = {\n}\n"]))
    assert_false(stateless.is_active(LABEL))
    var failing = tool(Script().print_answers([bad("/bin/launchctl: exit status: 1")]))
    assert_false(failing.is_active(LABEL))
    var gone = tool(Script().print_answers([bad(GONE)]))
    assert_false(gone.is_active(LABEL))
    var slash = tool(Script())
    assert_false(slash.is_active("a/b"))
    assert_equal(len(slash.runner.ran), 0)


def test_a_label_that_begins_with_a_hyphen_is_never_an_option() raises:
    var units = tool(
        Script()
        .on(print_line("-x"), [bad(GONE), good(print_with("running", ""))])
        .ok(String(LAUNCHCTL) + " bootstrap system /Library/LaunchDaemons/-x.plist")
        .ok(String(LAUNCHCTL) + " bootout system/-x")
    )
    assert_no_error(start_err(units, "-x"), "start")
    assert_no_error(stop_err(units, "-x"), "stop")
    for line in units.runner.ran:
        var words = line.split(" ")
        for i in range(2, len(words)):
            assert_true(
                String(words[i]) != "-x",
                "a bare `-x` could be read as an option: " + line,
            )


def test_start_waits_for_a_service_launchd_has_bootstrapped_and_not_yet_started() raises:
    var idle = print_with("not running", "\truns = 0\n")
    var units = tool(
        Script()
        .print_answers(
            [
                bad(GONE),
                good(idle),
                good(idle),
                good(idle),
                good(print_with("running", "\truns = 1\n")),
            ]
        )
        .ok(bootstrap_line())
    )
    assert_no_error(start_err(units, LABEL), "start")
    assert_equal(len(units.clock.spans), 3)
    for span in units.clock.spans:
        assert_equal(span, UInt64(500))
    assert_equal(units.runner.print_count(), 5)


def test_the_wait_after_a_start_is_a_bounded_number_of_reads() raises:
    var units = tool(
        Script()
        .print_answers([bad(GONE), good(print_with("not running", ""))])
        .ok(bootstrap_line())
    )
    assert_no_error(start_err(units, LABEL), "start")
    assert_equal(len(units.clock.spans), SETTLE_READS)
    assert_equal(units.runner.print_count(), 1 + SETTLE_READS)


def test_a_program_that_dies_at_launch_ends_the_wait_and_reads_as_crashed() raises:
    var idle = print_with("not running", "")
    var died = print_with("not running", "\truns = 1\n\tlast exit code = 1\n")
    var units = tool(
        Script()
        .print_answers([bad(GONE), good(idle), good(died), good(died)])
        .ok(bootstrap_line())
    )
    assert_no_error(start_err(units, LABEL), "start")
    assert_equal(len(units.clock.spans), 1)
    assert_true(shown(units, LABEL).crashed())


def test_the_runs_of_the_run_before_do_not_end_the_wait_after_a_kickstart() raises:
    var before = print_with("not running", "\truns = 2\n\tlast exit code = 1\n")
    var running = print_with("running", "\truns = 3\n")
    var units = tool(
        Script()
        .print_answers([good(before), good(before), good(before), good(running)])
        .ok(kick_line())
    )
    assert_no_error(start_err(units, LABEL), "start")
    assert_equal(len(units.clock.spans), 2)
    assert_true(units.is_active(LABEL))


def test_more_runs_than_before_end_the_wait_though_the_state_is_still_not_running() raises:
    var before = print_with("not running", "\truns = 2\n")
    var after = print_with("not running", "\truns = 3\n")
    var units = tool(
        Script().print_answers([good(before), good(after)]).ok(kick_line())
    )
    assert_no_error(start_err(units, LABEL), "start")
    assert_equal(len(units.clock.spans), 0)


def test_a_runs_value_that_is_not_a_number_counts_as_no_runs() raises:
    var before = print_with("not running", "\truns = lots\n")
    var after = print_with("not running", "\truns = 1\n")
    var units = tool(
        Script().print_answers([good(before), good(after)]).ok(kick_line())
    )
    assert_no_error(start_err(units, LABEL), "start")
    assert_equal(len(units.clock.spans), 0)


def test_a_service_that_is_spawning_after_the_start_ends_the_wait() raises:
    var units = tool(
        Script()
        .print_answers([bad(GONE), good(print_with("spawning", ""))])
        .ok(bootstrap_line())
    )
    assert_no_error(start_err(units, LABEL), "start")
    assert_equal(len(units.clock.spans), 0)
    assert_equal(units.runner.print_count(), 2)


def test_a_service_that_could_not_be_read_after_the_start_ends_the_wait() raises:
    var afters = List[Answer]()
    afters.append(bad(GONE))
    afters.append(bad("/bin/launchctl: exit status: 1"))
    afters.append(good("system/x = {\n}\n"))
    for after in afters:
        var units = tool(
            Script()
            .print_answers([bad(GONE), after.copy()])
            .ok(bootstrap_line())
        )
        assert_no_error(start_err(units, LABEL), after.text)
        assert_equal(len(units.clock.spans), 0)
        assert_equal(units.runner.print_count(), 2)


def test_a_start_over_the_machines_clock_reads_the_service_once_after_its_bootstrap() raises:
    var units = LaunchUnits(
        Script()
        .print_answers([bad(GONE), good(print_with("running", ""))])
        .ok(bootstrap_line()),
        SystemClock(),
    )
    try:
        units.start(LABEL)
    except e:
        raise Error(String(e))
    assert_equal(units.runner.print_count(), 2)


def gate_in(name: String) raises -> String:
    var dir = test_tmpdir() + "/" + name
    makedirs(dir, exist_ok=True)
    return dir + "/flags"


def refused_kick(gate: String) -> String:
    return (
        "not kickstarting js-agent: "
        + gate
        + " is absent, KeepAlive holds the agent back until it exists, and"
        " kickstart would run it without"
    )


def test_a_kickstart_of_a_loaded_idle_agent_is_refused_while_the_gate_file_is_absent() raises:
    var gate = gate_in("launchd-gate")
    var units = tool(
        Script()
        .print_answers(
            [
                good(print_with("not running", "")),
                good(print_with("not running", "")),
                good(print_with("running", "")),
            ]
        )
        .ok(kick_line())
    ).with_gate(gate.copy())
    assert_command(start_err(units, LABEL), refused_kick(gate), "absent")
    assert_calls(units.runner.ran, [print_line(LABEL)])
    with open(gate, "w") as f:
        f.write("--pool=farm\n")
    assert_no_error(start_err(units, LABEL), "present")
    assert_equal(len(units.runner.ran), 4)
    assert_equal(units.runner.ran[1], print_line(LABEL))
    assert_equal(units.runner.ran[2], kick_line())
    assert_equal(units.runner.ran[3], print_line(LABEL))


def test_a_bootstrap_is_left_to_launchds_own_path_state_gate() raises:
    var gate = gate_in("launchd-gate-bootstrap")
    var units = tool(
        Script()
        .print_answers(
            [
                bad(GONE),
                good(print_with("not running", "")),
                good(print_with("running", "")),
            ]
        )
        .ok(bootstrap_line())
    ).with_gate(gate^)
    assert_no_error(start_err(units, LABEL), "start")
    var bootstrapped = False
    for line in units.runner.ran:
        if line == bootstrap_line():
            bootstrapped = True
    assert_true(bootstrapped)


def test_a_running_service_is_left_alone_though_the_gate_file_is_absent() raises:
    var gate = gate_in("launchd-gate-running")
    var units = tool(Script().prints([print_with("running", "")])).with_gate(gate^)
    assert_no_error(start_err(units, LABEL), "start")
    assert_calls(units.runner.ran, [print_line(LABEL)])


def test_gate_reports_the_file_that_was_given_and_none_by_default() raises:
    assert_false(Bool(tool(Script()).gate()))
    var units = tool(Script()).with_gate("/etc/js-agent/flags")
    assert_true(Bool(units.gate()))
    assert_equal(units.gate().value(), "/etc/js-agent/flags")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
