# =============================================================================
# runtime/fixed_lane.mojo -- a named lane of fixed threads, a deadline per call
# =============================================================================
#
# A `FixedLane[W]` is a named pool of a fixed number of threads with one
# bounded queue, for blocking work (`IoWork`) that may wait on a disk, a
# process or a file system. A program makes one lane per kind of call, so a
# call that hangs in one lane never delays the calls of another. jobscheduler's
# agent makes four: `js-create`, `js-remove` and `js-paths` of 4 threads and
# `js-lookups` of 80.
#
# FIXED. The lane starts its threads when it is made and makes none after:
# `thread_count()` is the number it was given for as long as the lane lives.
# A call that hangs holds its thread, and the lane does not replace it. The
# queue is the bounded multi-producer queue `channel.mpsc`, of the capacity
# given (a power of two); a call that finds it full is refused, its work
# handed back (`LANE_SUBMIT_FULL`), and never starts a thread.
#
# ORDER. Calls wait for a thread in the order they were asked. An idle thread
# waits on the lane's `Condvar` (package `sync`); a call queued gives it, and
# a thread that takes a call gives it again, so a second queued call finds a
# second idle thread instead of waiting for the first to finish.
#
# DEADLINE. Each call carries a deadline on the caller's own clock, given at
# `submit`. `LaneCall.poll(now_ns)` answers at once: `LANE_ANSWERED` (the work
# ran), `LANE_FAILED` (its `run` raised), `LANE_LATE` (it has not answered and
# `now_ns` has reached the deadline, whether or not a thread ever took it) or
# `LANE_WAITING`. `LaneCall.wait(clock)` waits for the answer until `clock`
# reaches the deadline. An answer that comes after the deadline is still
# handed over to a later poll: "late" says the caller stopped waiting, not
# that the work was cancelled.
#
# DROP. A dropped lane closes its queue. Its threads run the calls already
# queued, then end; a thread inside a call that never returns stays there.
# The lane does not wait for its threads, so a stuck call never keeps the
# lane's owner from ending.
# =============================================================================

from std.memory import ArcPointer

from atomic_alias import AtomicI32, AtomicI64
from clock import Clock, MonotonicClock
from sync import Condvar, SpinMutex

from async_rt.channel.mpsc import MpscReceiver, MpscSender, channel
from async_rt.channel.spsc import TRY_RECV_CLOSED, TRY_RECV_OK, TRY_SEND_OK
from async_rt.runtime.io_lane import IoWork
from async_rt.runtime.named_thread import NamedThread, ThreadBody


comptime LANE_SUBMIT_OK: UInt8 = 0
"""The lane queued the call."""
comptime LANE_SUBMIT_FULL: UInt8 = 1
"""The lane's queue is full; the work is handed back."""

comptime LANE_WAITING: UInt8 = 0
"""The call has not answered and its deadline has not come."""
comptime LANE_ANSWERED: UInt8 = 1
"""The work ran; `take_work` hands it back."""
comptime LANE_LATE: UInt8 = 2
"""The call has not answered by its deadline."""
comptime LANE_FAILED: UInt8 = 3
"""The work's `run` raised; `take_work` raises its error."""

comptime _PENDING: Int32 = 0
comptime _DONE: Int32 = 1
comptime _FAILED: Int32 = 2


struct _LaneCell[W: IoWork](Movable):
    """One call: its work, and what became of it, shared by the caller's
    `LaneCall` and the queue. `state` is stored after `work` and `error` are
    written, and read before them."""

    var state: AtomicI32
    var work: Optional[Self.W]
    var error: String
    var done: Condvar  # given once, after `state` is stored

    def __init__(out self, var work: Self.W):
        self.state = AtomicI32(_PENDING)
        self.work = Optional[Self.W](work^)
        self.error = String()
        self.done = Condvar()


struct _LaneShared[W: IoWork](Movable):
    """What the lane and its threads share."""

    var name: String
    var receiver: MpscReceiver[ArcPointer[_LaneCell[Self.W]]]
    var take_lock: SpinMutex  # held while a thread takes from `receiver`
    var ready: Condvar  # given when a call is queued or the lane closes
    var live: AtomicI64  # threads started and not yet ended
    var started: Condvar  # given by each thread once it counted itself

    def __init__(
        out self,
        name: String,
        var receiver: MpscReceiver[ArcPointer[_LaneCell[Self.W]]],
    ):
        self.name = name.copy()
        self.receiver = receiver^
        self.take_lock = SpinMutex()
        self.ready = Condvar()
        self.live = AtomicI64(Int64(0))
        self.started = Condvar()


def _answer[W: IoWork](cell: ArcPointer[_LaneCell[W]]):
    """Runs the call's work on this thread and publishes what became of it."""
    var work = cell[].work.take()
    var failed = False
    var failure = String()
    try:
        work.run()
    except e:
        failed = True
        failure = String(e)
    if failed:
        cell[].error = failure^
        _ = work^
        cell[].state.store(_FAILED)
    else:
        cell[].work = Optional[W](work^)
        cell[].state.store(_DONE)
    cell[].done.notify()


struct _LaneThread[W: IoWork](ThreadBody):
    """What each thread of the lane runs: take the next call and answer it,
    waiting while the queue is empty, until the lane is dropped and its queue
    is run out."""

    var shared: ArcPointer[_LaneShared[Self.W]]

    def __init__(out self, shared: ArcPointer[_LaneShared[Self.W]]):
        self.shared = shared

    def run(mut self) raises:
        _ = self.shared[].live.fetch_add(Int64(1))
        self.shared[].started.notify()
        var clock = MonotonicClock()
        while True:
            self.shared[].take_lock.lock()
            var got = self.shared[].receiver.try_recv()
            if got.status == TRY_RECV_CLOSED:
                # `try_recv` reads the slot before the closed word, so a call
                # queued just before the close can be in the ring when it
                # answers "closed". The close is stored after every submit of
                # the lane, so a second look, made after "closed" was seen,
                # finds any call still queued.
                got = self.shared[].receiver.try_recv()
            self.shared[].take_lock.unlock()
            if got.status == TRY_RECV_OK:
                # Another call may be queued behind this one: wake the next
                # idle thread for it.
                self.shared[].ready.notify()
                _answer[Self.W](got.take_value())
            elif got.status == TRY_RECV_CLOSED:
                # The lane is gone and its queue is run out: pass the close on
                # to the next idle thread and end.
                self.shared[].ready.notify()
                _ = self.shared[].live.fetch_sub(Int64(1))
                return
            else:
                _ = self.shared[].ready.wait_until(clock, UInt64.MAX)


struct LaneCall[W: IoWork](Movable):
    """The caller's claim on one call the lane queued, with its deadline on
    the caller's clock."""

    var _lane: String
    var _cell: ArcPointer[_LaneCell[Self.W]]
    var _deadline_ns: UInt64

    def __init__(
        out self,
        lane: String,
        var cell: ArcPointer[_LaneCell[Self.W]],
        deadline_ns: UInt64,
    ):
        self._lane = lane.copy()
        self._cell = cell^
        self._deadline_ns = deadline_ns

    def deadline_ns(self) -> UInt64:
        """The deadline given at `submit`, on the caller's clock."""
        return self._deadline_ns

    def poll(self, now_ns: UInt64) -> UInt8:
        """How the call stands at `now_ns` of the caller's clock:
        `LANE_ANSWERED` or `LANE_FAILED` once the work ran, whatever the
        time; else `LANE_LATE` from the deadline on, `LANE_WAITING` before."""
        var state = self._cell[].state.load()
        if state == _DONE:
            return LANE_ANSWERED
        if state == _FAILED:
            return LANE_FAILED
        if now_ns >= self._deadline_ns:
            return LANE_LATE
        return LANE_WAITING

    def wait[C: Clock](mut self, clock: C) -> UInt8:
        """Waits until the work ran or `clock` reaches the deadline, then
        answers as `poll` does at `clock`'s reading: never `LANE_WAITING`.
        The machine's time passing does not end the wait by itself: only a
        reading of `clock` does."""
        while self._cell[].state.load() == _PENDING:
            if not self._cell[].done.wait_until(clock, self._deadline_ns):
                break
        return self.poll(clock.now_ns())

    def take_work(mut self) raises -> Self.W:
        """The work as its `run` left it, once. Raises, naming the lane,
        what `run` raised, or when the call has not answered or its work was
        already taken."""
        var state = self._cell[].state.load()
        if state == _PENDING:
            raise Error("FixedLane " + self._lane + ": the call has not answered")
        if state == _FAILED:
            raise Error("FixedLane " + self._lane + ": " + self._cell[].error)
        if not self._cell[].work:
            raise Error(
                "FixedLane " + self._lane + ": the work was already taken"
            )
        return self._cell[].work.take()


struct LaneSubmission[W: IoWork](Movable):
    """The answer to one `submit`: `status` is `LANE_SUBMIT_OK` with a call,
    or `LANE_SUBMIT_FULL` with the work handed back unchanged."""

    var status: UInt8
    var _lane: String
    var _call: Optional[LaneCall[Self.W]]
    var _work: Optional[Self.W]

    def __init__(out self, lane: String, *, var call: LaneCall[Self.W]):
        self.status = LANE_SUBMIT_OK
        self._lane = lane.copy()
        self._call = Optional[LaneCall[Self.W]](call^)
        self._work = Optional[Self.W]()

    def __init__(out self, lane: String, *, var refused: Self.W):
        self.status = LANE_SUBMIT_FULL
        self._lane = lane.copy()
        self._call = Optional[LaneCall[Self.W]]()
        self._work = Optional[Self.W](refused^)

    def accepted(self) -> Bool:
        """True when the lane queued the call."""
        return self.status == LANE_SUBMIT_OK

    def take_call(mut self) raises -> LaneCall[Self.W]:
        """The call the lane queued. Raises when the queue was full."""
        if not self._call:
            raise Error(
                "FixedLane "
                + self._lane
                + ": the queue was full; take the work back"
            )
        return self._call.take()

    def take_work(mut self) raises -> Self.W:
        """The work the lane handed back. Raises when the lane queued it."""
        if not self._work:
            raise Error(
                "FixedLane "
                + self._lane
                + ": the lane queued the work; wait on its call"
            )
        return self._work.take()


struct FixedLane[W: IoWork](Movable, Deinitable):
    """A named lane of a fixed number of threads with one bounded queue.

    Made with its name, its thread count and its queue capacity (a power of
    two); every thread carries the lane's name. `submit` queues a call with a
    deadline on the caller's clock and returns at once.
    """

    var _shared: ArcPointer[_LaneShared[Self.W]]
    var _sender: MpscSender[ArcPointer[_LaneCell[Self.W]]]

    def __init__(
        out self, name: String, threads: Int, queue_capacity: Int
    ) raises:
        """Starts the lane's `threads` threads, each named `name`, and
        returns once every one of them runs. Raises, naming the lane, for
        fewer than one thread, a `queue_capacity` that is not a power of
        two, or a name longer than a thread's (`THREAD_NAME_MAX_BYTES`)."""
        if threads < 1:
            raise Error(
                "FixedLane "
                + name
                + ": threads must be at least 1, got "
                + String(threads)
            )
        if queue_capacity < 1 or (queue_capacity & (queue_capacity - 1)) != 0:
            raise Error(
                "FixedLane "
                + name
                + ": queue_capacity must be a power of 2, got "
                + String(queue_capacity)
            )
        var pair = channel[ArcPointer[_LaneCell[Self.W]]](UInt(queue_capacity))
        var sender = pair.take_sender()
        var shared = ArcPointer(
            _LaneShared[Self.W](name, pair.take_receiver())
        )
        var refused = String()
        try:
            for _ in range(threads):
                # Each handle is dropped at once, which detaches its thread:
                # the lane never joins one (see DROP above).
                _ = NamedThread[_LaneThread[Self.W]](
                    name, _LaneThread[Self.W](shared)
                )
        except e:
            refused = String(e)
        if refused.byte_length() > 0:
            # The threads that did start end once they find the queue closed.
            sender.close()
            shared[].ready.notify()
            raise Error(refused)
        var clock = MonotonicClock()
        while shared[].live.load() < Int64(threads):
            _ = shared[].started.wait_until(clock, UInt64.MAX)
        self._shared = shared^
        self._sender = sender^

    def __del__(deinit self):
        """Closes the queue: the threads run the calls already queued, then
        end. Nothing waits for them."""
        self._sender.close()
        self._shared[].ready.notify()

    def name(self) -> String:
        """The lane's name, which each of its threads carries."""
        return self._shared[].name.copy()

    def thread_count(self) -> Int:
        """The lane's threads: started and not ended. The number it was made
        with, for as long as the lane lives."""
        return Int(self._shared[].live.load())

    def submit(
        mut self, var work: Self.W, deadline_ns: UInt64
    ) -> LaneSubmission[Self.W]:
        """Queues `work` for the next free thread, with `deadline_ns` on the
        caller's clock, and returns at once: the call, or the work handed
        back unchanged when the queue is full."""
        var cell = ArcPointer(_LaneCell[Self.W](work^))
        var sent = self._sender.try_send_back(
            ArcPointer[_LaneCell[Self.W]](copy=cell)
        )
        if sent.status != TRY_SEND_OK:
            # Full: the queue did not take the call, so its work is still in
            # the cell, which no thread reaches.
            return LaneSubmission[Self.W](
                self.name(), refused=cell[].work.take()
            )
        self._shared[].ready.notify()
        return LaneSubmission[Self.W](
            self.name(),
            call=LaneCall[Self.W](self.name(), cell^, deadline_ns),
        )
