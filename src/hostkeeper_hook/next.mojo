# =============================================================================
# hostkeeper_hook/next.mojo -- what the updater runs next, per step and
# outcome: the table of the contract as a pure function.
# =============================================================================
#
#   step ran   success (0)  failure (1), timeout, killed   deferred (75)   halt (76)
#   prepare    cutover      rollback, then Failed          rollback, then  stop, halt
#                           (before_commit, or after_commit Deferred
#                           if a step reported
#                           `reversible: false`)
#   cutover    verify       rollback, then Failed          rollback, then  stop, halt
#                                                          Deferred; only
#                                                          valid if nothing
#                                                          irreversible
#                                                          happened
#   verify     cleanup      rollback, then Failed with     verify again    stop, halt
#                           the hook's class               with the
#                                                          backoff until
#                                                          the deadline,
#                                                          then rollback
#   rollback   report the   before the commit: halt; after rollback again  stop, halt
#              original     it: Failed(after_commit) if    up to its
#              Failed or    the hook says `reversible:     bound, then as
#              Deferred     false`, else halt              for failure; but
#                                                          before the
#                                                          commit, with the
#                                                          reason
#                                                          `package_manager_busy`,
#                                                          Deferred
#   cleanup    Succeeded    if its line states `reversible: cleanup again  stop, halt
#              (with        true` (and nothing committed):  later, within
#              promotion_   rollback, and the host's result the same
#              pending of   is the rollback's; otherwise    retries
#              the last     (`false`, or the field left
#              verify)      out) cleanup again, up to
#                           `cleanup_retries`, then
#                           Failed(after_commit)
#   uninstall, drain, resume: Succeeded; Failed(before_commit) with the
#   hook's class; Deferred; halt. They are no steps of an update: each runs
#   alone and what it reports is the verdict.
#
# The function holds no clock and no counter: the updater says whether the
# verify deadline has passed and whether a retry is left (`Context`), and
# does the waiting itself.
# =============================================================================

from hostkeeper_hook.line import REASON_PACKAGE_MANAGER_BUSY, StepReport
from hostkeeper_hook.outcome import Outcome
from hostkeeper_hook.report import Class
from hostkeeper_hook.step import Step


@fieldwise_init
struct Phase(Equatable, ImplicitlyCopyable, Writable):
    """Where in the life of a failure it happened, assigned by the updater
    and never by the hook."""

    var _value: Int

    comptime BEFORE_COMMIT = Phase(0)
    """Nothing irreversible had been reported. Also the phase of a failed
    `cleanup` that was rolled back for stating `reversible: true`. It does
    not count toward the coordinator's `rollback_after_failed` (only
    `after_commit` and `gate_release` do)."""
    comptime GATE_RELEASE = Phase(1)
    """`verify` failed (or ran out of time) before the commit, the hook's
    class `release`."""
    comptime GATE_ENVIRONMENT = Phase(2)
    """As `GATE_RELEASE`, the hook's class `environment`."""
    comptime AFTER_COMMIT = Phase(3)
    """A step had reported `reversible: false`."""
    comptime HALT = Phase(4)
    """A halt."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("before_commit")
        elif self._value == 1:
            writer.write("gate_release")
        elif self._value == 2:
            writer.write("gate_environment")
        elif self._value == 3:
            writer.write("after_commit")
        else:
            writer.write("halt")


@fieldwise_init
struct VerdictKind(Equatable, ImplicitlyCopyable, Writable):
    """Which of the four verdicts."""

    var _value: Int

    comptime SUCCEEDED = VerdictKind(0)
    """The update is over and the service runs the new release."""
    comptime FAILED = VerdictKind(1)
    """The update failed, in a phase, blaming a class."""
    comptime DEFERRED = VerdictKind(2)
    """The host was not ready: order it again later."""
    comptime HALT = VerdictKind(3)
    """No further step runs; an operator clears it."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("succeeded")
        elif self._value == 1:
            writer.write("failed")
        elif self._value == 2:
            writer.write("deferred")
        else:
            writer.write("halt")


struct Verdict(Copyable, Equatable, Movable, Writable):
    """What the updater reports for the update when it is over. The fields
    of the kinds it is not hold their defaults. It writes as Rust's `Debug`
    of the verdict does, as in `Failed { phase: BeforeCommit, class: Release
    }`."""

    var kind: VerdictKind
    """Which verdict."""
    var promotion_pending: Bool
    """`SUCCEEDED` only."""
    var phase: Phase
    """`FAILED` only."""
    var class_: Class
    """`FAILED` only."""
    var retry_after_secs: Optional[UInt64]
    """`DEFERRED` only."""

    def __init__(out self, kind: VerdictKind):
        self.kind = kind
        self.promotion_pending = False
        self.phase = Phase.BEFORE_COMMIT
        self.class_ = Class.RELEASE
        self.retry_after_secs = None

    @staticmethod
    def succeeded(promotion_pending: Bool) -> Verdict:
        """The update succeeded, with the promotion still pending or not."""
        var verdict = Verdict(VerdictKind.SUCCEEDED)
        verdict.promotion_pending = promotion_pending
        return verdict^

    @staticmethod
    def failed(phase: Phase, class_: Class) -> Verdict:
        """The update failed in `phase`, blaming `class_`."""
        var verdict = Verdict(VerdictKind.FAILED)
        verdict.phase = phase
        verdict.class_ = class_
        return verdict^

    @staticmethod
    def deferred(retry_after_secs: Optional[UInt64]) -> Verdict:
        """The host was not ready; the hook's backoff, when it gave one."""
        var verdict = Verdict(VerdictKind.DEFERRED)
        verdict.retry_after_secs = retry_after_secs
        return verdict^

    @staticmethod
    def halt() -> Verdict:
        """No further step runs; an operator clears it."""
        return Verdict(VerdictKind.HALT)

    def __eq__(self, other: Self) -> Bool:
        return (
            self.kind == other.kind
            and self.promotion_pending == other.promotion_pending
            and self.phase == other.phase
            and self.class_ == other.class_
            and _same_secs(self.retry_after_secs, other.retry_after_secs)
        )

    def write_to(self, mut writer: Some[Writer]):
        if self.kind == VerdictKind.SUCCEEDED:
            writer.write(
                "Succeeded { promotion_pending: ",
                "true" if self.promotion_pending else "false",
                " }",
            )
        elif self.kind == VerdictKind.FAILED:
            writer.write(
                "Failed { phase: ",
                _phase_debug(self.phase),
                ", class: ",
                _class_debug(self.class_),
                " }",
            )
        elif self.kind == VerdictKind.DEFERRED:
            writer.write(
                "Deferred { retry_after_secs: ",
                _secs_debug(self.retry_after_secs),
                " }",
            )
        else:
            writer.write("Halt")


@fieldwise_init
struct NextKind(Equatable, ImplicitlyCopyable, Writable):
    """Which of the four things the updater does after a step."""

    var _value: Int

    comptime RUN = NextKind(0)
    """Run this other step."""
    comptime AGAIN = NextKind(1)
    """Run the same step again, after the backoff when the hook gave one."""
    comptime ROLLBACK = NextKind(2)
    """Run `rollback`; when it succeeds, report the verdict."""
    comptime REPORT = NextKind(3)
    """Run nothing more and report."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("run")
        elif self._value == 1:
            writer.write("again")
        elif self._value == 2:
            writer.write("rollback")
        else:
            writer.write("report")


struct Next(Copyable, Equatable, Movable, Writable):
    """What the updater does after a step. The fields of the kinds it is not
    hold their defaults. It writes as Rust's `Debug` of the value does."""

    var kind: NextKind
    """Which of the four."""
    var step: Step
    """`RUN`: the step to run; `AGAIN`: the step to run again."""
    var after_secs: Optional[UInt64]
    """`AGAIN`: the wait the hook asked for."""
    var verdict: Verdict
    """`ROLLBACK`: what to report when the rollback succeeds (`then`);
    `REPORT`: what to report."""

    def __init__(out self, kind: NextKind):
        self.kind = kind
        self.step = Step.PREPARE
        self.after_secs = None
        self.verdict = Verdict.halt()

    @staticmethod
    def run(step: Step) -> Next:
        """Run this other step."""
        var result = Next(NextKind.RUN)
        result.step = step
        return result^

    @staticmethod
    def again(step: Step, after_secs: Optional[UInt64]) -> Next:
        """Run the same step again, after `after_secs` when the hook gave a
        backoff."""
        var result = Next(NextKind.AGAIN)
        result.step = step
        result.after_secs = after_secs
        return result^

    @staticmethod
    def rollback(then: Verdict) -> Next:
        """Run `rollback`; when it succeeds, report `then`."""
        var result = Next(NextKind.ROLLBACK)
        result.verdict = then.copy()
        return result^

    @staticmethod
    def report(verdict: Verdict) -> Next:
        """Run nothing more and report `verdict`."""
        var result = Next(NextKind.REPORT)
        result.verdict = verdict.copy()
        return result^

    def __eq__(self, other: Self) -> Bool:
        return (
            self.kind == other.kind
            and self.step == other.step
            and _same_secs(self.after_secs, other.after_secs)
            and self.verdict == other.verdict
        )

    def write_to(self, mut writer: Some[Writer]):
        if self.kind == NextKind.RUN:
            writer.write("Run(", _step_debug(self.step), ")")
        elif self.kind == NextKind.AGAIN:
            writer.write(
                "Again { step: ",
                _step_debug(self.step),
                ", after_secs: ",
                _secs_debug(self.after_secs),
                " }",
            )
        elif self.kind == NextKind.ROLLBACK:
            writer.write("Rollback { then: ", self.verdict, " }")
        else:
            writer.write("Report(", self.verdict, ")")


struct Context(Copyable, Equatable, Movable, Writable):
    """What the updater knows besides the step and how it ended."""

    var committed: Bool
    """A step reported `reversible: false` (see `observe`)."""
    var promotion_pending: Bool
    """The last `verify` reported `promotion_pending`."""
    var then: Optional[Verdict]
    """What to report when the running `rollback` succeeds; set from the
    `ROLLBACK` of `Next`."""
    var verify_deadline_passed: Bool
    """`verify` has been deferred past `verify_deadline_secs`."""
    var retries_left: Bool
    """The step that just ran may be run again: `rollback` within its bound,
    `cleanup` within `cleanup_retries`."""

    def __init__(out self):
        """Nothing committed, nothing pending, no verdict, no deadline, no
        retry left."""
        self.committed = False
        self.promotion_pending = False
        self.then = None
        self.verify_deadline_passed = False
        self.retries_left = False

    def observe(mut self, step: Step, report: StepReport):
        """Records what a finished step told: the commit, and `verify`'s
        pending promotion."""
        if not report.reversible:
            self.committed = True
        if step == Step.VERIFY:
            self.promotion_pending = report.promotion_pending

    def __eq__(self, other: Self) -> Bool:
        var same_then = False
        if self.then:
            same_then = Bool(other.then) and self.then.value() == other.then.value()
        else:
            same_then = not other.then
        return (
            self.committed == other.committed
            and self.promotion_pending == other.promotion_pending
            and same_then
            and self.verify_deadline_passed == other.verify_deadline_passed
            and self.retries_left == other.retries_left
        )

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            "Context { committed: ",
            self.committed,
            ", promotion_pending: ",
            self.promotion_pending,
            ", verify_deadline_passed: ",
            self.verify_deadline_passed,
            ", retries_left: ",
            self.retries_left,
            " }",
        )


def next(
    step: Step, outcome: Outcome, report: StepReport, ctx: Context
) -> Next:
    """The updater's next move after `step` ended as `outcome` with `report`
    (the hook's last line, `StepReport()` when it wrote none). The arms are
    those of the Rust function, in order."""
    var committed = ctx.committed or not report.reversible
    var class_ = report.class_
    var after_secs = report.retry_after_secs
    var before_or_after = Phase.BEFORE_COMMIT
    var gate = Phase.GATE_RELEASE
    if committed:
        before_or_after = Phase.AFTER_COMMIT
        gate = Phase.AFTER_COMMIT
    elif class_ == Class.ENVIRONMENT:
        gate = Phase.GATE_ENVIRONMENT

    if outcome == Outcome.HALT:
        return Next.report(Verdict.halt())

    if step == Step.PREPARE:
        if outcome == Outcome.SUCCESS:
            return Next.run(Step.CUTOVER)
        if outcome == Outcome.FAILURE:
            return Next.rollback(Verdict.failed(before_or_after, class_))
        return Next.rollback(Verdict.deferred(after_secs))

    if step == Step.CUTOVER:
        if outcome == Outcome.SUCCESS:
            return Next.run(Step.VERIFY)
        if outcome == Outcome.FAILURE:
            return Next.rollback(Verdict.failed(before_or_after, class_))
        # A deferral is only valid before anything irreversible: after it, a
        # failure.
        if committed:
            return Next.rollback(Verdict.failed(before_or_after, class_))
        return Next.rollback(Verdict.deferred(after_secs))

    if step == Step.VERIFY:
        if outcome == Outcome.SUCCESS:
            return Next.run(Step.CLEANUP)
        if outcome == Outcome.FAILURE:
            return Next.rollback(Verdict.failed(gate, class_))
        if ctx.verify_deadline_passed:
            return Next.rollback(Verdict.failed(gate, class_))
        return Next.again(Step.VERIFY, after_secs)

    if step == Step.ROLLBACK:
        if outcome == Outcome.SUCCESS:
            if ctx.then:
                return Next.report(ctx.then.value())
            return Next.report(Verdict.failed(before_or_after, class_))
        if outcome == Outcome.DEFERRED and ctx.retries_left:
            return Next.again(Step.ROLLBACK, after_secs)
        # A rollback that fails after the commit and says it cannot give it
        # back is a failure to page for; one that says nothing, or says it
        # can, leaves a host nothing repairs.
        if not report.reversible:
            return Next.report(Verdict.failed(Phase.AFTER_COMMIT, class_))
        # A rollback that waited out its window for the host's package
        # manager, nothing committed, leaves a host a later order repairs:
        # deferred, never a halt of the service.
        if (
            outcome == Outcome.DEFERRED
            and not committed
            and _is_busy(report.reason)
        ):
            return Next.report(Verdict.deferred(after_secs))
        return Next.report(Verdict.halt())

    if step == Step.CLEANUP:
        if outcome == Outcome.SUCCESS:
            return Next.report(Verdict.succeeded(ctx.promotion_pending))
        # A cleanup that fails and states `reversible: true` committed
        # nothing: roll back, and the host's result is the rollback's:
        # Failed(before_commit) with the cleanup's class. One that states
        # false, or leaves the field out (an old hook), keeps the path below.
        if (
            outcome == Outcome.FAILURE
            and report.reversible_stated
            and not committed
        ):
            return Next.rollback(Verdict.failed(before_or_after, class_))
        if ctx.retries_left:
            return Next.again(Step.CLEANUP, after_secs)
        return Next.report(Verdict.failed(Phase.AFTER_COMMIT, class_))

    # `uninstall`, `drain` and `resume` run alone: their own verdict.
    if outcome == Outcome.SUCCESS:
        return Next.report(Verdict.succeeded(False))
    if outcome == Outcome.FAILURE:
        return Next.report(Verdict.failed(Phase.BEFORE_COMMIT, class_))
    return Next.report(Verdict.deferred(after_secs))


# --- helpers -----------------------------------------------------------------


def _is_busy(reason: Optional[String]) -> Bool:
    """Whether the reason is `package_manager_busy`."""
    if reason:
        return reason.value() == REASON_PACKAGE_MANAGER_BUSY
    return False


def _same_secs(a: Optional[UInt64], b: Optional[UInt64]) -> Bool:
    if a:
        return Bool(b) and a.value() == b.value()
    return not b


def _secs_debug(secs: Optional[UInt64]) -> String:
    """`Some(30)` or `None`, as Rust's `Debug` writes an `Option<u64>`."""
    if secs:
        return "Some(" + String(secs.value()) + ")"
    return "None"


def _phase_debug(phase: Phase) -> String:
    if phase == Phase.BEFORE_COMMIT:
        return "BeforeCommit"
    if phase == Phase.GATE_RELEASE:
        return "GateRelease"
    if phase == Phase.GATE_ENVIRONMENT:
        return "GateEnvironment"
    if phase == Phase.AFTER_COMMIT:
        return "AfterCommit"
    return "Halt"


def _class_debug(class_: Class) -> String:
    if class_ == Class.RELEASE:
        return "Release"
    return "Environment"


def _step_debug(step: Step) -> String:
    if step == Step.PREPARE:
        return "Prepare"
    if step == Step.CUTOVER:
        return "Cutover"
    if step == Step.VERIFY:
        return "Verify"
    if step == Step.ROLLBACK:
        return "Rollback"
    if step == Step.CLEANUP:
        return "Cleanup"
    if step == Step.UNINSTALL:
        return "Uninstall"
    if step == Step.DRAIN:
        return "Drain"
    return "Resume"
