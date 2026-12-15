# =============================================================================
# hostkeeper_hook tests: check 9 of the conformance harness, `drain` and
# `resume`.
# =============================================================================
#
# Ported from `tests/drain_resume.rs` of the Rust crate `hostkeeper-hook`
# (each test names its Rust test): the example hook, which drains and resumes
# as the contract says, passes; copies of it with one flaw each are refused by
# name; the params file of `drain` and `resume` has the service, the run and,
# where it is tested, a deadline already passed. The deadline is a time the
# harness writes into the params file; nothing here waits for a time.
#
# Left out: Rust's `a_drain_with_no_deadline_returns_once_its_work_has_ended`,
# which starts the example as a second process, reads its standard error until
# it says it is waiting, ends the work and waits for it to exit. The in-process
# example cannot wait for work to end: it stops with an error that says so
# (`a_drain_with_no_deadline_and_work_left_says_it_cannot_wait_in_process`
# holds that).
# =============================================================================

from runtime_paths import test_tmpdir
from std.os import makedirs
from std.os.path import exists
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from hostkeeper_hook.conformance import (
    Conformance,
    FakeService,
    Fault,
    HookCommand,
    Sandbox,
    Scenarios,
    StepRun,
    Summary,
    Violation,
    ViolationKind,
    check,
)
from hostkeeper_hook.conformance._example import (
    _LEASE,
    _ExampleFake,
    _ExampleRunner,
    _example,
    _example_main,
    _example_with,
)
from hostkeeper_hook.line import StepReport
from hostkeeper_hook.outcome import Outcome
from hostkeeper_hook.params import Params, RUN_ID_KEY, SERVICE_KEY, Scalar
from hostkeeper_hook.step import Step

comptime _Harness = Conformance[_ExampleFake, _ExampleRunner]


# --- helpers -----------------------------------------------------------------


struct _IdleFake(FakeService, Movable):
    """The example fake, but with no work to put in flight: it answers the
    default of `start_work`, `False`."""

    var inner: _ExampleFake

    def __init__(out self):
        self.inner = _ExampleFake()

    def init(mut self, sandbox: Sandbox) raises:
        self.inner.init(sandbox)

    def env(self, sandbox: Sandbox) -> List[String]:
        return self.inner.env(sandbox)

    def params(self) -> Params:
        return self.inner.params()

    def inject(
        mut self, sandbox: Sandbox, step: Step, fault: Fault
    ) raises -> Bool:
        return self.inner.inject(sandbox, step, fault)

    def residue(self, sandbox: Sandbox) raises -> List[String]:
        return self.inner.residue(sandbox)

    def start_work(mut self, sandbox: Sandbox) raises -> Bool:
        return False


def _scratch(name: String) raises -> String:
    var path = test_tmpdir() + "/" + name
    makedirs(path, exist_ok=True)
    return path^


def _joined(items: List[String]) -> String:
    var out = String()
    for i in range(len(items)):
        if i > 0:
            out += "|"
        out += items[i]
    return out^


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _line_of(text: String, key: String) -> Optional[String]:
    """The value of `"key" = value` (or `key = value`) in a params file's
    text, as written."""
    var quoted = '"' + key + '" = '
    var bare = key + " = "
    for raw in text.splitlines():
        var line = String(raw)
        if line.startswith(quoted):
            return Optional[String](String(line[byte = quoted.byte_length() :]))
        if line.startswith(bare):
            return Optional[String](String(line[byte = bare.byte_length() :]))
    return None


def _text(value: Optional[String]) -> String:
    if value:
        return value.value()
    return "<absent>"


def _harness(name: String, var hook: HookCommand) raises -> _Harness:
    var base = _scratch(name)
    return _Harness(hook^, _ExampleFake(), _ExampleRunner(), base)


def _refused(name: String, defect: String) raises -> Violation:
    """The violation of check 9 alone on the example hook with one defect,
    which the harness must refuse."""
    var harness = _harness(name, _example_with(defect))
    try:
        _ = harness.drain_resume()
    except e:
        return e.copy()
    raise Error(defect + " passed")


def _is_with(v: Violation, kind: ViolationKind, step: Step, changes: String) raises:
    assert_equal(v.kind, kind)
    assert_equal(v.step, step)
    assert_equal(_joined(v.changes), changes)


# --- a hook that drains and resumes passes -------------------------------------


# Rust `a_hook_that_drains_and_resumes_passes_every_check`: every check passes
# with check 9 asked for, and the summary lists the update's 16 scenarios and
# the two of check 9, with nothing skipped.
def test_a_hook_that_drains_and_resumes_passes_every_check() raises:
    var names: List[String] = ["drain-pass-convention", "drain-pass-no-hook-args"]
    for i in range(len(names)):
        var hook = _example(["update-hook"])
        if i == 1:
            hook = _example([])
        var harness = _harness(names[i], hook^).with_drain()
        var summary: Summary
        try:
            summary = harness.check_all()
        except e:
            raise Error(names[i] + ": " + String(e))
        assert_equal(len(summary.scenarios), 18)
        assert_equal(summary.scenarios[16], "drain,resume")
        assert_equal(summary.scenarios[17], "drain=deadline")
        assert_equal(len(summary.skipped), 0)


# Rust `without_with_drain_the_harness_runs_neither_step`: check 9 does not run
# for a hook that did not ask for it, so a hook whose `resume` would be refused
# passes the other checks.
def test_without_with_drain_the_harness_runs_neither_step() raises:
    var base = _scratch("drain-not-asked")
    var summary: Summary
    try:
        summary = check(
            _example_with("resume-without-drain-writes"),
            _ExampleFake(),
            _ExampleRunner(),
            base,
        )
    except e:
        raise Error("the update's checks pass: " + String(e))
    assert_equal(len(summary.scenarios), 16)
    for i in range(len(summary.scenarios)):
        assert_false(summary.scenarios[i].startswith("drain"))
    assert_false(exists(base + "/run-1/control/drain.toml"))


# Rust `a_fake_with_no_work_skips_the_deadline_and_says_so`: a fake that cannot
# put work in flight is not judged on the deadline anyway, and the scenario is
# not dropped without a word: it is skipped and said to be, and the rest of
# check 9 still runs.
def test_a_fake_with_no_work_skips_the_deadline_and_says_so() raises:
    var base = _scratch("drain-idle-fake")
    var harness = Conformance[_IdleFake, _ExampleRunner](
        _example(["update-hook"]), _IdleFake(), _ExampleRunner(), base
    )
    var runs: Scenarios
    try:
        runs = harness.drain_resume()
    except e:
        raise Error(String(e))
    assert_equal(_joined(runs.ran), "drain,resume")
    assert_equal(_joined(runs.skipped), "drain=deadline")


# Rust `drain_and_resume_get_the_service_the_run_and_a_passed_deadline`: they
# get a file of their own with the fake's table, the service and the run, and
# the deadline (one second after the epoch, long passed) only where it is
# tested.
def test_drain_and_resume_get_the_service_the_run_and_a_passed_deadline() raises:
    var base = _scratch("drain-params")
    var harness = _harness("drain-params", _example(["update-hook"]))
    try:
        _ = harness.drain_resume()
    except e:
        raise Error(String(e))
    # Four sandboxes: resume alone, drain then resume with no deadline and with
    # a passed one, and the passed deadline with work in flight.
    var deadlines: List[String] = ["<absent>", "<absent>", "1", "1"]
    for i in range(4):
        var text = _read(base + "/run-" + String(i + 1) + "/control/drain.toml")
        assert_equal(_text(_line_of(text, "updater.service")), '"conformance"')
        assert_equal(_text(_line_of(text, "updater.run_id")), '"conformance-run"')
        assert_equal(
            _text(_line_of(text, "updater.drain_deadline_unix")), deadlines[i]
        )
        assert_equal(_text(_line_of(text, "promotion_bound_secs")), "900")
        # A drain stages nothing.
        assert_equal(_text(_line_of(text, "updater.staged_release")), "<absent>")
    # The deadline run kept its work, and the service is back in service.
    var world = base + "/run-4/world"
    assert_equal(_read(world + "/work/" + String(_LEASE)), "job 1")
    assert_false(exists(world + "/drained"))


# --- each flaw is refused by name ----------------------------------------------


# Rust `a_drain_that_is_not_idempotent_is_refused`: a `drain` that writes again
# when run a second time.
def test_a_drain_that_is_not_idempotent_is_refused() raises:
    var v = _refused("drain-bad-idempotent", "drain-not-idempotent")
    _is_with(v, ViolationKind.NOT_IDEMPOTENT, Step.DRAIN, "changed drain-log")


# Rust `a_resume_that_is_not_idempotent_is_refused`: a `resume` that writes
# again when run a second time.
def test_a_resume_that_is_not_idempotent_is_refused() raises:
    var v = _refused("resume-bad-idempotent", "resume-not-idempotent")
    _is_with(v, ViolationKind.NOT_IDEMPOTENT, Step.RESUME, "changed resume-log")


# Rust `a_drain_that_exits_0_past_its_deadline_is_refused`: a `drain` that
# exits 0 with work in flight after its deadline: the updater would update a
# host still doing work.
def test_a_drain_that_exits_0_past_its_deadline_is_refused() raises:
    var v = _refused("drain-bad-deadline", "drain-ignores-deadline")
    assert_equal(v.kind, ViolationKind.DRAIN_MISSED_DEADLINE)
    assert_equal(
        String(v),
        "drain exited 0 with work in flight after its deadline had passed",
    )


# Rust `a_drain_that_cuts_work_is_refused`: a `drain` that cuts work in flight
# to meet its deadline, even one that then resumes and exits 75 as it should.
def test_a_drain_that_cuts_work_is_refused() raises:
    var v = _refused("drain-bad-cuts", "drain-cuts-work")
    assert_equal(v.kind, ViolationKind.DRAIN_CUT_WORK)
    assert_equal(_joined(v.changes), "work/" + String(_LEASE))


# Rust `a_drain_deferred_by_its_deadline_must_resume`: a `drain` that defers at
# its deadline but leaves the service out of service: the host would stay
# cordoned with nothing changed.
def test_a_drain_deferred_by_its_deadline_must_resume() raises:
    var v = _refused("drain-bad-stays", "deadline-stays-drained")
    assert_equal(v.kind, ViolationKind.DEFERRED_DRAIN_NOT_RESUMED)
    assert_equal(_joined(v.changes), "added drained")


# Rust `a_drain_with_no_work_succeeds_past_its_deadline`: a `drain` that defers
# whenever its deadline has passed, even with no work left to wait for: a host
# with nothing to drain would never be updated once its deadline passed.
def test_a_drain_with_no_work_succeeds_past_its_deadline() raises:
    var v = _refused("drain-bad-idle", "deadline-defers-idle")
    assert_equal(v.kind, ViolationKind.UNEXPECTED_OUTCOME)
    assert_equal(v.step, Step.DRAIN)
    assert_equal(v.wanted, Outcome.SUCCESS)
    assert_equal(v.got, Outcome.DEFERRED)


# Rust `a_resume_without_a_drain_must_change_nothing`: a `resume` that changes a
# service it never drained: the updater runs `resume` for every service it may
# have drained.
def test_a_resume_without_a_drain_must_change_nothing() raises:
    var v = _refused("resume-bad-alone", "resume-without-drain-writes")
    assert_equal(v.kind, ViolationKind.RESUME_WITHOUT_DRAIN_CHANGED)
    assert_equal(_joined(v.changes), "added resumed")


# Rust `a_resume_that_does_not_put_the_service_back_is_refused`: a `resume`
# that succeeds but leaves the service drained.
def test_a_resume_that_does_not_put_the_service_back_is_refused() raises:
    var v = _refused("resume-bad-leaves", "resume-leaves-drained")
    assert_equal(v.kind, ViolationKind.RESUME_LEFT_DRAINED)
    assert_equal(_joined(v.changes), "added drained")


# --- the example's drain ----------------------------------------------------------


def _drain_run(
    fake: _ExampleFake, sandbox: Sandbox, table: Params
) raises -> StepRun:
    """Runs the example's `drain` in the sandbox with the params file
    `table`, as the harness would."""
    var file = sandbox.control() + "/drain.toml"
    with open(file, "w") as f:
        f.write(table.to_toml())
    var args: List[String] = ["update-hook", "drain", "--params", file]
    return _example_main(args, fake.env(sandbox), sandbox.root())


# Rust `a_drain_without_the_service_or_the_run_is_refused`: an example `drain`
# that drains without knowing the service or the run it is part of: a params
# file without them is refused with exit 1, and nothing is drained.
def test_a_drain_without_the_service_or_the_run_is_refused() raises:
    var base = _scratch("drain-no-run")
    var sandbox = Sandbox.create(base + "/run")
    var fake = _ExampleFake()
    fake.init(sandbox)
    var keys: List[String] = [String(SERVICE_KEY), String(RUN_ID_KEY)]
    for i in range(len(keys)):
        var table = fake.params()
        table.insert(keys[1 - i], Scalar.text(String("x")))
        var ran = _drain_run(fake, sandbox, table)
        assert_true(Bool(ran.code))
        assert_equal(ran.code.value(), 1)
        var report = StepReport.read(ran.stdout)
        assert_equal(
            report.detail.value(), "the params lack the service or the run"
        )
        assert_false(exists(sandbox.world() + "/drained"))


# The in-process example cannot wait for work to end: with work left and no
# deadline its `drain` stops with an error that says so (exit 1, a detail),
# after taking the service out of service as the Rust example does before it
# waits.
def test_a_drain_with_no_deadline_and_work_left_says_it_cannot_wait_in_process() raises:
    var base = _scratch("drain-cannot-wait")
    var sandbox = Sandbox.create(base + "/run")
    var fake = _ExampleFake()
    fake.init(sandbox)
    assert_true(fake.start_work(sandbox))
    var table = fake.params()
    table.insert(String(SERVICE_KEY), Scalar.text(String("example")))
    table.insert(String(RUN_ID_KEY), Scalar.text(String("run-1")))
    var ran = _drain_run(fake, sandbox, table)
    assert_equal(ran.code.value(), 1)
    var report = StepReport.read(ran.stdout)
    assert_equal(
        report.detail.value(),
        "the in-process example cannot wait for its work to end",
    )
    assert_true(exists(sandbox.world() + "/drained"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
