# =============================================================================
# hostkeeper_hook tests: the harness's allowances.
# =============================================================================
#
# Ported from `tests/allowances.rs` and the unit tests of `src/conformance/
# allow.rs` of the Rust crate `hostkeeper-hook` (each test names its Rust
# test): three behaviours a hook may show for safety, each refused by the
# strict harness, accepted when the hook's test declares it, and accepted no
# further than the allowance says. The hook is the example hook with a
# `--behaviour=` switch for each; it runs in this process, and every test
# works in a folder of its own under the run's scratch directory.
# =============================================================================

from runtime_paths import test_tmpdir
from std.os import listdir, makedirs
from std.os.path import exists, isdir
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from hostkeeper_hook._ffi import _readlink
from hostkeeper_hook.conformance import (
    NO_PREVIOUS_RELEASE,
    Allowances,
    Conformance,
    Entry,
    HookCommand,
    LapsingCordon,
    Summary,
    Tree,
    Violation,
    ViolationKind,
    changes,
)
from hostkeeper_hook.conformance._example import (
    _ExampleFake,
    _ExampleRunner,
    _behaving,
    _example,
)
from hostkeeper_hook.line import StepReport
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


def _harness_with(
    name: String,
    var hook: HookCommand,
    var allow: Allowances,
    first_install: Bool,
) raises -> _Harness:
    """A harness for the example hook that accepts what `allow` declares, and
    runs the checks as a first install when asked."""
    var base = _scratch(name)
    var harness = _Harness(
        hook^, _ExampleFake(), _ExampleRunner(), base
    ).with_allowances(allow^)
    if first_install:
        return harness^.with_first_install()
    return harness^


def _passes(
    name: String, var hook: HookCommand, var allow: Allowances
) raises -> Summary:
    """Every check of the harness on `hook`, accepting what `allow` declares;
    they must pass."""
    var harness = _harness(name, hook^).with_allowances(allow^)
    try:
        return harness.check_all()
    except e:
        raise Error(name + ": " + String(e))


def _refused(
    name: String, var hook: HookCommand, var allow: Allowances
) raises -> Violation:
    """The violation of `check_all` on `hook`, accepting what `allow`
    declares."""
    var harness = _harness(name, hook^).with_allowances(allow^)
    try:
        _ = harness.check_all()
    except e:
        return e.copy()
    raise Error("the harness must refuse this hook: " + name)


def _refused_idempotence(
    name: String,
    var hook: HookCommand,
    var allow: Allowances,
    first_install: Bool,
) raises -> Violation:
    """The violation of `idempotence` alone (as an update, or as a first
    install)."""
    var harness = _harness_with(name, hook^, allow^, first_install)
    try:
        harness.idempotence()
    except e:
        return e.copy()
    raise Error("idempotence must refuse this hook: " + name)


def _crash_diverges(v: Violation, kill_at: Int, changed: String) raises:
    assert_equal(v.kind, ViolationKind.CRASH_RESUME_DIVERGES)
    assert_equal(v.step, Step.PREPARE)
    assert_equal(v.kill_at, kill_at)
    assert_equal(_joined(v.changes), changed)


def _unexpected_rollback(v: Violation, got: Outcome) raises:
    assert_equal(v.kind, ViolationKind.UNEXPECTED_OUTCOME)
    assert_equal(v.step, Step.ROLLBACK)
    assert_equal(v.wanted, Outcome.SUCCESS)
    assert_equal(v.got, got)


def _rerun_reversible() -> Allowances:
    var allow = Allowances()
    allow.rollback_rerun_may_say_reversible = True
    return allow^


def _cordon_at(path: String) -> LapsingCordon:
    """The example's cordon declaration, with the cordon at `path`: its
    ownership is the record's `cordon_mine`."""
    var paths: List[String] = [path]
    var ownership: List[String] = ["record/cordon_mine"]
    return LapsingCordon(paths^, ownership^)


def _lapsing(path: String) -> Allowances:
    var allow = Allowances()
    allow.lapsing_cordon = Optional[LapsingCordon](_cordon_at(path))
    return allow^


def _first_install_rollback() -> Allowances:
    var allow = Allowances()
    allow.first_install_rollback_may_fail = True
    return allow^


def _all_three() -> Allowances:
    """Every allowance at once: what a hook that shows all three behaviours
    declares."""
    var allow = Allowances()
    allow.rollback_rerun_may_say_reversible = True
    allow.lapsing_cordon = Optional[LapsingCordon](_cordon_at("cordon"))
    allow.first_install_rollback_may_fail = True
    return allow^


# --- a hook that declares nothing is checked strictly ---------------------------


# Rust `the_default_declares_nothing_and_a_strict_hook_passes_either_way`: an
# allowance that is on by default would make the harness lenient; the harness
# without allowances is the strict one, and a hook that keeps the contract
# passes it with or without all three declared.
def test_the_default_declares_nothing_and_a_strict_hook_passes_either_way() raises:
    var none = Allowances()
    assert_false(none.rollback_rerun_may_say_reversible)
    assert_false(Bool(none.lapsing_cordon))
    assert_false(none.first_install_rollback_may_fail)

    var names: List[String] = ["allow-strict", "allow-strict-irr"]
    for i in range(len(names)):
        var hook = _example(["update-hook"])
        if i == 1:
            hook = _example(["update-hook", "--irreversible-cutover"])
        _ = _passes(names[i] + "-default", hook.copy(), Allowances())
        _ = _passes(names[i] + "-all", hook^, _all_three())


# --- C1: a rollback rerun that finds no record may say reversible:true -----------


# Rust `a_rollback_rerun_that_says_reversible_passes_only_when_declared`: a
# rollback rerun saying `reversible: true` after a first run that said `false`
# is refused unless the hook declared it.
def test_a_rollback_rerun_that_says_reversible_passes_only_when_declared() raises:
    var hook = _behaving(True, ["forgets-commit"])
    var v = _refused("c1-strict", hook.copy(), Allowances())
    assert_equal(v.kind, ViolationKind.RERUN_REVERSIBLE_CHANGED)
    assert_equal(v.step, Step.ROLLBACK)
    assert_equal(v.first_reversible, False)
    assert_equal(v.second_reversible, True)
    _ = _passes("c1-declared", hook^, _rerun_reversible())


# Rust `a_rollback_rerun_with_another_outcome_is_refused_even_when_declared`:
# the allowance for the flag does not let the outcome change: a rollback rerun
# that fails where the first succeeded is refused, declared or not.
def test_a_rollback_rerun_with_another_outcome_is_refused_even_when_declared() raises:
    var hook = _behaving(True, ["forgets-commit", "rollback-rerun-fails"])
    var v = _refused("c1-outcome", hook^, _rerun_reversible())
    assert_equal(v.kind, ViolationKind.RERUN_OUTCOME_CHANGED)
    assert_equal(v.step, Step.ROLLBACK)
    assert_equal(v.first, Outcome.SUCCESS)
    assert_equal(v.second, Outcome.FAILURE)


# Rust
# `a_rollback_rerun_that_says_reversible_and_changes_things_is_refused_even_when_declared`:
# a rollback rerun that makes the allowed rise and writes the world, or its
# record, is refused with the allowance declared.
def test_a_rollback_rerun_that_says_reversible_and_changes_things_is_refused_even_when_declared() raises:
    var behaviours: List[String] = [
        "rollback-rerun-touches-world",
        "rollback-rerun-touches-record",
    ]
    var names: List[String] = ["c1-world", "c1-record"]
    var changed: List[String] = ["added rerun", "added record/rerun"]
    for i in range(2):
        var hook = _behaving(True, ["forgets-commit", behaviours[i]])
        var v = _refused_idempotence(names[i], hook^, _rerun_reversible(), False)
        assert_equal(v.kind, ViolationKind.NOT_IDEMPOTENT)
        assert_equal(v.step, Step.ROLLBACK)
        assert_equal(_joined(v.changes), changed[i])


# Rust `the_rollback_allowance_does_not_cover_another_step`: the allowance does
# not reach past `rollback`: a cleanup whose `reversible` changes on the second
# run is refused with it declared.
def test_the_rollback_allowance_does_not_cover_another_step() raises:
    var hook = _example(["update-hook", "--defect=reversible-flips"])
    var v = _refused("c1-cleanup", hook^, _rerun_reversible())
    assert_equal(v.kind, ViolationKind.RERUN_REVERSIBLE_CHANGED)
    assert_equal(v.step, Step.CLEANUP)
    assert_equal(v.first_reversible, False)
    assert_equal(v.second_reversible, True)


# --- C2: a cordon left to lapse after a crash between placing and recording it ----


# Rust `a_cordon_left_by_a_crash_before_its_record_passes_only_when_declared`: a
# cordon left after a crash right after it was placed and before the hook
# recorded it is refused unless the hook declared it. The crash is the third
# kill point of `prepare`: after `next` and the cordon.
def test_a_cordon_left_by_a_crash_before_its_record_passes_only_when_declared() raises:
    var hook = _behaving(False, ["cordon-unowned"])
    var v = _refused("c2-strict", hook.copy(), Allowances())
    _crash_diverges(v, 3, "added cordon")
    _ = _passes("c2-declared", hook^, _lapsing("cordon"))


# Rust `a_cordon_left_by_a_crash_outside_the_window_is_refused_even_when_declared`:
# the window is the one kill point right after the cordon was placed: a hook
# that records its cordon two changes later leaves it after a crash at the
# fourth point, and that is refused although the third (the window) is
# accepted.
def test_a_cordon_left_by_a_crash_outside_the_window_is_refused_even_when_declared() raises:
    var hook = _behaving(False, ["cordon-recorded-late"])
    var v = _refused("c2-late", hook^, _lapsing("cordon"))
    _crash_diverges(v, 4, "added cordon")


# Rust `a_cordon_that_names_its_sandbox_opens_no_window_of_its_own`: the window
# is not judged on bytes that differ from sandbox to sandbox: with a cordon that
# holds its sandbox's directory name and the world's path, the late-recording
# hook is still refused at the first kill outside the window (the fourth), and a
# hook that records its cordon right after placing it still passes.
def test_a_cordon_that_names_its_sandbox_opens_no_window_of_its_own() raises:
    var late = _behaving(False, ["cordon-recorded-late", "cordon-sandboxed"])
    var v = _refused("c2-late-sandboxed", late^, _lapsing("cordon"))
    _crash_diverges(v, 4, "added cordon")
    var early = _behaving(False, ["cordon-unowned", "cordon-sandboxed"])
    _ = _passes("c2-sandboxed", early^, _lapsing("cordon"))


# Rust
# `a_cordon_left_although_its_ownership_was_recorded_is_refused_even_when_declared`:
# the window does not open when the hook had recorded the cordon as its own: a
# hook that records it before placing it, and then leaves it after a crash right
# after placing it (the fourth point), is refused with the allowance declared.
def test_a_cordon_left_although_its_ownership_was_recorded_is_refused_even_when_declared() raises:
    var hook = _behaving(False, ["cordon-recorded-first"])
    var v = _refused("c2-recorded-first", hook^, _lapsing("cordon"))
    _crash_diverges(v, 4, "added cordon")


# Rust `an_operators_cordon_keeps_its_lease_state_under_the_allowance`: a hook
# under the allowance must not rewrite or lift an operator's cordon: with one in
# the world from the start, every check passes and every sandbox ends with the
# operator's lease state as it was, through reruns, crash-resume and the
# sequences.
def test_an_operators_cordon_keeps_its_lease_state_under_the_allowance() raises:
    var lease = String("operator lease 7, expires at 4100")
    var base = _scratch("c2-operator")
    var harness = _Harness(
        _behaving(False, ["cordon-unowned"]),
        _ExampleFake().with_operator_cordon(lease),
        _ExampleRunner(),
        base,
    ).with_allowances(_lapsing("cordon"))
    try:
        _ = harness.check_all()
    except e:
        raise Error("declared: accepted: " + String(e))
    var runs = 0
    var names = listdir(base)
    for i in range(len(names)):
        var run = base + "/" + String(names[i])
        if isdir(run + "/world"):
            runs += 1
            with open(run + "/world/cordon", "r") as f:
                assert_equal(f.read(), lease)
    assert_true(runs > 10)


# Rust `in_the_window_only_the_declared_cordon_is_set_aside`: the allowance does
# not set aside more than the declared cordon: in the window, another path left
# behind is refused, and so is the cordon itself when the declaration names
# another path.
def test_in_the_window_only_the_declared_cordon_is_set_aside() raises:
    var noted = _behaving(False, ["cordon-unowned-noted"])
    var v = _refused("c2-noted", noted^, _lapsing("cordon"))
    _crash_diverges(v, 3, "added foreign-cordon")
    var plain = _behaving(False, ["cordon-unowned"])
    var other = _refused("c2-other-path", plain^, _lapsing("drain"))
    _crash_diverges(other, 3, "added cordon")


# --- C3: a first-install rollback after cutover may fail with no_previous_release --


# Rust `a_first_install_rollback_that_fails_for_no_previous_release_passes_only_when_declared`:
# a first-install rollback failing with `no_previous_release` is refused unless
# the hook declared it. The update half of the checks still requires the
# rollback to succeed, and it does.
def test_a_first_install_rollback_that_fails_for_no_previous_release_passes_only_when_declared() raises:
    var hook = _behaving(False, ["first-install-no-rollback"])
    var v = _refused("c3-strict", hook.copy(), Allowances())
    _unexpected_rollback(v, Outcome.FAILURE)
    _ = _passes("c3-declared", hook^, _first_install_rollback())


# Rust `a_declined_first_install_rollback_with_the_probe_key_passes_only_when_declared`:
# the unknown-key check, which runs `rollback` after `cutover` with the probe
# key, takes a declined first-install rollback for a refusal of the key unless
# the hook declared it.
def test_a_declined_first_install_rollback_with_the_probe_key_passes_only_when_declared() raises:
    var declared = _harness_with(
        "c3-probe-declared",
        _behaving(False, ["first-install-no-rollback"]),
        _first_install_rollback(),
        True,
    )
    try:
        declared.tolerates_unknown_updater_keys()
    except e:
        raise Error("declared: accepted: " + String(e))

    var strict = _harness_with(
        "c3-probe-strict",
        _behaving(False, ["first-install-no-rollback"]),
        Allowances(),
        True,
    )
    var found: Optional[Violation] = None
    try:
        strict.tolerates_unknown_updater_keys()
    except e:
        found = Optional[Violation](e.copy())
    assert_true(Bool(found))
    assert_equal(found.value().kind, ViolationKind.REFUSED_UPDATER_KEY)
    assert_equal(found.value().step, Step.ROLLBACK)
    assert_equal(found.value().got, Outcome.FAILURE)


# Rust `a_rollback_failure_with_a_previous_release_present_is_refused_even_when_declared`:
# the allowance does not reach an update: a rollback that fails with
# `no_previous_release` while the params name a previous release is refused,
# declared or not.
def test_a_rollback_failure_with_a_previous_release_present_is_refused_even_when_declared() raises:
    var hook = _behaving(False, ["no-rollback-after-cutover"])
    var v = _refused_idempotence("c3-update", hook^, _first_install_rollback(), False)
    _unexpected_rollback(v, Outcome.FAILURE)


# Rust `a_first_install_rollback_failure_for_another_reason_is_refused_even_when_declared`:
# the allowance is not for any failure of a first-install rollback: one with a
# reason other than `no_previous_release` is refused, declared or not.
def test_a_first_install_rollback_failure_for_another_reason_is_refused_even_when_declared() raises:
    var hook = _behaving(False, ["first-install-no-rollback-busy"])
    var v = _refused_idempotence("c3-reason", hook^, _first_install_rollback(), True)
    _unexpected_rollback(v, Outcome.FAILURE)


# Rust `a_first_install_rollback_that_defers_or_halts_with_the_reason_is_refused`:
# only a failure (exit 1) may decline, so a deferral (with its
# `retry_after_secs`) or a halt saying `no_previous_release` is refused,
# declared or not.
def test_a_first_install_rollback_that_defers_or_halts_with_the_reason_is_refused() raises:
    var v = _refused_idempotence(
        "c3-defers",
        _behaving(False, ["first-install-defers-rollback"]),
        _first_install_rollback(),
        True,
    )
    _unexpected_rollback(v, Outcome.DEFERRED)
    var h = _refused_idempotence(
        "c3-halts",
        _behaving(False, ["first-install-halts-rollback"]),
        _first_install_rollback(),
        True,
    )
    _unexpected_rollback(h, Outcome.HALT)


# Rust `a_declined_rollback_whose_reversible_flips_is_refused_even_with_both_allowances`:
# a declined rollback whose `reversible` changes on the rerun (it decides
# between `Failed(after_commit)` and `halt`) is refused with the first-install
# allowance, and with the rollback-rerun allowance as well, which covers only a
# rollback that succeeded.
def test_a_declined_rollback_whose_reversible_flips_is_refused_even_with_both_allowances() raises:
    var both = Allowances()
    both.rollback_rerun_may_say_reversible = True
    both.first_install_rollback_may_fail = True
    var allows = List[Allowances]()
    allows.append(_first_install_rollback())
    allows.append(both^)
    var names: List[String] = ["c3-flips", "c3-flips-c1"]
    for i in range(2):
        var hook = _behaving(False, ["first-install-no-rollback-rerun-flips"])
        var v = _refused_idempotence(names[i], hook^, allows[i].copy(), True)
        assert_equal(v.kind, ViolationKind.RERUN_REVERSIBLE_CHANGED)
        assert_equal(v.step, Step.ROLLBACK)
        assert_equal(v.first_reversible, False)
        assert_equal(v.second_reversible, True)


# Rust `with_first_install_check_all_still_requires_a_rollback_in_crash_resume`:
# the first-install allowance is not read as covering every check: with
# `with_first_install`, `check_all` still refuses the declined rollback where
# crash-resume measures the rollback.
def test_with_first_install_check_all_still_requires_a_rollback_in_crash_resume() raises:
    var harness = _harness_with(
        "c3-first-install-all",
        _behaving(False, ["first-install-no-rollback"]),
        _first_install_rollback(),
        True,
    )
    var found: Optional[Violation] = None
    try:
        _ = harness.check_all()
    except e:
        found = Optional[Violation](e.copy())
    assert_true(Bool(found))
    _unexpected_rollback(found.value(), Outcome.FAILURE)


# Rust `a_declined_first_install_rollback_that_changes_things_or_its_reason_is_refused`:
# a declined first-install rollback is held to "fails the same way and changes
# nothing": one that took something away from the world or its record before it
# declined, one whose rerun fails with another reason, one whose rerun rolls
# back, and one whose rerun takes something away from the world or the record,
# are refused with the allowance declared.
def test_a_declined_first_install_rollback_that_changes_things_or_its_reason_is_refused() raises:
    var undoes = _refused_idempotence(
        "c3-undoes",
        _behaving(False, ["first-install-no-rollback-undoes"]),
        _first_install_rollback(),
        True,
    )
    assert_equal(undoes.kind, ViolationKind.DECLINED_ROLLBACK_CHANGED)
    assert_equal(_joined(undoes.changes), "removed next")

    var undoes_record = _refused_idempotence(
        "c3-undoes-record",
        _behaving(False, ["first-install-no-rollback-undoes-record"]),
        _first_install_rollback(),
        True,
    )
    assert_equal(undoes_record.kind, ViolationKind.DECLINED_ROLLBACK_CHANGED)
    assert_equal(_joined(undoes_record.changes), "removed record/target")

    var busy = _refused_idempotence(
        "c3-then-busy",
        _behaving(False, ["first-install-no-rollback-then-busy"]),
        _first_install_rollback(),
        True,
    )
    assert_equal(busy.kind, ViolationKind.RERUN_REASON_CHANGED)
    assert_equal(busy.step, Step.ROLLBACK)
    assert_equal(busy.first_reason.value(), "no_previous_release")
    assert_equal(busy.second_reason.value(), "agent_busy")

    var once = _refused_idempotence(
        "c3-once",
        _behaving(False, ["first-install-no-rollback-once"]),
        _first_install_rollback(),
        True,
    )
    assert_equal(once.kind, ViolationKind.RERUN_OUTCOME_CHANGED)
    assert_equal(once.step, Step.ROLLBACK)
    assert_equal(once.first, Outcome.FAILURE)
    assert_equal(once.second, Outcome.SUCCESS)

    var rerun = _refused_idempotence(
        "c3-rerun-undoes",
        _behaving(False, ["first-install-no-rollback-rerun-undoes"]),
        _first_install_rollback(),
        True,
    )
    assert_equal(rerun.kind, ViolationKind.NOT_IDEMPOTENT)
    assert_equal(rerun.step, Step.ROLLBACK)
    assert_equal(_joined(rerun.changes), "removed next")

    var rerun_record = _refused_idempotence(
        "c3-rerun-undoes-record",
        _behaving(False, ["first-install-no-rollback-rerun-undoes-record"]),
        _first_install_rollback(),
        True,
    )
    assert_equal(rerun_record.kind, ViolationKind.NOT_IDEMPOTENT)
    assert_equal(rerun_record.step, Step.ROLLBACK)
    assert_equal(_joined(rerun_record.changes), "removed record/target")


# Rust `a_declined_first_install_rollback_leaves_the_update_cut_over`: a
# harness that, accepting a declined first-install rollback, still judges it as
# one that ran: the update stays cut over with its record kept, and the check
# passes.
def test_a_declined_first_install_rollback_leaves_the_update_cut_over() raises:
    var base = _scratch("c3-twice")
    var harness = _harness_with(
        "c3-twice",
        _behaving(False, ["first-install-no-rollback"]),
        _first_install_rollback(),
        True,
    )
    try:
        harness.idempotence()
    except e:
        raise Error("declared: accepted: " + String(e))
    # The second sandbox is the rollback's: the update stayed cut over, the
    # record kept.
    var target = String()
    var n = _readlink(base + "/run-2/world/current", target)
    assert_true(n >= 0)
    assert_equal(target, "v2")
    assert_true(exists(base + "/run-2/record/cutover"))


# Rust `a_hook_with_all_three_behaviours_passes_with_all_three_declared`: the
# three allowances do not interfere: a hook that shows all three behaviours
# passes every check with all three declared.
def test_a_hook_with_all_three_behaviours_passes_with_all_three_declared() raises:
    var hook = _behaving(
        True,
        ["forgets-commit", "cordon-unowned", "first-install-no-rollback"],
    )
    var summary = _passes("all-three", hook^, _all_three())
    assert_true(summary.kill_points > 0)
    assert_equal(len(summary.skipped), 0)


# --- the unit tests of allow.rs ---------------------------------------------------


def _tree(paths: List[String], bodies: List[String]) -> Tree:
    var tree = Tree()
    for i in range(len(paths)):
        tree.insert(paths[i], Entry.file_text(bodies[i]))
    return tree^


def _same(a: Tree, b: Tree) -> Bool:
    return len(changes(a, b)) == 0


def _cordon() -> Allowances:
    var allow = Allowances()
    allow.lapsing_cordon = Optional[LapsingCordon](_cordon_at("cordon"))
    return allow^


# Rust `only_a_declared_rise_of_reversible_is_accepted`: an allowance that lets
# the flag fall, or that is on without being declared, would be wrong.
def test_only_a_declared_rise_of_reversible_is_accepted() raises:
    var on = _rerun_reversible()
    assert_true(on.rollback_reversible_rise(False, True))
    assert_false(on.rollback_reversible_rise(True, False))
    assert_false(Allowances().rollback_reversible_rise(False, True))


# Rust `the_window_is_the_kill_right_after_an_unrecorded_cordon_appeared`: a
# window that opens on a cordon that was already there (renewed or not, its
# bytes from another sandbox or not), that went away, whose ownership is
# recorded, or whose ownership the allowance lists no path for, would be wrong.
def test_the_window_is_the_kill_right_after_an_unrecorded_cordon_appeared() raises:
    var none = Tree()
    var placed = _tree(["cordon"], ["1"])
    var renewed = _tree(["cordon"], ["2"])
    var owned = _tree(["cordon", "record/cordon_mine"], ["1", "1"])
    assert_true(_cordon().in_cordon_window(none, placed))
    assert_false(_cordon().in_cordon_window(placed, renewed))
    assert_false(_cordon().in_cordon_window(placed, placed))
    assert_false(_cordon().in_cordon_window(placed, none))
    assert_false(_cordon().in_cordon_window(none, owned))
    assert_false(Allowances().in_cordon_window(none, placed))
    var blind = Allowances()
    blind.lapsing_cordon = Optional[LapsingCordon](
        LapsingCordon(["cordon"], List[String]())
    )
    assert_false(blind.in_cordon_window(none, placed))


# Rust `only_a_cordon_that_is_there_is_set_aside`: setting aside a cordon that
# was removed, or a path that is not the cordon, would be wrong.
def test_only_a_cordon_that_is_there_is_set_aside() raises:
    var want = _tree(["current"], ["v2"])
    var left = _tree(["current", "cordon"], ["v2", "1"])
    var pair = _cordon().without_lapsed(want, left)
    assert_true(_same(pair.want, want))
    assert_true(_same(pair.got, want))

    var removed = _tree(["cordon"], ["1"])
    var kept = _cordon().without_lapsed(removed, Tree())
    assert_true(_same(kept.want, removed))
    assert_equal(len(kept.got.paths), 0)

    var other = _tree(["current", "drain"], ["v2", "1"])
    var untouched = _cordon().without_lapsed(want, other)
    assert_true(_same(untouched.got, other))

    var declared_none = Allowances().without_lapsed(want, left)
    assert_true(_same(declared_none.want, want))
    assert_true(_same(declared_none.got, left))


def _said(reason: Optional[String]) -> StepReport:
    var report = StepReport()
    report.reason = reason.copy()
    return report^


# Rust `a_rollback_may_fail_only_on_a_declared_first_install_with_the_reason`: a
# rollback failure accepted on an update, with another reason or outcome, or
# undeclared, would be wrong.
def test_a_rollback_may_fail_only_on_a_declared_first_install_with_the_reason() raises:
    var on = _first_install_rollback()
    var reason = _said(String(NO_PREVIOUS_RELEASE))
    assert_true(on.rollback_may_fail(True, Outcome.FAILURE, reason))
    assert_false(on.rollback_may_fail(False, Outcome.FAILURE, reason))
    assert_false(on.rollback_may_fail(True, Outcome.DEFERRED, reason))
    assert_false(on.rollback_may_fail(True, Outcome.HALT, reason))
    assert_false(on.rollback_may_fail(True, Outcome.FAILURE, _said(String("agent_busy"))))
    assert_false(on.rollback_may_fail(True, Outcome.FAILURE, _said(None)))
    assert_false(Allowances().rollback_may_fail(True, Outcome.FAILURE, reason))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
