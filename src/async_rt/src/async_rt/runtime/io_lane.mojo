# =============================================================================
# runtime/io_lane.mojo -- blocking work on the fixed I/O lane, with its result
# =============================================================================
#
# The I/O lane is the runtime's: `PerCoreAsyncRuntime.attach_io_workers(n)`
# makes exactly `n` I/O threads before `start()`, each with one bounded queue
# of `TASK_QUEUE_CAPACITY` (1024) tasks. Nothing adds a thread afterwards and
# no queue grows, so the lane's size is the configured count for the life of
# the runtime.
#
# `LocalDispatcher.post_to_io_lane` posts work and forgets it. This module adds
# the call a caller that needs the answer uses: `submit_blocking` hands the
# lane one `IoWork` and returns at once with one of three answers:
#
#   IO_SUBMIT_OK       the lane took the work; the `IoTicket` waits for it and
#                      hands it back as `run` left it (or raises what `run`
#                      raised).
#   IO_SUBMIT_FULL     every I/O worker's queue is full: back-pressure. The
#                      work is handed back unchanged; the caller waits and
#                      submits it again, or refuses its own request.
#   IO_SUBMIT_NO_LANE  the runtime has no I/O worker. The work is handed back.
#
# A full queue never starts a thread and never drops the work.
#
# The work and its result travel in one cell shared by the caller's ticket and
# the queued task (`ArcPointer[_IoCell[W]]`). The task the queue holds owns
# only a reference to the cell, so when the lane refuses it the work is still
# in the cell and goes back to the caller. The cell's state word is published
# with a store after the work is put back, and the ticket reads the work only
# after it sees that store.
#
# What may be submitted is what `post_to_io_lane` documents: work that owns
# everything it touches and blocks in a system call (`pread`, `fdatasync`,
# `rename`, a directory scan), never work that polls.
# =============================================================================

from std.memory import ArcPointer

from atomic_alias import AtomicI32

from async_rt.ops.waker_sink import WakerSink
from async_rt.runtime.local_dispatcher import LocalDispatcher
from async_rt.runtime.shared_erasure import ErasableWork, STEP_DONE
from async_rt.runtime.wake_primitives import wait_on_address, wake_all_by_address


comptime IO_SUBMIT_OK: UInt8 = 0
"""The lane took the work."""
comptime IO_SUBMIT_FULL: UInt8 = 1
"""Every I/O worker's queue is full; the work is handed back."""
comptime IO_SUBMIT_NO_LANE: UInt8 = 2
"""The runtime has no I/O worker; the work is handed back."""

comptime _PENDING: Int32 = 0
comptime _DONE: Int32 = 1
comptime _FAILED: Int32 = 2

# How long a waiting ticket parks before it looks at the state word again. The
# wake after the store is what ends the wait; the bound only keeps a lost wake
# from costing more than a millisecond (the convention of
# `wake_primitives.wait_on_address`'s callers).
comptime _RECHECK_NS: Int64 = 1_000_000


trait IoWork(Movable, Deinitable):
    """Blocking work for the I/O lane. `run` makes the blocking calls and
    keeps what they return in the work itself; the caller gets the work back
    from `IoTicket.wait`. What `run` raises is raised by `wait`."""

    def run(mut self) raises:
        ...


struct _IoCell[W: IoWork](Movable):
    """The work, and what became of it, shared by the ticket and the queued
    task."""

    var state: AtomicI32
    var work: Optional[Self.W]
    var error: String

    def __init__(out self, var work: Self.W):
        self.state = AtomicI32(_PENDING)
        self.work = Optional[Self.W](work^)
        self.error = String()


struct _IoJob[W: IoWork](ErasableWork):
    """What the I/O worker's queue holds: a reference to the cell."""

    var _cell: ArcPointer[_IoCell[Self.W]]

    def __init__(out self, cell: ArcPointer[_IoCell[Self.W]]):
        self._cell = ArcPointer[_IoCell[Self.W]](copy=cell)

    def run(mut self) raises -> None:
        var work = self._cell[].work.take()
        var failure = String()
        var failed = False
        try:
            work.run()
        except e:
            failed = True
            failure = String(e)
        if failed:
            self._cell[].error = failure^
            _ = work^
            self._cell[].state.store(_FAILED)
        else:
            self._cell[].work = Optional[Self.W](work^)
            self._cell[].state.store(_DONE)
        _ = wake_all_by_address(self._cell[].state)

    def step(mut self) raises -> Int:
        self.run()
        return STEP_DONE


struct IoTicket[W: IoWork](Movable):
    """The claim on one piece of work the lane took."""

    var _cell: ArcPointer[_IoCell[Self.W]]

    def __init__(out self, var cell: ArcPointer[_IoCell[Self.W]]):
        self._cell = cell^

    def is_done(self) -> Bool:
        """True once the work ran, whether `run` returned or raised."""
        return self._cell[].state.load() != _PENDING

    def wait(var self) raises -> Self.W:
        """Parks the calling thread until the work ran, then hands it back as
        `run` left it. Raises what `run` raised."""
        while self._cell[].state.load() == _PENDING:
            _ = wait_on_address(
                self._cell[].state, expected=_PENDING, timeout_ns=_RECHECK_NS
            )
        if self._cell[].state.load() == _FAILED:
            raise Error(self._cell[].error)
        return self._cell[].work.take()


struct IoSubmission[W: IoWork](Movable):
    """The answer to one `submit_blocking`: `status` is `IO_SUBMIT_OK` with a
    ticket, or `IO_SUBMIT_FULL` / `IO_SUBMIT_NO_LANE` with the work handed
    back."""

    var status: UInt8
    var _ticket: Optional[IoTicket[Self.W]]
    var _work: Optional[Self.W]

    def __init__(out self, var ticket: IoTicket[Self.W]):
        self.status = IO_SUBMIT_OK
        self._ticket = Optional[IoTicket[Self.W]](ticket^)
        self._work = Optional[Self.W]()

    def __init__(out self, status: UInt8, var work: Self.W):
        self.status = status
        self._ticket = Optional[IoTicket[Self.W]]()
        self._work = Optional[Self.W](work^)

    def accepted(self) -> Bool:
        """True when the lane took the work."""
        return self.status == IO_SUBMIT_OK

    def take_ticket(mut self) raises -> IoTicket[Self.W]:
        """The ticket of accepted work. Raises when the lane did not take
        it, naming why."""
        if not self._ticket:
            raise Error(
                "IoSubmission.take_ticket: the lane did not accept the work ("
                + _status_word(self.status)
                + ")"
            )
        return self._ticket.take()

    def take_work(mut self) raises -> Self.W:
        """The work the lane handed back. Raises when the lane took it."""
        if not self._work:
            raise Error(
                "IoSubmission.take_work: the lane accepted the work; wait on"
                " its ticket"
            )
        return self._work.take()


def _status_word(status: UInt8) -> String:
    if status == IO_SUBMIT_FULL:
        return "full"
    return "no lane"


def submit_blocking[
    S: WakerSink & Movable & Deinitable, W: IoWork
](mut dispatcher: LocalDispatcher[S], var work: W) -> IoSubmission[W]:
    """Hands `work` to the I/O lane of `dispatcher`'s runtime and returns at
    once: a ticket for it, or the work back with "full" (every I/O queue is
    full) or "no lane" (the runtime has no I/O worker).

    The lane is round-robin over the I/O workers, as `post_to_io_lane`, which
    this call posts through; the worker is woken after the post."""
    if not dispatcher.io_lane_active():
        return IoSubmission[W](IO_SUBMIT_NO_LANE, work^)
    var cell = ArcPointer[_IoCell[W]](_IoCell[W](work^))
    if dispatcher.post_to_io_lane[_IoJob[W]](_IoJob[W](cell)):
        return IoSubmission[W](IoTicket[W](cell^))
    # Refused: the job was dropped without running, so the work is still in
    # the cell.
    return IoSubmission[W](IO_SUBMIT_FULL, cell[].work.take())
