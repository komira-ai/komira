# =============================================================================
# tests/test_launch_units_start.mojo -- a start that launchd refuses: `start`
# chose `bootstrap` or `kickstart` from a `print`, the command failed, and the
# start reads the service again to see what launchd holds now. Each test runs
# one start over the scripted `launchctl` and names every command line it
# ran.
# =============================================================================

from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from runtime_paths import test_tmpdir

from hostkeeper_hook.launch_units import LAUNCHCTL, LaunchUnits
from hostkeeper_hook.ports import Clock, PortError, PortErrorKind, UnitState
from hostkeeper_hook.runner import CommandRunner, RunFailed, Streams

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


def gate_in(name: String) raises -> String:
    var dir = test_tmpdir() + "/" + name
    makedirs(dir, exist_ok=True)
    return dir + "/flags"


def test_a_bootstrap_refused_for_a_label_launchd_runs_is_a_start() raises:
    for state in [String("running"), String("spawning"), String("xpcproxy")]:
        var units = tool(
            Script()
            .print_answers([bad(GONE), good(print_with(state, ""))])
            .on(bootstrap_line(), [bad(HELD)])
        )
        assert_no_error(start_err(units, LABEL), state)
        assert_calls(
            units.runner.ran,
            [print_line(LABEL), bootstrap_line(), print_line(LABEL)],
        )


def test_a_bootstrap_refused_for_a_label_launchd_holds_idle_kicks_it() raises:
    var units = tool(
        Script()
        .print_answers(
            [
                bad(GONE),
                good(print_with("not running", "\truns = 3\n")),
                good(print_with("not running", "\truns = 3\n")),
                good(print_with("running", "\truns = 4\n")),
            ]
        )
        .on(bootstrap_line(), [bad(HELD)])
    ).with_stop_runner(Script().ok(kick_line()))
    assert_no_error(start_err(units, LABEL), "start")
    # One read still showed the service idle with the kick's `runs`, so the
    # wait paused once.
    assert_equal(len(units.clock.spans), 1)
    assert_calls(
        units.runner.ran,
        [
            print_line(LABEL),
            bootstrap_line(),
            print_line(LABEL),
            print_line(LABEL),
            print_line(LABEL),
        ],
    )
    assert_calls(units.stopper.value().ran, [kick_line()])


def test_the_kick_after_a_refused_bootstrap_waits_for_the_gate_file() raises:
    var gate = gate_in("launchd-refused-gate")
    var units = tool(
        Script()
        .print_answers([bad(GONE), good(print_with("not running", ""))])
        .on(bootstrap_line(), [bad(HELD)])
    ).with_gate(gate.copy())
    assert_command(
        start_err(units, LABEL),
        "not kickstarting js-agent: "
        + gate
        + " is absent, KeepAlive holds the agent back until it exists, and"
        " kickstart would run it without",
        "start",
    )
    assert_calls(
        units.runner.ran, [print_line(LABEL), bootstrap_line(), print_line(LABEL)]
    )


def test_a_kickstart_refused_for_a_label_that_left_the_domain_bootstraps_it() raises:
    var units = tool(
        Script()
        .print_answers(
            [
                good(print_with("not running", "\truns = 1\n")),
                bad(GONE),
                good(print_with("running", "\truns = 1\n")),
            ]
        )
        .on(kick_line(), [bad(GONE)])
        .ok(bootstrap_line())
    )
    assert_no_error(start_err(units, LABEL), "start")
    assert_calls(
        units.runner.ran,
        [
            print_line(LABEL),
            kick_line(),
            print_line(LABEL),
            bootstrap_line(),
            print_line(LABEL),
        ],
    )


def test_when_the_second_command_fails_too_its_error_is_the_starts() raises:
    var units = tool(
        Script()
        .print_answers([good(print_with("not running", "")), bad(GONE)])
        .on(kick_line(), [bad(GONE)])
        .on(bootstrap_line(), [bad(HELD)])
    )
    assert_command(start_err(units, LABEL), HELD, "start")
    assert_calls(
        units.runner.ran,
        [print_line(LABEL), kick_line(), print_line(LABEL), bootstrap_line()],
    )


def test_a_kickstart_that_fails_but_leaves_the_service_running_is_a_start() raises:
    var units = tool(
        Script()
        .print_answers(
            [good(print_with("not running", "")), good(print_with("running", ""))]
        )
        .on(kick_line(), [bad(HELD)])
    )
    assert_no_error(start_err(units, LABEL), "start")
    assert_calls(
        units.runner.ran, [print_line(LABEL), kick_line(), print_line(LABEL)]
    )


def test_a_refusal_followed_by_a_print_that_cannot_be_read_is_the_starts_error() raises:
    var afters = List[Answer]()
    afters.append(bad("/bin/launchctl: exit status: 1"))
    afters.append(good("system/x = {\n}\n"))
    for after in afters:
        var units = tool(
            Script()
            .print_answers([bad(GONE), after.copy()])
            .on(bootstrap_line(), [bad(HELD)])
        )
        assert_command(start_err(units, LABEL), HELD, after.text)
        assert_calls(
            units.runner.ran,
            [print_line(LABEL), bootstrap_line(), print_line(LABEL)],
        )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
