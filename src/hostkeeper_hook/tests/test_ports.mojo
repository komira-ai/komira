# =============================================================================
# hostkeeper_hook tests: the unit manager port, port errors, the clock and the
# gate.
# =============================================================================
#
# What these tests hold, ported from `crates/js-update-hook/tests/ports.rs`
# of komira-ai/jobscheduler (the release link's tests are in test_link.mojo):
#   * `SystemUnits` runs `systemctl` with the exact command lines of the
#     contract (the unit after `--`), reads `show`'s two properties in either
#     order and only at the start of a line (a tab is not a line break),
#     refuses a missing, empty or doubled property by name, passes a
#     failed program on as a command error and reads a failed `is-active` as
#     "not active";
#   * `UnitState` says when a unit has crashed and how it is written;
#   * `PortError` and `PortErrorKind` write their text and kind;
#   * the machine's clock tells a time and pauses, and its gate does nothing.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from hostkeeper_hook.ports import (
    SYSTEMCTL,
    NoGate,
    PortError,
    PortErrorKind,
    SystemClock,
    SystemUnits,
    UnitState,
)
from hostkeeper_hook.runner import CommandRunner, RunFailed, Streams

comptime _UNIT = "js-agent-crun.service"
comptime _SHOW = "/usr/bin/systemctl show -p ActiveState,SubState -- js-agent-crun.service"


struct FakeCommands(CommandRunner, Movable):
    """Answers by the full command line and records every line it is asked
    to run. A line with no answer fails with `<program>: not found`."""

    var lines: List[String]
    var oks: List[Bool]
    var texts: List[String]
    var ran: List[String]

    def __init__(out self):
        self.lines = List[String]()
        self.oks = List[Bool]()
        self.texts = List[String]()
        self.ran = List[String]()

    def answering(var self, line: String, ok: Bool, text: String) -> Self:
        self.lines.append(line)
        self.oks.append(ok)
        self.texts.append(text)
        return self^

    def run(mut self, program: String, args: List[String]) raises RunFailed -> String:
        var line = program
        for i in range(len(args)):
            line += " " + args[i]
        self.ran.append(line)
        for i in range(len(self.lines)):
            if self.lines[i] == line:
                if self.oks[i]:
                    return self.texts[i]
                raise RunFailed(self.texts[i])
        raise RunFailed(program + ": not found")

    def run_in(
        mut self, program: String, args: List[String], env: List[String]
    ) raises RunFailed -> String:
        return self.run(program, args)

    def run_streams(
        mut self,
        program: String,
        args: List[String],
        env: List[String],
        keep: Int,
        limit_ms: Int,
    ) raises RunFailed -> Streams:
        return Streams()


def _answering(line: String, ok: Bool, text: String) -> FakeCommands:
    return FakeCommands().answering(line, ok, text)


def _state(active: String, sub: String) -> UnitState:
    return UnitState(String(active), String(sub))


def _shown(mut units: SystemUnits[FakeCommands], unit: String) raises -> UnitState:
    var state: UnitState
    try:
        state = units.show(unit)
    except e:
        raise Error("show raised: " + String(e))
    return state^


def _show_refusal(mut units: SystemUnits[FakeCommands], unit: String) -> PortError:
    """The error `show` raises; a marker error when it raises none."""
    try:
        _ = units.show(unit)
    except e:
        return PortError(e.kind, e.message)
    return PortError.io("<show did not raise>")


def _stop(mut units: SystemUnits[FakeCommands], unit: String) -> PortError:
    try:
        units.stop_no_block(unit)
    except e:
        return PortError(e.kind, e.message)
    return PortError.io("<stop did not raise>")


def _start(mut units: SystemUnits[FakeCommands], unit: String) -> PortError:
    try:
        units.start(unit)
    except e:
        return PortError(e.kind, e.message)
    return PortError.io("<start did not raise>")


def _active(mut units: SystemUnits[FakeCommands], unit: String) raises -> Bool:
    var active: Bool
    try:
        active = units.is_active(unit)
    except e:
        raise Error("is_active raised: " + String(e))
    return active


def _joined(lines: List[String]) -> String:
    var out = String()
    for i in range(len(lines)):
        out += lines[i] + "\n"
    return out^


# --- UnitState and PortError -------------------------------------------------


def test_a_unit_has_crashed_when_failed_or_waiting_to_auto_restart() raises:
    assert_true(_state("failed", "failed").crashed())
    assert_true(_state("activating", "auto-restart").crashed())
    assert_true(_state("failed", "auto-restart").crashed())
    assert_false(_state("active", "running").crashed())
    assert_false(_state("inactive", "dead").crashed())


def test_a_unit_state_writes_its_two_words_and_equals_by_both() raises:
    assert_equal(String(_state("active", "running")), "active/running")
    assert_true(_state("active", "running") == _state("active", "running"))
    assert_false(_state("active", "running") == _state("active", "dead"))
    assert_false(_state("inactive", "running") == _state("active", "running"))


def test_the_unit_manager_client_has_its_stock_absolute_path() raises:
    assert_equal(String(SYSTEMCTL), "/usr/bin/systemctl")


def test_a_port_error_writes_its_text_alone_and_keeps_its_kind() raises:
    var io = PortError.io("no way in")
    assert_true(io.kind == PortErrorKind.IO)
    assert_equal(String(io), "no way in")
    var command = PortError.command("c")
    assert_true(command.kind == PortErrorKind.COMMAND)
    assert_equal(String(command), "c")
    var parse = PortError.parse("p")
    assert_true(parse.kind == PortErrorKind.PARSE)
    assert_equal(String(parse), "p")


def test_port_errors_are_equal_by_kind_and_text() raises:
    assert_true(PortError.io("x") == PortError.io("x"))
    assert_false(PortError.io("x") == PortError.io("y"))
    assert_false(PortError.io("x") == PortError.command("x"))
    assert_false(PortError.parse("x") == PortError.command("x"))


def test_each_port_error_kind_writes_its_word() raises:
    assert_equal(String(PortErrorKind.COMMAND), "command")
    assert_equal(String(PortErrorKind.IO), "io")
    assert_equal(String(PortErrorKind.PARSE), "parse")
    assert_true(PortErrorKind.IO == PortErrorKind.IO)
    assert_false(PortErrorKind.IO == PortErrorKind.PARSE)


# --- SystemUnits -------------------------------------------------------------


def test_show_asks_for_the_two_properties_and_reads_them_in_either_order() raises:
    var texts = List[String]()
    texts.append("ActiveState=deactivating\nSubState=stop-sigterm\n")
    texts.append("SubState=stop-sigterm\nActiveState=deactivating\n")
    for i in range(len(texts)):
        var units = SystemUnits(_answering(_SHOW, True, texts[i]))
        var got = _shown(units, _UNIT)
        assert_true(got == _state("deactivating", "stop-sigterm"))
        assert_equal(_joined(units.runner.ran), _SHOW + "\n")


def test_show_ignores_other_lines_and_names_that_only_start_alike() raises:
    var text = "Id=x.service\nActiveStateChange=7\nActiveState=active\nSubStateX\nSubState=running\n"
    var units = SystemUnits(_answering(_SHOW, True, text))
    assert_true(_shown(units, _UNIT) == _state("active", "running"))


def test_show_reads_a_property_only_at_the_start_of_a_line() raises:
    # A tab is part of the line it is in: the value keeps it, and a key that
    # follows a tab is not at the start of a line.
    var tabbed = SystemUnits(_answering(_SHOW, True, "ActiveState=active\tSubState=running\n"))
    assert_true(_show_refusal(tabbed, _UNIT) == PortError.parse("systemctl show printed no SubState"))
    var kept = SystemUnits(_answering(_SHOW, True, "ActiveState=active\tx\nSubState=running\n"))
    assert_true(_shown(kept, _UNIT) == _state("active\tx", "running"))
    # A line feed ends a line, with or without a carriage return before it,
    # and the last line needs neither.
    var crlf = SystemUnits(_answering(_SHOW, True, "ActiveState=active\r\nSubState=running"))
    assert_true(_shown(crlf, _UNIT) == _state("active", "running"))


def test_show_names_what_is_missing() raises:
    var texts = List[String]()
    var names = List[String]()
    texts.append("ActiveState=active\n")
    names.append("SubState")
    texts.append("SubState=dead\n")
    names.append("ActiveState")
    texts.append("")
    names.append("ActiveState")
    for i in range(len(texts)):
        var units = SystemUnits(_answering(_SHOW, True, texts[i]))
        var why = _show_refusal(units, _UNIT)
        assert_true(why == PortError.parse("systemctl show printed no " + names[i]))


def test_show_passes_a_failed_program_on_as_a_command_error() raises:
    var units = SystemUnits(_answering(_SHOW, False, "systemctl: exit 1"))
    var why = _show_refusal(units, _UNIT)
    assert_true(why == PortError.command("systemctl: exit 1"))


def test_show_refuses_an_empty_value_and_a_property_printed_twice() raises:
    var texts = List[String]()
    var whys = List[String]()
    texts.append("ActiveState=\nSubState=dead\n")
    whys.append("systemctl show printed an empty ActiveState")
    texts.append("ActiveState=active\nSubState=\n")
    whys.append("systemctl show printed an empty SubState")
    texts.append("ActiveState=active\nSubState=running\nSubState=dead\n")
    whys.append("systemctl show printed SubState twice")
    texts.append("ActiveState=active\nActiveState=\nSubState=dead\n")
    whys.append("systemctl show printed ActiveState twice")
    for i in range(len(texts)):
        var units = SystemUnits(_answering(_SHOW, True, texts[i]))
        assert_true(_show_refusal(units, _UNIT) == PortError.parse(whys[i]))


def test_stop_is_asked_without_waiting_and_start_by_name() raises:
    var stop = "/usr/bin/systemctl stop --no-block -- " + _UNIT
    var start = "/usr/bin/systemctl start -- " + _UNIT
    var units = SystemUnits(FakeCommands().answering(stop, True, "").answering(start, True, ""))
    try:
        units.stop_no_block(_UNIT)
        units.start(_UNIT)
    except e:
        raise Error("raised: " + String(e))
    assert_equal(_joined(units.runner.ran), stop + "\n" + start + "\n")


def test_a_failed_stop_or_start_is_a_command_error_with_the_runners_text() raises:
    var units = SystemUnits(FakeCommands())
    var want = PortError.command("/usr/bin/systemctl: not found")
    assert_true(_stop(units, _UNIT) == want)
    assert_true(_start(units, _UNIT) == want)


def test_is_active_is_true_only_for_active_and_a_failure_reads_as_not_active() raises:
    var line = "/usr/bin/systemctl is-active -- " + _UNIT
    var oks = List[Bool]()
    var texts = List[String]()
    var wants = List[Bool]()
    oks.append(True)
    texts.append("active\n")
    wants.append(True)
    oks.append(True)
    texts.append("activating\n")
    wants.append(False)
    oks.append(False)
    texts.append("systemctl: exit 3")
    wants.append(False)
    for i in range(len(oks)):
        var units = SystemUnits(_answering(line, oks[i], texts[i]))
        assert_equal(_active(units, _UNIT), wants[i])
        assert_equal(_joined(units.runner.ran), line + "\n")


def test_a_unit_named_like_an_option_is_passed_after_the_end_of_options() raises:
    var units = SystemUnits(FakeCommands())
    _ = _show_refusal(units, "-x")
    _ = _stop(units, "-x")
    _ = _start(units, "-x")
    _ = _active(units, "-x")
    assert_equal(
        _joined(units.runner.ran),
        "/usr/bin/systemctl show -p ActiveState,SubState -- -x\n"
        + "/usr/bin/systemctl stop --no-block -- -x\n"
        + "/usr/bin/systemctl start -- -x\n"
        + "/usr/bin/systemctl is-active -- -x\n",
    )


def test_the_fake_runner_answers_run_in_and_run_streams_like_the_runner_it_stands_for() raises:
    var runner = _answering("p a", True, "out")
    var got = String()
    var streams: Streams
    try:
        got = runner.run_in("p", ["a"], ["K=V"])
        streams = runner.run_streams("p", ["a"], ["K=V"], 10, 1000)
    except e:
        raise Error(String(e))
    assert_equal(got, "out")
    assert_false(streams.dropped)


# --- the clock and the gate --------------------------------------------------


def test_the_machine_clock_tells_a_time_after_the_year_2001_and_pausing_returns() raises:
    var clock = SystemClock()
    assert_true(clock.now_ms() > UInt64(1000000000000))
    clock.pause_ms(1)
    clock.pause_ms(0)


def test_the_machine_gate_does_nothing() raises:
    var gate = NoGate()
    gate.point()
    gate.point()


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
