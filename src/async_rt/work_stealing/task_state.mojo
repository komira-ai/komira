# =============================================================================
# async_rt.work_stealing.task_state — the task state word
# =============================================================================
# The atomic word in the header of a work-stealing task
# (docs/design/work_stealing_runtime.md, "Tasks and the task state word"). Its
# shape is tokio's `runtime/task/state.rs`: flag bits, and every transition one
# compare-and-swap loop on the word, never two separate stores.
#
#   RUNNING        a thread is in the task's `step` now
#   NOTIFIED       the task is in a queue, or a wake came while it ran
#   COMPLETE       the task finished, failed, or ended cancelled
#   CANCELLED      the next run ends the task without a step
#
# The design's word also holds JOIN_INTEREST and a reference count. Neither
# is in this word: the cell is held by `ArcPointer` shares (`task_cell.mojo`),
# and a reference in the design's sense is one share. The join handle is one
# of them, and the outcome stays in the cell until the last share is dropped,
# so nothing needs a bit to know whether a handle still exists.
#
# Each transition says what its caller must do next (put the task on a queue,
# or not). The two guarantees the runtime rests on follow from the word: a
# task is in at most one queue at a time (only a transition that sets NOTIFIED
# on a task that was neither queued nor running hands out a queue reference),
# and one thread at a time runs its step (only the holder of that reference
# sets RUNNING).
# =============================================================================

from std.memory import OwnedPointer
from std.memory.alloc import unsafe_alloc

from atomic_alias import AtomicU64


comptime STATE_RUNNING: UInt64 = 1
comptime STATE_NOTIFIED: UInt64 = 2
comptime STATE_COMPLETE: UInt64 = 4
comptime STATE_CANCELLED: UInt64 = 8


@fieldwise_init
struct TaskState(Copyable, ImplicitlyCopyable, Movable):
    """One reading of a task's state word.

    On a complete task CANCELLED records that a cancel came, not how the task
    ended: a step that finished while the cancel arrived keeps its result.
    The task's outcome says how it ended."""

    var _bits: UInt64

    def bits(self) -> UInt64:
        """The flag bits, `STATE_*` or-ed together."""
        return self._bits

    def is_running(self) -> Bool:
        return (self._bits & STATE_RUNNING) != 0

    def is_notified(self) -> Bool:
        return (self._bits & STATE_NOTIFIED) != 0

    def is_complete(self) -> Bool:
        return (self._bits & STATE_COMPLETE) != 0

    def is_cancelled(self) -> Bool:
        return (self._bits & STATE_CANCELLED) != 0


# -----------------------------------------------------------------------------
# The transitions as functions of the old word. Each returns the new word; a
# word that does not change means "no transition".
# -----------------------------------------------------------------------------


def _on_wake(cur: UInt64) -> UInt64:
    if (cur & (STATE_NOTIFIED | STATE_COMPLETE)) != 0:
        return cur
    return cur | STATE_NOTIFIED


def _on_cancel(cur: UInt64) -> UInt64:
    if (cur & STATE_COMPLETE) != 0:
        return cur
    return _on_wake(cur | STATE_CANCELLED)


struct TaskStateWord(Movable):
    """The atomic state word of one task.

    `Atomic` is not movable, so the word lives behind an `OwnedPointer`; the
    task cell that holds it is shared through `ArcPointer`, and every thread
    that holds a reference reaches the same word.

    `wake` and `cancel` are for any holder. `start_run`, `to_idle`,
    `to_yield` and `complete` are for the thread that holds the task's queue
    reference and runs it (`Notified.run` in `task_cell.mojo`); each assumes
    the state that reference guarantees and does not check it."""

    var _word: OwnedPointer[AtomicU64]

    def __init__(out self):
        """A new task: no flag set. It is not queued until its first wake."""
        var raw = unsafe_alloc[AtomicU64](1)
        # SAFETY: `raw` is a fresh allocation of one AtomicU64 that only this
        # constructor holds; it is initialised once and handed to the
        # OwnedPointer, which frees it with the word.
        raw[] = AtomicU64(UInt64(0))
        self._word = OwnedPointer[AtomicU64](unsafe_from_raw_pointer=raw)

    def load(self) -> TaskState:
        return TaskState(self._word[].load())

    def _swap(mut self, cur: UInt64, next: UInt64) -> Bool:
        var expected = cur
        return self._word[].compare_exchange(expected, next)

    def wake(mut self) -> Bool:
        """`wake`: an idle task gains NOTIFIED, and the caller must put it on
        a queue (True). A running task gains NOTIFIED, and the thread that
        runs it requeues it after the step (False). A task that is already
        notified, or complete, is left as it is (False)."""
        while True:
            var cur = self._word[].load()
            var next = _on_wake(cur)
            if next == cur:
                return False
            if self._swap(cur, next):
                return (cur & STATE_RUNNING) == 0

    def cancel(mut self) -> Bool:
        """`cancel`: a task that is not complete gains CANCELLED, then is woken
        as by `wake`; True when the caller must put it on a queue. A complete
        task is left as it is (False)."""
        while True:
            var cur = self._word[].load()
            var next = _on_cancel(cur)
            if next == cur:
                return False
            if self._swap(cur, next):
                return (cur & (STATE_RUNNING | STATE_NOTIFIED)) == 0

    def start_run(mut self) -> TaskState:
        """`run`: NOTIFIED becomes RUNNING. Precondition: the caller holds the
        task's queue reference, so NOTIFIED is set and RUNNING is clear.
        Returns the new state; when it is cancelled, the caller completes the
        task without a step."""
        while True:
            var cur = self._word[].load()
            var next = (cur & ~STATE_NOTIFIED) | STATE_RUNNING
            if self._swap(cur, next):
                return TaskState(next)

    def to_idle(mut self) -> Bool:
        """`to_idle`, after a step parked: RUNNING is cleared and NOTIFIED is
        kept. True when NOTIFIED was set (a wake came during the step): the
        run reference becomes a queue reference and the caller requeues the
        task."""
        while True:
            var cur = self._word[].load()
            if self._swap(cur, cur & ~STATE_RUNNING):
                return (cur & STATE_NOTIFIED) != 0

    def to_yield(mut self):
        """`yield`, after a step yielded: RUNNING is cleared and NOTIFIED set;
        the caller puts the task at the back of its queue."""
        while True:
            var cur = self._word[].load()
            if self._swap(cur, (cur & ~STATE_RUNNING) | STATE_NOTIFIED):
                return

    def complete(mut self):
        """`complete`, after a step finished or failed, or a run that found
        the task cancelled: RUNNING is cleared and COMPLETE set."""
        while True:
            var cur = self._word[].load()
            if self._swap(cur, (cur & ~STATE_RUNNING) | STATE_COMPLETE):
                return
