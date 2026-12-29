# =============================================================================
# hostkeeper_hook/conformance/violation.mojo -- why a hook was refused.
# =============================================================================
#
# One `ViolationKind` for each variant of the Rust enum `Violation`, in the
# order of its definition, and the fields the variants carry. A field a kind
# does not carry holds its default and is not written. Which kinds carry what:
#
#   IO                           io
#   DIED_BY_SIGNAL               step
#   UNKNOWN_EXIT                 step, code, stderr
#   LINE                         step, line_error, stderr
#   DEFERRED_WITHOUT_RETRY_AFTER step
#   WROTE_OUTSIDE                step, changes
#   UNEXPECTED_OUTCOME           step, wanted, got
#   RERUN_OUTCOME_CHANGED        step, first, second
#   NOT_IDEMPOTENT               step, changes
#   ROLLBACK_CLAIMS_REVERSIBLE   changes
#   RESIDUE_LEFT                 step, changes (what is left)
#   CLEANUP_COMMITTED            changes
#   NO_KILL_POINTS               -
#   KILL_POINT_VANISHED          step, kill_at
#   CRASH_RESUME_DIVERGES        step, kill_at, changes
#   DEFERRED_LEFT_STATE          changes
#   STEP_WITHOUT_KILL_POINTS     step
#   RERUN_REVERSIBLE_CHANGED     step, first_reversible, second_reversible
#   RERUN_REASON_CHANGED         step, first_reason, second_reason
#   DECLINED_ROLLBACK_CHANGED    changes
#   REFUSED_UPDATER_KEY          step, got (the outcome)
#   RAN_WHILE_LOCKED             step, got (the outcome), changes
#   RESUME_WITHOUT_DRAIN_CHANGED changes
#   RESUME_LEFT_DRAINED          changes
#   DRAIN_MISSED_DEADLINE        -
#   DRAIN_CUT_WORK               changes
#   DEFERRED_DRAIN_NOT_RESUMED   changes
#
# `write_to` gives the texts of the Rust `Display`: a step as its word, a list
# of texts and an outcome as Rust's `{:?}` writes them (`["a", "b"]`,
# `Success`, `Some("x")`, `None`).
# =============================================================================

from hostkeeper_hook.line import LineError
from hostkeeper_hook.outcome import Outcome
from hostkeeper_hook.step import Step, _debug_quoted


@fieldwise_init
struct ViolationKind(Equatable, ImplicitlyCopyable, Writable):
    """Which way a hook was refused."""

    var _value: Int

    comptime IO = ViolationKind(0)
    comptime DIED_BY_SIGNAL = ViolationKind(1)
    comptime UNKNOWN_EXIT = ViolationKind(2)
    comptime LINE = ViolationKind(3)
    comptime DEFERRED_WITHOUT_RETRY_AFTER = ViolationKind(4)
    comptime WROTE_OUTSIDE = ViolationKind(5)
    comptime UNEXPECTED_OUTCOME = ViolationKind(6)
    comptime RERUN_OUTCOME_CHANGED = ViolationKind(7)
    comptime NOT_IDEMPOTENT = ViolationKind(8)
    comptime ROLLBACK_CLAIMS_REVERSIBLE = ViolationKind(9)
    comptime RESIDUE_LEFT = ViolationKind(10)
    comptime CLEANUP_COMMITTED = ViolationKind(11)
    comptime NO_KILL_POINTS = ViolationKind(12)
    comptime KILL_POINT_VANISHED = ViolationKind(13)
    comptime CRASH_RESUME_DIVERGES = ViolationKind(14)
    comptime DEFERRED_LEFT_STATE = ViolationKind(15)
    comptime STEP_WITHOUT_KILL_POINTS = ViolationKind(16)
    comptime RERUN_REVERSIBLE_CHANGED = ViolationKind(17)
    comptime RERUN_REASON_CHANGED = ViolationKind(18)
    comptime DECLINED_ROLLBACK_CHANGED = ViolationKind(19)
    comptime REFUSED_UPDATER_KEY = ViolationKind(20)
    comptime RAN_WHILE_LOCKED = ViolationKind(21)
    comptime RESUME_WITHOUT_DRAIN_CHANGED = ViolationKind(22)
    comptime RESUME_LEFT_DRAINED = ViolationKind(23)
    comptime DRAIN_MISSED_DEADLINE = ViolationKind(24)
    comptime DRAIN_CUT_WORK = ViolationKind(25)
    comptime DEFERRED_DRAIN_NOT_RESUMED = ViolationKind(26)

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self._value)


def _outcome_debug(outcome: Outcome) -> String:
    """The outcome as Rust's `{:?}` writes the variant."""
    if outcome == Outcome.SUCCESS:
        return "Success"
    if outcome == Outcome.FAILURE:
        return "Failure"
    if outcome == Outcome.DEFERRED:
        return "Deferred"
    return "Halt"


def _debug_list(items: List[String]) -> String:
    """A list of texts as Rust's `{:?}` writes a `Vec<String>`."""
    var out = String("[")
    for i in range(len(items)):
        if i > 0:
            out += ", "
        out += _debug_quoted(items[i])
    out += "]"
    return out^


def _debug_option(item: Optional[String]) -> String:
    if item:
        return "Some(" + _debug_quoted(item.value()) + ")"
    return "None"


struct Violation(Copyable, Movable, Writable):
    """Why a hook was refused: the kind and the fields it carries."""

    var kind: ViolationKind
    var step: Step
    var code: Int
    var stderr: String
    var line_error: Optional[LineError]
    var changes: List[String]
    var wanted: Outcome
    var got: Outcome
    var first: Outcome
    var second: Outcome
    var kill_at: Int
    var first_reversible: Bool
    var second_reversible: Bool
    var first_reason: Optional[String]
    var second_reason: Optional[String]
    var io: String

    def __init__(out self, kind: ViolationKind):
        self.kind = kind
        self.step = Step.PREPARE
        self.code = 0
        self.stderr = String()
        self.line_error = None
        self.changes = List[String]()
        self.wanted = Outcome.SUCCESS
        self.got = Outcome.SUCCESS
        self.first = Outcome.SUCCESS
        self.second = Outcome.SUCCESS
        self.kill_at = 0
        self.first_reversible = False
        self.second_reversible = False
        self.first_reason = None
        self.second_reason = None
        self.io = String()

    @staticmethod
    def io_error(var text: String) -> Violation:
        """The harness could not do a thing with a file or a program."""
        var v = Violation(ViolationKind.IO)
        v.io = text^
        return v^

    @staticmethod
    def died_by_signal(step: Step) -> Violation:
        var v = Violation(ViolationKind.DIED_BY_SIGNAL)
        v.step = step
        return v^

    @staticmethod
    def unknown_exit(step: Step, code: Int, var stderr: String) -> Violation:
        var v = Violation(ViolationKind.UNKNOWN_EXIT)
        v.step = step
        v.code = code
        v.stderr = stderr^
        return v^

    @staticmethod
    def line(step: Step, var error: LineError, var stderr: String) -> Violation:
        var v = Violation(ViolationKind.LINE)
        v.step = step
        v.line_error = Optional[LineError](error^)
        v.stderr = stderr^
        return v^

    @staticmethod
    def deferred_without_retry_after(step: Step) -> Violation:
        var v = Violation(ViolationKind.DEFERRED_WITHOUT_RETRY_AFTER)
        v.step = step
        return v^

    @staticmethod
    def wrote_outside(step: Step, var changes: List[String]) -> Violation:
        var v = Violation(ViolationKind.WROTE_OUTSIDE)
        v.step = step
        v.changes = changes^
        return v^

    @staticmethod
    def unexpected_outcome(step: Step, wanted: Outcome, got: Outcome) -> Violation:
        var v = Violation(ViolationKind.UNEXPECTED_OUTCOME)
        v.step = step
        v.wanted = wanted
        v.got = got
        return v^

    @staticmethod
    def rerun_outcome_changed(
        step: Step, first: Outcome, second: Outcome
    ) -> Violation:
        var v = Violation(ViolationKind.RERUN_OUTCOME_CHANGED)
        v.step = step
        v.first = first
        v.second = second
        return v^

    @staticmethod
    def not_idempotent(step: Step, var changes: List[String]) -> Violation:
        var v = Violation(ViolationKind.NOT_IDEMPOTENT)
        v.step = step
        v.changes = changes^
        return v^

    @staticmethod
    def rollback_claims_reversible(var changes: List[String]) -> Violation:
        var v = Violation(ViolationKind.ROLLBACK_CLAIMS_REVERSIBLE)
        v.changes = changes^
        return v^

    @staticmethod
    def residue_left(step: Step, var left: List[String]) -> Violation:
        var v = Violation(ViolationKind.RESIDUE_LEFT)
        v.step = step
        v.changes = left^
        return v^

    @staticmethod
    def cleanup_committed(var changes: List[String]) -> Violation:
        var v = Violation(ViolationKind.CLEANUP_COMMITTED)
        v.changes = changes^
        return v^

    @staticmethod
    def no_kill_points() -> Violation:
        return Violation(ViolationKind.NO_KILL_POINTS)

    @staticmethod
    def kill_point_vanished(step: Step, kill_at: Int) -> Violation:
        var v = Violation(ViolationKind.KILL_POINT_VANISHED)
        v.step = step
        v.kill_at = kill_at
        return v^

    @staticmethod
    def crash_resume_diverges(
        step: Step, kill_at: Int, var changes: List[String]
    ) -> Violation:
        var v = Violation(ViolationKind.CRASH_RESUME_DIVERGES)
        v.step = step
        v.kill_at = kill_at
        v.changes = changes^
        return v^

    @staticmethod
    def deferred_left_state(var changes: List[String]) -> Violation:
        var v = Violation(ViolationKind.DEFERRED_LEFT_STATE)
        v.changes = changes^
        return v^

    @staticmethod
    def step_without_kill_points(step: Step) -> Violation:
        var v = Violation(ViolationKind.STEP_WITHOUT_KILL_POINTS)
        v.step = step
        return v^

    @staticmethod
    def rerun_reversible_changed(step: Step, first: Bool, second: Bool) -> Violation:
        var v = Violation(ViolationKind.RERUN_REVERSIBLE_CHANGED)
        v.step = step
        v.first_reversible = first
        v.second_reversible = second
        return v^

    @staticmethod
    def rerun_reason_changed(
        step: Step, var first: Optional[String], var second: Optional[String]
    ) -> Violation:
        var v = Violation(ViolationKind.RERUN_REASON_CHANGED)
        v.step = step
        v.first_reason = first^
        v.second_reason = second^
        return v^

    @staticmethod
    def declined_rollback_changed(var changes: List[String]) -> Violation:
        var v = Violation(ViolationKind.DECLINED_ROLLBACK_CHANGED)
        v.changes = changes^
        return v^

    @staticmethod
    def refused_updater_key(step: Step, outcome: Outcome) -> Violation:
        var v = Violation(ViolationKind.REFUSED_UPDATER_KEY)
        v.step = step
        v.got = outcome
        return v^

    @staticmethod
    def ran_while_locked(
        step: Step, outcome: Outcome, var changes: List[String]
    ) -> Violation:
        var v = Violation(ViolationKind.RAN_WHILE_LOCKED)
        v.step = step
        v.got = outcome
        v.changes = changes^
        return v^

    @staticmethod
    def resume_without_drain_changed(var changes: List[String]) -> Violation:
        var v = Violation(ViolationKind.RESUME_WITHOUT_DRAIN_CHANGED)
        v.changes = changes^
        return v^

    @staticmethod
    def resume_left_drained(var changes: List[String]) -> Violation:
        var v = Violation(ViolationKind.RESUME_LEFT_DRAINED)
        v.changes = changes^
        return v^

    @staticmethod
    def drain_missed_deadline() -> Violation:
        return Violation(ViolationKind.DRAIN_MISSED_DEADLINE)

    @staticmethod
    def drain_cut_work(var changes: List[String]) -> Violation:
        var v = Violation(ViolationKind.DRAIN_CUT_WORK)
        v.changes = changes^
        return v^

    @staticmethod
    def deferred_drain_not_resumed(var changes: List[String]) -> Violation:
        var v = Violation(ViolationKind.DEFERRED_DRAIN_NOT_RESUMED)
        v.changes = changes^
        return v^

    def write_to(self, mut writer: Some[Writer]):
        var k = self.kind
        if k == ViolationKind.IO:
            writer.write("harness I/O: ", self.io)
        elif k == ViolationKind.DIED_BY_SIGNAL:
            writer.write(self.step, " died of a signal")
        elif k == ViolationKind.UNKNOWN_EXIT:
            writer.write(
                self.step,
                " exited ",
                self.code,
                ", which is none of 0, 1, 75, 76; it said: ",
                self.stderr,
            )
        elif k == ViolationKind.LINE:
            writer.write(self.step, " left no usable last line (")
            if self.line_error:
                writer.write(self.line_error.value())
            writer.write("); it said: ", self.stderr)
        elif k == ViolationKind.DEFERRED_WITHOUT_RETRY_AFTER:
            writer.write(self.step, " exited 75 without retry_after_secs")
        elif k == ViolationKind.WROTE_OUTSIDE:
            writer.write(
                self.step, " wrote outside its record: ", _debug_list(self.changes)
            )
        elif k == ViolationKind.UNEXPECTED_OUTCOME:
            writer.write(
                self.step,
                " ended ",
                _outcome_debug(self.got),
                ", expected ",
                _outcome_debug(self.wanted),
            )
        elif k == ViolationKind.RERUN_OUTCOME_CHANGED:
            writer.write(
                self.step,
                " ended ",
                _outcome_debug(self.first),
                " the first time and ",
                _outcome_debug(self.second),
                " the second",
            )
        elif k == ViolationKind.NOT_IDEMPOTENT:
            writer.write(
                self.step,
                " run twice is not a no-op the second time: ",
                _debug_list(self.changes),
            )
        elif k == ViolationKind.ROLLBACK_CLAIMS_REVERSIBLE:
            writer.write(
                "rollback says it was reversible but the world is not as it was: ",
                _debug_list(self.changes),
            )
        elif k == ViolationKind.RESIDUE_LEFT:
            writer.write(
                self.step,
                " left what only the update needed: ",
                _debug_list(self.changes),
            )
        elif k == ViolationKind.CLEANUP_COMMITTED:
            writer.write(
                "cleanup after a rollback changed the world: ",
                _debug_list(self.changes),
            )
        elif k == ViolationKind.NO_KILL_POINTS:
            writer.write(
                "the fake service reached no kill point: crash-resume cannot be tested"
            )
        elif k == ViolationKind.KILL_POINT_VANISHED:
            writer.write(
                self.step,
                " reached fewer kill points than an uninterrupted run did (point ",
                self.kill_at,
                ")",
            )
        elif k == ViolationKind.CRASH_RESUME_DIVERGES:
            writer.write(
                "stopped in ",
                self.step,
                " at kill point ",
                self.kill_at,
                " (0: after the step) and run again, the world differs from an",
                " uninterrupted run: ",
                _debug_list(self.changes),
            )
        elif k == ViolationKind.DEFERRED_LEFT_STATE:
            writer.write(
                "the update was deferred but the world is not as it was: ",
                _debug_list(self.changes),
            )
        elif k == ViolationKind.STEP_WITHOUT_KILL_POINTS:
            writer.write(
                self.step,
                " changed the world or its record but reached no kill point",
            )
        elif k == ViolationKind.RERUN_REVERSIBLE_CHANGED:
            writer.write(
                self.step,
                " said reversible=",
                "true" if self.first_reversible else "false",
                " the first time and ",
                "true" if self.second_reversible else "false",
                " the second",
            )
        elif k == ViolationKind.RERUN_REASON_CHANGED:
            writer.write(
                self.step,
                " failed with reason ",
                _debug_option(self.first_reason),
                " the first time and ",
                _debug_option(self.second_reason),
                " the second",
            )
        elif k == ViolationKind.DECLINED_ROLLBACK_CHANGED:
            writer.write(
                "rollback declined to roll back a first install but changed things: ",
                _debug_list(self.changes),
            )
        elif k == ViolationKind.REFUSED_UPDATER_KEY:
            writer.write(
                self.step,
                " ended ",
                _outcome_debug(self.got),
                " when the params held an updater.* key it does not know",
            )
        elif k == ViolationKind.RAN_WHILE_LOCKED:
            writer.write(
                self.step,
                " ran while another held the record lock: ",
                _outcome_debug(self.got),
                ", ",
                _debug_list(self.changes),
            )
        elif k == ViolationKind.RESUME_WITHOUT_DRAIN_CHANGED:
            writer.write(
                "resume of a service it did not drain changed the world or its record: ",
                _debug_list(self.changes),
            )
        elif k == ViolationKind.RESUME_LEFT_DRAINED:
            writer.write(
                "resume after drain did not put the world back as it was: ",
                _debug_list(self.changes),
            )
        elif k == ViolationKind.DRAIN_MISSED_DEADLINE:
            writer.write(
                "drain exited 0 with work in flight after its deadline had passed"
            )
        elif k == ViolationKind.DRAIN_CUT_WORK:
            writer.write("drain cut work in flight: ", _debug_list(self.changes))
        else:
            writer.write(
                "drain deferred by its deadline left the service drained: ",
                _debug_list(self.changes),
            )
