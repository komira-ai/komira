# =============================================================================
# hostkeeper_hook tests: the conformance harness against the example hook.
# =============================================================================
#
# What these tests hold, ported from `tests/conformance.rs` of the Rust crate
# `hostkeeper-hook` (each test names its Rust test): the harness passes a hook
# that keeps the contract, writes one params file per sandbox, skips and says
# so for a fault the fake cannot make, answers a hook it cannot start with an
# I/O violation, drives the updater's next-step table through success and
# through a failure, a deferral and a halt (the sequences), and every
# violation writes a text. The hooks with one flaw each are in
# test_conformance_refused.mojo, the drain checks in
# test_conformance_drain.mojo, the allowances in test_conformance_allow.mojo
# and the kill points and sandboxes in test_conformance_gate.mojo.
#
# The example hook runs in this process (`_ExampleRunner`): the tests spawn
# nothing. Every test works in a folder of its own under the run's scratch
# directory.
# =============================================================================

from runtime_paths import test_tmpdir
from std.os import makedirs
from std.os.path import exists
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from hostkeeper_hook.conformance import (
    Conformance,
    Fault,
    HookCommand,
    Injection,
    Sandbox,
    Summary,
    Trace,
    Violation,
    ViolationKind,
    check,
    snapshot,
)
from hostkeeper_hook.conformance._example import (
    _ExampleFake,
    _ExampleRunner,
    _example,
    _example_with,
)
from hostkeeper_hook.conformance.support import _one, _two
from hostkeeper_hook.line import LineError
from hostkeeper_hook.next import Phase, Verdict
from hostkeeper_hook.outcome import Outcome
from hostkeeper_hook.report import Class
from hostkeeper_hook.step import Step


# --- helpers -----------------------------------------------------------------

comptime _Harness = Conformance[_ExampleFake, _ExampleRunner]


def _scratch(name: String) raises -> String:
    """A new folder of the test's own under the run's scratch directory."""
    var path = test_tmpdir() + "/" + name
    makedirs(path, exist_ok=True)
    return path^


def _convention() -> HookCommand:
    return _example(["update-hook"])


def _irreversible() -> HookCommand:
    return _example(["update-hook", "--irreversible-cutover"])


def _joined(items: List[String]) -> String:
    var out = String()
    for i in range(len(items)):
        if i > 0:
            out += "|"
        out += items[i]
    return out^


def _has(items: List[String], text: String) -> Bool:
    for i in range(len(items)):
        if items[i] == text:
            return True
    return False


def _passes(name: String, var hook: HookCommand) raises -> Summary:
    """Every check on the example hook, which must pass."""
    var base = _scratch(name)
    try:
        return check(hook^, _ExampleFake(), _ExampleRunner(), base)
    except e:
        raise Error(name + ": " + String(e))


def _harness(name: String, var hook: HookCommand) raises -> _Harness:
    var base = _scratch(name)
    return _Harness(hook^, _ExampleFake(), _ExampleRunner(), base)


def _trace_of(
    name: String, var hook: HookCommand, faults: List[Injection]
) raises -> Trace:
    """The steps the updater ran for the faults, on a hook that keeps the
    contract and a fake that makes every fault."""
    var harness = _harness(name, hook^)
    var trace: Optional[Trace]
    try:
        trace = harness.scenario(faults)
    except e:
        raise Error("the example hook keeps the contract: " + String(e))
    if not trace:
        raise Error("the example fake makes every fault")
    return trace.value().copy()


def _steps_text(trace: Trace) -> String:
    """`prepare:success,cutover:failure,...`"""
    var out = String()
    for i in range(len(trace.steps)):
        if i > 0:
            out += ","
        out += String(trace.steps[i]) + ":" + String(trace.outcomes[i])
    return out^


def _count(trace: Trace, step: Step) -> Int:
    var n = 0
    for i in range(len(trace.steps)):
        if trace.steps[i] == step:
            n += 1
    return n


def _last(trace: Trace) -> String:
    var at = len(trace.steps) - 1
    return String(trace.steps[at]) + ":" + String(trace.outcomes[at])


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


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _text(value: Optional[String]) -> String:
    if value:
        return value.value()
    return "<absent>"


# --- a correct hook passes ---------------------------------------------------


# Rust `a_hook_that_keeps_the_contract_passes_every_check`: the example, run
# both with the conventional `hook_args` and with none (the step first), and
# with its commit at `cutover`, passes every check.
def test_a_hook_that_keeps_the_contract_passes_every_check() raises:
    var hooks = List[HookCommand]()
    hooks.append(_convention())
    hooks.append(_example([]))
    hooks.append(_irreversible())
    var names: List[String] = [
        "pass-convention",
        "pass-no-hook-args",
        "pass-irreversible",
    ]
    for i in range(len(hooks)):
        var summary = _passes(names[i], hooks[i].copy())
        assert_true(summary.kill_points > 0)
        assert_equal(len(summary.scenarios), 16)
        assert_equal(len(summary.skipped), 0)
        assert_true(_has(summary.scenarios, "none"))
        assert_true(_has(summary.scenarios, "cutover=Fail,rollback=Fail"))


# Rust `every_step_gets_the_same_params_and_prepare_gets_the_staged_release`:
# the updater writes one file per update and every step reads the same values;
# the example refuses any step whose params lack them or whose prepare
# argument differs, so the checks pass only if the harness gave every step the
# same file.
def test_every_step_gets_the_same_params_and_prepare_gets_the_staged_release() raises:
    var base = _scratch("same-params")
    _ = _passes("same-params", _convention())
    var text = _read(base + "/run-1/control/params.toml")
    assert_equal(
        _text(_line_of(text, "updater.staged_release")),
        '"' + base + '/run-1/artifact"',
    )
    assert_equal(_text(_line_of(text, "updater.target_version")), '"2.0.0"')
    # The artifact's identity, on every step: one file, so the same value
    # everywhere.
    var digest = _text(_line_of(text, "updater.artifact_digest"))
    assert_true(digest.startswith('"sha256:'))
    assert_equal(digest.byte_length(), 73)
    assert_equal(_text(_line_of(text, "updater.previous_version")), '"1.0.0"')
    assert_equal(
        _text(_line_of(text, "updater.previous_release")),
        '"' + base + '/run-1/previous"',
    )
    assert_equal(_text(_line_of(text, "updater.promotion_ceiling_secs")), "3600")
    assert_equal(_text(_line_of(text, "promotion_bound_secs")), "900")
    # Written once: every sandbox's file has the same keys.
    var other = _read(base + "/run-2/control/params.toml")
    assert_equal(
        _text(_line_of(other, "updater.target_version")),
        _text(_line_of(text, "updater.target_version")),
    )


# Rust `a_fault_the_fake_cannot_make_is_skipped_and_reported`: a scenario the
# fake cannot make is not run anyway, nor hidden: it is skipped and said to be.
def test_a_fault_the_fake_cannot_make_is_skipped_and_reported() raises:
    var base = _scratch("skip-halt")
    var summary: Summary
    try:
        summary = check(
            _convention(), _ExampleFake().without_halt(), _ExampleRunner(), base
        )
    except e:
        raise Error(String(e))
    assert_equal(len(summary.scenarios), 12)
    assert_equal(
        _joined(summary.skipped),
        "prepare=Halt|cutover=Halt|verify=Halt|cleanup=Halt",
    )


# Rust `a_hook_that_cannot_be_started_is_an_error`: a hook that is not there is
# an error, not a pass.
def test_a_hook_that_cannot_be_started_is_an_error() raises:
    var base = _scratch("no-such-hook")
    var hook = HookCommand(base + "/absent")
    var found: Optional[Violation] = None
    try:
        _ = check(hook^, _ExampleFake(), _ExampleRunner(), base)
    except e:
        found = Optional[Violation](e.copy())
    assert_true(Bool(found))
    assert_equal(found.value().kind, ViolationKind.IO)


# --- the full next-step sequences ---------------------------------------------


# Rust `the_success_sequence_runs_prepare_cutover_verify_cleanup`: the harness
# drives the updater's table right and the example ends as injected: success
# runs the four steps and reports Succeeded.
def test_the_success_sequence_runs_prepare_cutover_verify_cleanup() raises:
    var trace = _trace_of("seq-success", _convention(), List[Injection]())
    assert_equal(
        _steps_text(trace),
        "prepare:success,cutover:success,verify:success,cleanup:success",
    )
    assert_equal(trace.verdict, Verdict.succeeded(False))


# Rust `a_failure_of_cutover_rolls_back_before_or_after_the_commit`: a failure
# before the commit rolls back and reports Failed(before_commit); the same
# failure of a hook whose cutover is the commit is after_commit.
def test_a_failure_of_cutover_rolls_back_before_or_after_the_commit() raises:
    var faults = _one(Step.CUTOVER, Fault.FAIL)
    var trace = _trace_of("seq-cutover-fail", _convention(), faults)
    assert_equal(
        _steps_text(trace),
        "prepare:success,cutover:failure,rollback:success",
    )
    assert_equal(
        trace.verdict, Verdict.failed(Phase.BEFORE_COMMIT, Class.RELEASE)
    )

    var after = _trace_of("seq-cutover-fail-irr", _irreversible(), faults)
    assert_equal(
        after.verdict, Verdict.failed(Phase.AFTER_COMMIT, Class.RELEASE)
    )


# Rust `a_failed_verify_rolls_back_and_cleanup_never_runs`: a failed verify
# rolls back at the gate when nothing irreversible happened, and after the
# commit when cutover was the commit; it is never followed by cleanup.
def test_a_failed_verify_rolls_back_and_cleanup_never_runs() raises:
    var faults = _one(Step.VERIFY, Fault.FAIL)
    var trace = _trace_of("seq-verify-fail", _convention(), faults)
    assert_equal(_last(trace), "rollback:success")
    assert_equal(_count(trace, Step.CLEANUP), 0)
    assert_equal(
        trace.verdict, Verdict.failed(Phase.GATE_RELEASE, Class.RELEASE)
    )

    var after = _trace_of("seq-verify-fail-irr", _irreversible(), faults)
    assert_equal(
        after.verdict, Verdict.failed(Phase.AFTER_COMMIT, Class.RELEASE)
    )


# Rust `a_failed_cleanup_is_retried_forward_and_never_rolled_back`: a failed
# cleanup is run again forward, never rolled back, and ends as
# Failed(after_commit).
def test_a_failed_cleanup_is_retried_forward_and_never_rolled_back() raises:
    var trace = _trace_of(
        "seq-cleanup-fail", _convention(), _one(Step.CLEANUP, Fault.FAIL)
    )
    assert_equal(
        _steps_text(trace),
        "prepare:success,cutover:success,verify:success,"
        "cleanup:failure,cleanup:failure,cleanup:failure",
    )
    assert_equal(
        trace.verdict, Verdict.failed(Phase.AFTER_COMMIT, Class.RELEASE)
    )


# Rust
# `a_deferral_leaves_the_world_and_a_deferred_verify_is_retried_until_the_deadline`:
# a deferral rolls back and reports Deferred with the hook's backoff, leaving
# the world as it was; a deferred verify is run again until its deadline, then
# rolled back.
def test_a_deferral_leaves_the_world_and_a_deferred_verify_is_retried_until_the_deadline() raises:
    var trace = _trace_of(
        "seq-prepare-defer", _convention(), _one(Step.PREPARE, Fault.DEFER)
    )
    assert_equal(_steps_text(trace), "prepare:deferred,rollback:success")
    assert_equal(trace.verdict, Verdict.deferred(UInt64(30)))

    var verify = _trace_of(
        "seq-verify-defer", _convention(), _one(Step.VERIFY, Fault.DEFER)
    )
    assert_equal(_count(verify, Step.VERIFY), 3)
    assert_equal(_last(verify), "rollback:success")
    assert_equal(
        verify.verdict, Verdict.failed(Phase.GATE_RELEASE, Class.RELEASE)
    )


# Rust `a_halt_runs_nothing_further`: a halt stops at once: no rollback, no
# later step.
def test_a_halt_runs_nothing_further() raises:
    var steps: List[Step] = [Step.PREPARE, Step.CUTOVER, Step.VERIFY, Step.CLEANUP]
    for i in range(len(steps)):
        var trace = _trace_of(
            "seq-halt-" + String(steps[i]),
            _convention(),
            _one(steps[i], Fault.HALT),
        )
        assert_equal(len(trace.steps), i + 1)
        assert_equal(_last(trace), String(steps[i]) + ":halt")
        assert_equal(trace.verdict, Verdict.halt())


# Rust `a_failing_rollback_halts_before_the_commit_and_fails_after_it`: a
# rollback that fails before the commit is a halt; after the commit, a
# rollback that says it could not give it back is Failed(after_commit); a
# deferred rollback is run again within its bound, then treated as a failure.
def test_a_failing_rollback_halts_before_the_commit_and_fails_after_it() raises:
    var faults = _two(Step.CUTOVER, Fault.FAIL, Step.ROLLBACK, Fault.FAIL)
    var trace = _trace_of("seq-rollback-fail", _convention(), faults)
    assert_equal(_last(trace), "rollback:failure")
    assert_equal(trace.verdict, Verdict.halt())

    var after = _trace_of("seq-rollback-fail-irr", _irreversible(), faults)
    assert_equal(
        after.verdict, Verdict.failed(Phase.AFTER_COMMIT, Class.RELEASE)
    )

    var deferred = _trace_of(
        "seq-rollback-defer",
        _convention(),
        _two(Step.CUTOVER, Fault.FAIL, Step.ROLLBACK, Fault.DEFER),
    )
    assert_equal(_count(deferred, Step.ROLLBACK), 3)
    assert_equal(deferred.verdict, Verdict.halt())


# --- the harness's own pieces --------------------------------------------------


# Rust `the_harness_runs_an_update_and_a_first_install`: an update has the
# previous release (a real directory in the sandbox) and version, a first
# install neither: the harness writes both previous-release keys or neither.
def test_the_harness_runs_an_update_and_a_first_install() raises:
    var base = _scratch("modes-update")
    var harness = _harness("modes-update", _convention())
    try:
        harness.idempotence()
    except e:
        raise Error(String(e))
    var text = _read(base + "/run-1/control/params.toml")
    assert_equal(
        _text(_line_of(text, "updater.previous_release")),
        '"' + base + '/run-1/previous"',
    )
    assert_true(exists(base + "/run-1/previous"))
    assert_equal(_text(_line_of(text, "updater.previous_version")), '"1.0.0"')

    var first_base = _scratch("modes-first")
    var first = _harness("modes-first", _convention()).with_first_install()
    try:
        first.idempotence()
    except e:
        raise Error(String(e))
    var first_text = _read(first_base + "/run-1/control/params.toml")
    assert_false(Bool(_line_of(first_text, "updater.previous_release")))
    assert_false(Bool(_line_of(first_text, "updater.previous_version")))


# Rust `hook_args_default_to_the_convention`: `update-hook` before the step,
# replaceable.
def test_hook_args_default_to_the_convention() raises:
    var hook = HookCommand("/x/hook")
    assert_equal(hook.executable, "/x/hook")
    assert_equal(_joined(hook.hook_args), "update-hook")
    var replaced = hook^.with_hook_args(List[String]())
    assert_equal(len(replaced.hook_args), 0)


# Rust `the_example_world_starts_at_v1`: a sandbox whose world is the one the
# fake set up.
def test_the_example_world_starts_at_v1() raises:
    var base = _scratch("world-start")
    var sandbox = Sandbox.create(base + "/run")
    var fake = _ExampleFake()
    fake.init(sandbox)
    var world = snapshot(sandbox.world())
    assert_true(world.contains("current"))
    assert_equal(String(world.get("current").value()), "Link(v1)")


# Rust `every_violation_says_what_it_found`: a violation that prints nothing
# useful is no violation. Every kind writes a non-empty text.
def test_every_violation_says_what_it_found() raises:
    var step = Step.VERIFY
    var changes: List[String] = ["c"]
    var kinds = List[Violation]()
    kinds.append(Violation.io_error("x"))
    kinds.append(Violation.died_by_signal(step))
    kinds.append(Violation.unknown_exit(step, 2, "s"))
    kinds.append(Violation.line(step, LineError.missing(), "s"))
    kinds.append(Violation.deferred_without_retry_after(step))
    kinds.append(Violation.wrote_outside(step, changes.copy()))
    kinds.append(Violation.unexpected_outcome(step, Outcome.SUCCESS, Outcome.HALT))
    kinds.append(Violation.rerun_outcome_changed(step, Outcome.SUCCESS, Outcome.HALT))
    kinds.append(Violation.not_idempotent(step, changes.copy()))
    kinds.append(Violation.rollback_claims_reversible(changes.copy()))
    kinds.append(Violation.residue_left(step, changes.copy()))
    kinds.append(Violation.cleanup_committed(changes.copy()))
    kinds.append(Violation.no_kill_points())
    kinds.append(Violation.kill_point_vanished(step, 3))
    kinds.append(Violation.crash_resume_diverges(step, 3, changes.copy()))
    kinds.append(Violation.deferred_left_state(changes.copy()))
    kinds.append(Violation.step_without_kill_points(step))
    kinds.append(Violation.rerun_reversible_changed(step, False, True))
    kinds.append(Violation.rerun_reason_changed(step, None, Optional[String]("r")))
    kinds.append(Violation.declined_rollback_changed(changes.copy()))
    kinds.append(Violation.refused_updater_key(step, Outcome.FAILURE))
    kinds.append(Violation.ran_while_locked(step, Outcome.SUCCESS, List[String]()))
    kinds.append(Violation.resume_without_drain_changed(changes.copy()))
    kinds.append(Violation.resume_left_drained(changes.copy()))
    kinds.append(Violation.drain_missed_deadline())
    kinds.append(Violation.drain_cut_work(changes.copy()))
    kinds.append(Violation.deferred_drain_not_resumed(changes.copy()))
    for i in range(len(kinds)):
        assert_true(String(kinds[i]) != "")
    # A few texts in full, as Rust's `Display` writes them.
    assert_equal(String(kinds[1]), "verify died of a signal")
    assert_equal(
        String(kinds[5]), 'verify wrote outside its record: ["c"]'
    )
    assert_equal(String(kinds[6]), "verify ended Halt, expected Success")
    assert_equal(
        String(kinds[17]),
        "verify said reversible=false the first time and true the second",
    )
    assert_equal(
        String(kinds[18]),
        'verify failed with reason None the first time and Some("r") the second',
    )
    assert_equal(
        String(kinds[24]),
        "drain exited 0 with work in flight after its deadline had passed",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
