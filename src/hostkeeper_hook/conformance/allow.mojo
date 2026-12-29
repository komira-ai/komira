# =============================================================================
# hostkeeper_hook/conformance/allow.mojo -- what a hook may declare the
# harness should accept.
# =============================================================================
#
# Three behaviours a hook may show for safety, each refused unless the hook's
# test opts in (`Conformance.with_allowances`): a `rollback` rerun that says
# `reversible: true` where the first run said `false`; a cordon left to lapse
# by its lease after a crash between placing it and recording it; and, on a
# first install, a `rollback` after `cutover` that fails with
# `NO_PREVIOUS_RELEASE`. docs/design/host-updates.md (section 9,
# "Allowances") says why each is safe. Port of `allow.rs`.
# =============================================================================

from hostkeeper_hook.conformance.sandbox import Tree
from hostkeeper_hook.line import StepReport
from hostkeeper_hook.outcome import Outcome

comptime NO_PREVIOUS_RELEASE = "no_previous_release"
"""The `reason` of a first-install `rollback` that refuses to stop what
`cutover` started because there is no previous release to go back to."""


struct LapsingCordon(Copyable, Movable):
    """A cordon the hook places and records as its own, in the state the
    harness compares: a world path as it is, a record path under `record/`.

    After a crash right after the change that placed the cordon, and before
    the hook recorded it, a run again cannot tell that cordon from one an
    operator placed, and leaves it. A divergence of `paths`, added or
    changed, is accepted only for a crash at the kill point right after the
    change that made a cordon path appear, and only while no path of
    `ownership` is there; a cordon removed, a divergence of any other path, a
    cordon left by a crash at any other point (a renewal of a cordon already
    there included), and a cordon left although its ownership was recorded,
    are still refused.

    The kill point before a kill ran in another sandbox, so the window is
    judged on which paths exist, never on what they hold: a cordon's bytes may
    name its sandbox (its path, its directory's name, a process id), and are
    compared only within one sandbox, against the run the harness is
    checking."""

    var paths: List[String]
    """The paths that hold the cordon."""
    var ownership: List[String]
    """The paths whose presence means the hook has recorded the cordon as its
    own. Empty: the harness cannot tell that the cordon is unrecorded, and
    accepts no cordon."""

    def __init__(out self, var paths: List[String], var ownership: List[String]):
        self.paths = paths^
        self.ownership = ownership^


struct TreePair(Copyable, Movable):
    """Two trees: what `Allowances.without_lapsed` leaves to compare."""

    var want: Tree
    var got: Tree

    def __init__(out self, var want: Tree, var got: Tree):
        self.want = want^
        self.got = got^


struct Allowances(Copyable, Movable):
    """The behaviours a hook declares; the default declares none, and the
    harness then checks strictly."""

    var rollback_rerun_may_say_reversible: Bool
    """A `rollback` run again may say `reversible: true` where the first run
    said `false` (a rerun that finds no record cannot know the first run
    committed). The updater ignores `reversible` on a `rollback` that
    succeeded, so only the flag of a successful rollback is let go: the rerun
    must still end as the first did and change nothing. A flag that falls from
    `true` to `false`, a flip of a failed rollback, and a flip on any other
    step are still refused."""
    var lapsing_cordon: Optional[LapsingCordon]
    """A cordon the hook may leave to lapse by its lease after a crash between
    placing it and recording it. `None`: no such cordon."""
    var first_install_rollback_may_fail: Bool
    """On a first install (no previous release in the params), a `rollback`
    after `cutover` may fail (exit `1`, not a deferral or a halt) with the
    reason `NO_PREVIOUS_RELEASE` rather than stop what it started. It must
    change nothing (world and record), and run again it must fail with the
    same reason and the same `reversible` and change nothing. With a previous
    release, or with another reason, the rollback must still succeed.

    It covers the `rollback` that `Conformance.idempotence` runs, which is what
    `Conformance.check_all` runs as a first install after its update checks. A
    caller that sets `Conformance.with_first_install` runs every check as a
    first install, and crash-resume and the sequences still require the
    rollback to succeed."""

    def __init__(out self):
        """Declares nothing."""
        self.rollback_rerun_may_say_reversible = False
        self.lapsing_cordon = None
        self.first_install_rollback_may_fail = False

    def rollback_reversible_rise(self, first: Bool, second: Bool) -> Bool:
        """Whether a `rollback` rerun that said `second` where the first said
        `first` is accepted."""
        return self.rollback_rerun_may_say_reversible and not first and second

    def in_cordon_window(self, before: Tree, at_kill: Tree) -> Bool:
        """Whether a crash that left the state `at_kill`, where the kill point
        before it (or the step's start) had left `before`, is the crash window
        of the lapsing cordon: a path of the cordon is there and was not
        before, and the hook has recorded no ownership. Only which paths exist
        is read, since `before` may come from another sandbox."""
        if not self.lapsing_cordon:
            return False
        var cordon = self.lapsing_cordon.value().copy()
        var placed = False
        for i in range(len(cordon.paths)):
            if at_kill.contains(cordon.paths[i]) and not before.contains(
                cordon.paths[i]
            ):
                placed = True
        var recorded = False
        for i in range(len(cordon.ownership)):
            if at_kill.contains(cordon.ownership[i]):
                recorded = True
        var unrecorded = len(cordon.ownership) > 0 and not recorded
        return placed and unrecorded

    def without_lapsed(self, want: Tree, got: Tree) -> TreePair:
        """`want` and `got` without the cordon paths that `got` holds: what
        is left to compare once a cordon left to lapse (added or changed) is
        set aside. A cordon path `got` lacks stays in both, so its removal is
        still a divergence."""
        var kept_want = want.copy()
        var kept_got = got.copy()
        if self.lapsing_cordon:
            var cordon = self.lapsing_cordon.value().copy()
            for i in range(len(cordon.paths)):
                if kept_got.remove(cordon.paths[i]):
                    _ = kept_want.remove(cordon.paths[i])
        return TreePair(kept_want^, kept_got^)

    def rollback_may_fail(
        self, first_install: Bool, outcome: Outcome, report: StepReport
    ) -> Bool:
        """Whether a `rollback` that ended as `outcome` saying `report` is the
        accepted failure of a first install (`first_install`: the params hold
        no previous release)."""
        if not (self.first_install_rollback_may_fail and first_install):
            return False
        if outcome != Outcome.FAILURE:
            return False
        if not report.reason:
            return False
        return report.reason.value() == NO_PREVIOUS_RELEASE
