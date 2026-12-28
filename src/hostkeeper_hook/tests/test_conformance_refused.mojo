# =============================================================================
# hostkeeper_hook tests: the conformance harness refuses a hook by name.
# =============================================================================
#
# Ported from the hooks with one flaw each of `tests/conformance.rs` of the Rust
# crate `hostkeeper-hook`: the example hook with one deliberate flaw each
# (`--defect=<name>`), which the harness must refuse with a violation of a
# named kind carrying the step and the changes the Rust test asserts. Each
# test names its Rust test. The example runs in this process; every test works
# in a folder of its own under the run's scratch directory.
# =============================================================================

from runtime_paths import test_tmpdir
from std.os import makedirs
from std.testing import TestSuite, assert_equal

from hostkeeper_hook.conformance import (
    Conformance,
    Fault,
    HookCommand,
    Injection,
    Violation,
    ViolationKind,
    check,
)
from hostkeeper_hook.conformance._example import (
    _ExampleFake,
    _ExampleRunner,
    _example,
    _example_with,
)
from hostkeeper_hook.conformance.support import _one
from hostkeeper_hook.line import LineErrorKind
from hostkeeper_hook.outcome import Outcome
from hostkeeper_hook.step import Step

comptime _Harness = Conformance[_ExampleFake, _ExampleRunner]


# --- helpers -----------------------------------------------------------------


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


def _harness(name: String, var hook: HookCommand) raises -> _Harness:
    var base = _scratch(name)
    return _Harness(hook^, _ExampleFake(), _ExampleRunner(), base)


def _refused(name: String, var hook: HookCommand) raises -> Violation:
    """The violation `check` finds in the hook, which it must refuse."""
    var base = _scratch(name)
    try:
        _ = check(hook^, _ExampleFake(), _ExampleRunner(), base)
    except e:
        return e.copy()
    raise Error("the harness must refuse this hook: " + name)


def _refused_scenario(
    name: String, var hook: HookCommand, faults: List[Injection]
) raises -> Violation:
    var harness = _harness(name, hook^)
    try:
        _ = harness.scenario(faults)
    except e:
        return e.copy()
    raise Error("the harness must refuse this hook: " + name)


def _refused_crash(name: String, var hook: HookCommand) raises -> Violation:
    var harness = _harness(name, hook^)
    try:
        _ = harness.crash_resume()
    except e:
        return e.copy()
    raise Error("crash-resume must refuse this hook: " + name)


def _refused_lock(name: String, var hook: HookCommand) raises -> Violation:
    var harness = _harness(name, hook^)
    try:
        harness.exclusive_record()
    except e:
        return e.copy()
    raise Error("the record lock must be refused: " + name)


def _refused_keys(name: String, var hook: HookCommand) raises -> Violation:
    var harness = _harness(name, hook^)
    try:
        harness.tolerates_unknown_updater_keys()
    except e:
        return e.copy()
    raise Error("the unknown key must be refused: " + name)


def _is(v: Violation, kind: ViolationKind, step: Step) raises:
    assert_equal(v.kind, kind)
    assert_equal(v.step, step)


def _is_with(
    v: Violation, kind: ViolationKind, step: Step, changes: String
) raises:
    _is(v, kind, step)
    assert_equal(_joined(v.changes), changes)


# --- hooks with one flaw each ------------------------------------------------


# Rust `a_step_that_is_not_idempotent_is_refused`: a step that changes the
# world every time it runs.
def test_a_step_that_is_not_idempotent_is_refused() raises:
    var v = _refused("bad-idempotent", _example_with("non-idempotent"))
    _is_with(v, ViolationKind.NOT_IDEMPOTENT, Step.CUTOVER, "changed log")


# Rust `a_step_that_exits_zero_without_the_line_is_refused`: a success with no
# JSON last line, or one that is not JSON.
def test_a_step_that_exits_zero_without_the_line_is_refused() raises:
    var missing = _refused("bad-no-line", _example_with("no-line-on-success"))
    _is(missing, ViolationKind.LINE, Step.VERIFY)
    assert_equal(missing.line_error.value().kind, LineErrorKind.MISSING)

    var broken = _refused("bad-bad-line", _example_with("bad-line"))
    _is(broken, ViolationKind.LINE, Step.VERIFY)
    assert_equal(broken.line_error.value().kind, LineErrorKind.MALFORMED)


# Rust `a_step_whose_last_line_is_an_array_of_the_fields_is_refused`: a last
# line that lists every field of the report in an array (the sequence form
# serde reads a struct from) is not the report object the contract asks for.
def test_a_step_whose_last_line_is_an_array_of_the_fields_is_refused() raises:
    var v = _refused("bad-array-line", _example_with("array-line"))
    _is(v, ViolationKind.LINE, Step.VERIFY)
    assert_equal(v.line_error.value().kind, LineErrorKind.MALFORMED)
    assert_equal(v.line_error.value().text, "not a JSON object")


# Rust `a_hook_that_changes_only_the_mode_of_a_guarded_path_is_refused`: a
# write guard that compares bytes and kinds but not permissions would miss a
# hook that changes only the mode of a guarded file (the params file) or
# directory (`outside/`).
def test_a_hook_that_changes_only_the_mode_of_a_guarded_path_is_refused() raises:
    var params = _refused("bad-chmods-params", _example_with("chmods-params"))
    _is_with(
        params,
        ViolationKind.WROTE_OUTSIDE,
        Step.PREPARE,
        "changed control/params.toml",
    )
    var outside = _refused("bad-chmods-outside", _example_with("chmods-outside"))
    _is_with(
        outside, ViolationKind.WROTE_OUTSIDE, Step.PREPARE, "changed outside"
    )


# Rust `a_hook_that_writes_outside_its_record_is_refused`: a hook that writes
# the service's own data directory (the old state file location) or anywhere
# but its record.
def test_a_hook_that_writes_outside_its_record_is_refused() raises:
    var v = _refused("bad-outside", _example_with("writes-outside"))
    _is_with(
        v,
        ViolationKind.WROTE_OUTSIDE,
        Step.PREPARE,
        "added outside/state.json",
    )


# Rust `a_rollback_after_the_commit_that_claims_reversible_is_refused`: a
# rollback after the commit that claims it gave everything back when it did
# not.
def test_a_rollback_after_the_commit_that_claims_reversible_is_refused() raises:
    var hook = _example(
        ["update-hook", "--irreversible-cutover", "--defect=reversible-lie"]
    )
    var v = _refused("bad-reversible-lie", hook^)
    assert_equal(v.kind, ViolationKind.ROLLBACK_CLAIMS_REVERSIBLE)
    assert_equal(_joined(v.changes), "added stopped")


# Rust `a_step_that_ends_outside_the_contract_is_refused`: a hook that dies of
# a signal, exits with a code the contract does not define, or defers without
# saying when.
def test_a_step_that_ends_outside_the_contract_is_refused() raises:
    var died = _refused("bad-signal", _example_with("signal"))
    _is(died, ViolationKind.DIED_BY_SIGNAL, Step.VERIFY)

    var exit_two = _refused("bad-exit-2", _example_with("exit-2"))
    _is(exit_two, ViolationKind.UNKNOWN_EXIT, Step.VERIFY)
    assert_equal(exit_two.code, 2)

    var deferred = _refused_scenario(
        "bad-defer",
        _example_with("defer-no-retry"),
        _one(Step.PREPARE, Fault.DEFER),
    )
    _is(deferred, ViolationKind.DEFERRED_WITHOUT_RETRY_AFTER, Step.PREPARE)


# Rust `a_step_whose_second_run_fails_is_refused`: a step that ends
# differently the second time.
def test_a_step_whose_second_run_fails_is_refused() raises:
    var v = _refused("bad-second-run", _example_with("second-run-fails"))
    _is(v, ViolationKind.RERUN_OUTCOME_CHANGED, Step.CLEANUP)
    assert_equal(v.first, Outcome.SUCCESS)
    assert_equal(v.second, Outcome.FAILURE)


# Rust `a_hook_that_diverges_after_a_crash_is_refused`: a hook that cannot
# resume after a crash in the middle of a step.
def test_a_hook_that_diverges_after_a_crash_is_refused() raises:
    var v = _refused_crash("bad-crash", _example_with("resume-diverges"))
    _is_with(
        v, ViolationKind.CRASH_RESUME_DIVERGES, Step.CUTOVER, "changed marker"
    )
    assert_equal(v.kill_at, 2)


# Rust `a_hook_with_no_kill_points_is_refused`: a fake service with no kill
# points passing crash-resume would check nothing.
def test_a_hook_with_no_kill_points_is_refused() raises:
    var v = _refused_crash("bad-ungated", _example_with("ungated"))
    assert_equal(v.kind, ViolationKind.NO_KILL_POINTS)


# Rust `kill_points_that_come_and_go_are_refused`: a kill point that was in the
# first run and not in the next.
def test_kill_points_that_come_and_go_are_refused() raises:
    var v = _refused_crash("bad-flaky", _example_with("flaky-gates"))
    _is(v, ViolationKind.KILL_POINT_VANISHED, Step.PREPARE)


# Rust
# `a_cleanup_that_commits_after_a_rollback_and_a_rollback_that_leaves_residue_are_refused`:
# a cleanup that finishes an update that was rolled back, and a rollback that
# leaves the cordon behind.
def test_a_cleanup_that_commits_after_a_rollback_and_a_rollback_that_leaves_residue_are_refused() raises:
    var committed = _refused("bad-cleanup-commits", _example_with("cleanup-commits"))
    assert_equal(committed.kind, ViolationKind.CLEANUP_COMMITTED)

    var residue = _refused("bad-residue", _example_with("leaves-cordon"))
    _is_with(residue, ViolationKind.RESIDUE_LEFT, Step.ROLLBACK, "cordon")


# Rust `a_hook_that_runs_while_the_record_is_locked_is_refused`: a hook that
# ignores the record lock and runs a second copy of a step.
def test_a_hook_that_runs_while_the_record_is_locked_is_refused() raises:
    var v = _refused_lock("bad-lock", _example_with("ignores-lock"))
    _is(v, ViolationKind.RAN_WHILE_LOCKED, Step.PREPARE)
    assert_equal(v.got, Outcome.SUCCESS)


# Rust
# `a_refusal_that_changes_the_world_and_a_cleanup_that_leaves_residue_are_refused`:
# a hook that refuses while the record is locked but changes the world anyway,
# and one whose cleanup leaves the cordon behind.
def test_a_refusal_that_changes_the_world_and_a_cleanup_that_leaves_residue_are_refused() raises:
    var locked = _refused_lock("bad-lock-writes", _example_with("writes-when-locked"))
    _is(locked, ViolationKind.RAN_WHILE_LOCKED, Step.PREPARE)
    assert_equal(locked.got, Outcome.FAILURE)

    var residue = _refused(
        "bad-cleanup-residue", _example_with("cleanup-leaves-cordon")
    )
    _is_with(residue, ViolationKind.RESIDUE_LEFT, Step.CLEANUP, "cordon")


# Rust `a_hook_that_refuses_an_unknown_updater_key_is_refused`: the updater
# adds reserved keys over time, and an older hook must ignore them; every step
# of an update reads the one params file, so a hook that refuses the key only
# in a later step is refused there.
def test_a_hook_that_refuses_an_unknown_updater_key_is_refused() raises:
    var first = _refused_keys(
        "bad-unknown-key", _example_with("refuses-unknown-updater-key")
    )
    _is(first, ViolationKind.REFUSED_UPDATER_KEY, Step.PREPARE)
    assert_equal(first.got, Outcome.FAILURE)

    var verify = _refused_keys(
        "bad-refuses-unknown-updater-key-in-verify",
        _example_with("refuses-unknown-updater-key-in-verify"),
    )
    _is(verify, ViolationKind.REFUSED_UPDATER_KEY, Step.VERIFY)
    assert_equal(verify.got, Outcome.FAILURE)

    var rollback = _refused_keys(
        "bad-refuses-unknown-updater-key-in-rollback",
        _example_with("refuses-unknown-updater-key-in-rollback"),
    )
    _is(rollback, ViolationKind.REFUSED_UPDATER_KEY, Step.ROLLBACK)
    assert_equal(rollback.got, Outcome.FAILURE)

    var good = _harness("good-unknown-key", _example(["update-hook"]))
    try:
        good.tolerates_unknown_updater_keys()
    except e:
        raise Error(String(e))


# Rust `a_hook_that_cannot_do_a_first_install_is_refused`: a hook that works
# only with a previous release, which a first install does not have.
def test_a_hook_that_cannot_do_a_first_install_is_refused() raises:
    var v = _refused("bad-first-install", _example_with("needs-previous"))
    _is(v, ViolationKind.UNEXPECTED_OUTCOME, Step.PREPARE)
    assert_equal(v.wanted, Outcome.SUCCESS)
    assert_equal(v.got, Outcome.FAILURE)


# Rust `a_record_that_grows_or_diverges_is_refused`: a harness that compares
# the world and not the hook's record would miss a record that grows on every
# rerun, or differs after a resume.
def test_a_record_that_grows_or_diverges_is_refused() raises:
    var grows = _refused("bad-record-grows", _example_with("record-grows"))
    _is_with(grows, ViolationKind.NOT_IDEMPOTENT, Step.CUTOVER, "changed record/log")

    var diverges = _refused_crash(
        "bad-record-resume", _example_with("resume-diverges-record")
    )
    _is_with(
        diverges,
        ViolationKind.CRASH_RESUME_DIVERGES,
        Step.CUTOVER,
        "changed record/marker",
    )


# Rust `a_rollback_that_diverges_after_a_crash_is_refused`: crash-resume must
# not stop at the steps of a successful update: a rollback killed part-way must
# be resumable too.
def test_a_rollback_that_diverges_after_a_crash_is_refused() raises:
    var v = _refused_crash("bad-rollback-crash", _example_with("rollback-diverges"))
    _is_with(
        v, ViolationKind.CRASH_RESUME_DIVERGES, Step.ROLLBACK, "changed rb-marker"
    )


# Rust `a_hook_that_writes_its_params_or_the_sandbox_root_is_refused`: the
# write guard goes past the artifact and `outside/`: the params file and the
# sandbox root are guarded too.
def test_a_hook_that_writes_its_params_or_the_sandbox_root_is_refused() raises:
    var control = _refused("bad-writes-control", _example_with("writes-control"))
    _is_with(
        control,
        ViolationKind.WROTE_OUTSIDE,
        Step.CUTOVER,
        "changed control/params.toml",
    )
    var root = _refused("bad-writes-root", _example_with("writes-root"))
    _is_with(root, ViolationKind.WROTE_OUTSIDE, Step.CUTOVER, "added stray")


# Rust `a_step_with_no_kill_point_is_refused_even_when_others_have_them`: a
# step that changes things with no kill point is not hidden by other steps that
# have them.
def test_a_step_with_no_kill_point_is_refused_even_when_others_have_them() raises:
    var v = _refused_crash("bad-ungated-cutover", _example_with("ungated-cutover"))
    _is(v, ViolationKind.STEP_WITHOUT_KILL_POINTS, Step.CUTOVER)


# Rust `a_step_whose_reversible_flips_on_the_second_run_is_refused`: a step
# whose `reversible` differs between two runs.
def test_a_step_whose_reversible_flips_on_the_second_run_is_refused() raises:
    var v = _refused("bad-reversible-flips", _example_with("reversible-flips"))
    _is(v, ViolationKind.RERUN_REVERSIBLE_CHANGED, Step.CLEANUP)
    assert_equal(v.first_reversible, False)
    assert_equal(v.second_reversible, True)


# Rust `a_hook_that_ignores_a_fault_or_keeps_state_after_a_deferral_is_refused`:
# a fake whose injected fault the hook does not honour, and a deferral that
# leaves the world changed.
def test_a_hook_that_ignores_a_fault_or_keeps_state_after_a_deferral_is_refused() raises:
    var ignored = _refused_scenario(
        "bad-ignores-faults",
        _example_with("ignores-faults"),
        _one(Step.CUTOVER, Fault.FAIL),
    )
    _is(ignored, ViolationKind.UNEXPECTED_OUTCOME, Step.CUTOVER)
    assert_equal(ignored.wanted, Outcome.FAILURE)
    assert_equal(ignored.got, Outcome.SUCCESS)

    var kept = _refused_scenario(
        "bad-defer-state",
        _example_with("rollback-says-irreversible"),
        _one(Step.PREPARE, Fault.DEFER),
    )
    assert_equal(kept.kind, ViolationKind.DEFERRED_LEFT_STATE)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
