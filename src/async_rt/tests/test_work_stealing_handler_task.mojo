# =============================================================================
# test_work_stealing_handler_task.mojo — ReactorHandle, and SuspendableHandler
# frames as stealable tasks
# =============================================================================
# Step 9 of docs/design/work_stealing_runtime.md, "Order of work". A
# `SuspendableHandler` gets its reactor through `ReactorHandle`, which the
# per-core `Reactor` and the work-stealing runtime's `TaskReactor` both
# conform to, and `HandlerTask[H]` runs the handler as a `StealableTask`.
#
# `test_every_step_on_a_new_thread` is the design's test ("Thread safety in
# Mojo"): the test thread acts as the runtime. It runs each step of a task on
# a thread it starts for that step alone and joins after it, and between
# steps it acts as the driver: it makes the event the task waits for happen
# (it writes the next chunk to the socket, or it advances the timer wheel),
# polls the shared reactor, and wakes the task once the poll hands back the
# task's waiter token. The same task run with every step on the test thread
# gives the result to compare with.
#
# No test reads a clock to assert time. The clock is read only to move the
# timer wheel past a deadline an hour away. A schedule is forced with words
# that a step raises and waits on; a wake that is lost shows as a hang that
# the build's time limit stops.
# =============================================================================

from std.builtin.swap import swap
from std.memory import (
    ArcPointer,
    OwnedPointer,
)
from std.memory.alloc import unsafe_alloc
from std.sys.info import CompilationTarget
from std.testing import (
    assert_equal,
    assert_false,
    assert_not_equal,
    assert_true,
)

from atomic_alias import AtomicI32
from clock.clock import now_ns
from libc.unix_socket import unix_socketpair

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.per_core_reactor import per_core_reactor
from async_rt.reactor.reactor import (
    BACKEND_EPOLL,
    BACKEND_KQUEUE,
    OP_ID_ALLOC_BASE,
    Reactor,
)
from async_rt.reactor.reactor_handle import ReactorHandle
from async_rt.reactor.socket_io import try_io_write
from async_rt.runtime.named_thread import (
    NamedThread,
    ThreadBody,
    current_thread_name,
)
from async_rt.runtime.staged_handler import (
    AsyncOp,
    OP_ERR,
    OP_PENDING,
    OP_READY,
    Renderer,
    Stage,
    StagedHandlerNoop,
)
from async_rt.runtime.suspendable_handler import (
    HandlerStepResult,
    PollPgRead,
    SuspendableHandler,
)
from async_rt.runtime.wake_primitives import (
    cpu_pause,
    wait_on_address,
    wake_all_by_address,
)
from async_rt.work_stealing.handler_task import (
    HandlerTask,
    TaskReactor,
)
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingRuntime,
)
from async_rt.work_stealing.shared_reactor import (
    RegistrationLimitError,
    SharedReactor,
)
from async_rt.work_stealing.task_cell import (
    Notified,
    OUTCOME_CANCELLED,
    OUTCOME_DONE,
    OUTCOME_ERR,
    StealableTask,
    TaskOutcome,
    TaskRef,
)
from async_rt.work_stealing.timers import (
    _advance_timers,
    _driver_turn,
)


# The waiter token the test's tasks carry outside a runtime: any value but 0
# (no waiter) names the task, since only a runtime decodes a token.
comptime _TOKEN: UInt64 = 1

# A timer deadline an hour away, which only an advance of the wheel reaches.
comptime _HOUR_NS: Int64 = 3_600_000_000_000


# -----------------------------------------------------------------------------
# Words a step and the test raise and wait on.
# -----------------------------------------------------------------------------


def _new_word() -> OwnedPointer[AtomicI32]:
    var raw = unsafe_alloc[AtomicI32](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI32 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it. The cell is zeroed through its Int32 storage, as
    # AtomicI32 is not movable.
    raw.unsafe_bitcast[Scalar[DType.int32]]().unsafe_write(Scalar[DType.int32](0))
    return OwnedPointer[AtomicI32](unsafe_from_raw_pointer=raw)


struct _Board(Movable, Deinitable):
    var words: List[OwnedPointer[AtomicI32]]

    def __init__(out self):
        self.words = List[OwnedPointer[AtomicI32]](capacity=4)
        for _ in range(4):
            self.words.append(_new_word())


def _raise(mut board: ArcPointer[_Board], w: Int):
    """Add one to word `w` and wake every thread waiting on it."""
    _ = board[].words[w][].fetch_add(Int32(1))
    _ = wake_all_by_address(board[].words[w][])


def _wait_until(mut board: ArcPointer[_Board], w: Int, value: Int32):
    """Wait until word `w` holds at least `value`, parked on the word."""
    while True:
        var cur = board[].words[w][].load()
        if cur >= value:
            return
        _ = wait_on_address(board[].words[w][], expected=cur)


def _word(board: ArcPointer[_Board], w: Int) -> Int32:
    return board[].words[w][].load()


# -----------------------------------------------------------------------------
# Bytes on a socket.
# -----------------------------------------------------------------------------


def _bytes(text: String) -> List[UInt8]:
    var out = List[UInt8](capacity=text.byte_length())
    for b in text.as_bytes():
        out.append(b)
    return out^


def _text(var bytes: List[UInt8]) -> String:
    return String(unsafe_from_utf8=Span(bytes))


def _send(fd: Int32, text: String) raises:
    var bytes = _bytes(text)
    var sent = 0
    while sent < len(bytes):
        var r = try_io_write(fd, Span(bytes)[sent:])
        assert_true(r.is_ready(), "the test's write must not block")
        sent += Int(r.value())


# -----------------------------------------------------------------------------
# The handlers.
# -----------------------------------------------------------------------------


struct _ReadBytes(SuspendableHandler):
    """Reads `want` bytes from `fd` through `PollPgRead`, parking on the read
    until they have all come, and finishes with them as text."""

    comptime Resp = String

    var _read: PollPgRead
    var _started: Bool

    def __init__(out self, fd: Int32, want: Int):
        self._read = PollPgRead(fd, want)
        self._started = False

    def step[
        RH: ReactorHandle
    ](mut self, mut reactor: RH) raises -> HandlerStepResult[String]:
        if not self._started:
            self._started = True
            _ = self._read.start(reactor)
        else:
            _ = self._read.poll(reactor)
        if self._read.is_ready():
            return HandlerStepResult[String].done(
                _text(self._read.take_result())
            )
        if self._read.is_error():
            return HandlerStepResult[String].error(
                String("the peer closed early")
            )
        return HandlerStepResult[String].parked(self._read.op_id())


struct _Sleeps(SuspendableHandler):
    """Parks on a timer an hour away, `times` times over, a new timer each
    time, and finishes with the number of timers that woke it."""

    comptime Resp = Int

    var _times: Int
    var _woke: Int
    var _timer: Int64

    def __init__(out self, times: Int):
        self._times = times
        self._woke = 0
        self._timer = Int64(0)

    def step[
        RH: ReactorHandle
    ](mut self, mut reactor: RH) raises -> HandlerStepResult[Int]:
        if self._timer != Int64(0):
            reactor.deregister(self._timer)
            self._timer = Int64(0)
            self._woke += 1
        if self._woke == self._times:
            return HandlerStepResult[Int].done(self._woke)
        self._timer = reactor.register_timer(_HOUR_NS)
        return HandlerStepResult[Int].parked(self._timer)


# A two-stage `StagedHandler`: each stage reads bytes from one socket through
# `PollPgRead`; the second is handed the first's text and adds its own.


struct _ReadOp(AsyncOp):
    comptime Out = String

    var _read: PollPgRead
    var _prefix: String

    def __init__(out self, fd: Int32, want: Int, var prefix: String):
        self._read = PollPgRead(fd, want)
        self._prefix = prefix^

    def start[RH: ReactorHandle](mut self, mut reactor: RH) raises -> Int64:
        return self._read.start(reactor)

    def poll[RH: ReactorHandle](mut self, mut reactor: RH) raises -> UInt8:
        _ = self._read.poll(reactor)
        return self.op_state()

    def op_state(self) -> UInt8:
        if self._read.is_ready():
            return OP_READY
        if self._read.is_error():
            return OP_ERR
        return OP_PENDING

    def op_id(self) -> Int64:
        return self._read.op_id()

    def take_result(mut self) -> String:
        return self._prefix + _text(self._read.take_result())

    def err_text(self) -> String:
        return String("the peer closed early")


struct _FirstRead(Stage):
    comptime In = Int32
    comptime Op = _ReadOp

    def __init__(out self):
        pass

    def make_op(self, var input: Int32) raises -> _ReadOp:
        return _ReadOp(input, 2, String())


struct _SecondRead(Stage):
    comptime In = String
    comptime Op = _ReadOp

    var _fd: Int32

    def __init__(out self, fd: Int32):
        self._fd = fd

    def make_op(self, var input: String) raises -> _ReadOp:
        return _ReadOp(self._fd, 3, input^)


struct _Render(Renderer):
    comptime Guard0 = String
    comptime Final = String
    comptime Resp = String

    def __init__(out self):
        pass

    def guard_ok(self, carry0: String) -> Bool:
        return True

    def guard_response(self) raises -> String:
        return String("refused")

    def error_response(self, stage_index: Int, msg: String) raises -> String:
        return String("stage ") + String(stage_index) + String(": ") + msg

    def render(self, var final_carry: String) raises -> String:
        return final_carry^


comptime _TwoReads = StagedHandlerNoop[_Render, _FirstRead, _SecondRead]


def _two_reads(fd: Int32) -> _TwoReads:
    return _TwoReads(fd, Tuple(_FirstRead(), _SecondRead(fd)), _Render())


# What a scripted handler's first step does.
comptime _S_PARK_UNKNOWN = 0  # park on an op id it never registered
comptime _S_ERR = 1  # return ERR
comptime _S_RAISE = 2  # raise
comptime _S_EMIT = 3  # return EMIT, which a handler task does not run
comptime _S_UNKNOWN_KIND = 4  # return a result of no known kind
comptime _S_HOLD = 5  # register a read and a timer, park on the read; a
# later step raises word 0
comptime _S_EDGE = 6  # read one byte; after the first EAGAIN raise word 0
# and wait until word 1 holds 1 before it returns PARKED


struct _Scripted(SuspendableHandler):
    comptime Resp = Int

    var _kind: Int
    var _board: ArcPointer[_Board]
    var _fd: Int32
    var _read: PollPgRead
    var _started: Bool

    def __init__(out self, kind: Int, board: ArcPointer[_Board], fd: Int32 = -1):
        self._kind = kind
        self._board = ArcPointer[_Board](copy=board)
        self._fd = fd
        self._read = PollPgRead(fd, 1)
        self._started = False

    def step[
        RH: ReactorHandle
    ](mut self, mut reactor: RH) raises -> HandlerStepResult[Int]:
        if self._kind == _S_PARK_UNKNOWN:
            return HandlerStepResult[Int].parked(Int64(77))
        if self._kind == _S_ERR:
            return HandlerStepResult[Int].error(String("bad request"))
        if self._kind == _S_RAISE:
            raise Error("boom")
        if self._kind == _S_EMIT:
            return HandlerStepResult[Int].emit(5, Int64(0))
        if self._kind == _S_UNKNOWN_KIND:
            return HandlerStepResult[Int](
                _kind=UInt8(9),
                _op_id=Int64(0),
                _response=Optional[Int](),
                _err=String(),
                _chunk=Optional[Int](),
            )
        if self._kind == _S_HOLD:
            if self._started:
                _raise(self._board, 0)
                return HandlerStepResult[Int].done(0)
            self._started = True
            _ = reactor.register_timer(_HOUR_NS)
            return HandlerStepResult[Int].parked(
                reactor.register_read(self._fd)
            )
        # _S_EDGE
        if self._started:
            _ = self._read.poll(reactor)
        else:
            self._started = True
            _ = self._read.start(reactor)
            _raise(self._board, 0)
            _wait_until(self._board, 1, Int32(1))
        if self._read.is_ready():
            return HandlerStepResult[Int].done(
                Int(self._read.take_result()[0])
            )
        return HandlerStepResult[Int].parked(self._read.op_id())


# -----------------------------------------------------------------------------
# The fixture: the test thread as the runtime.
# -----------------------------------------------------------------------------


struct _StepThread[T: StealableTask](ThreadBody):
    """Runs one step of a task on the thread it is given, and keeps the
    queue reference the run hands back and the name of the thread."""

    var task: Optional[Notified[Self.T]]
    var again: Optional[Notified[Self.T]]
    var thread_name: String

    def __init__(out self, var task: Notified[Self.T]):
        self.task = Optional[Notified[Self.T]](task^)
        self.again = Optional[Notified[Self.T]]()
        self.thread_name = String()

    def run(mut self) raises:
        self.thread_name = current_thread_name()
        self.again = self.task.take().run()


def _step_on_new_thread[
    T: StealableTask
](var task: Notified[T], name: String, mut threads: List[String]) raises -> Optional[
    Notified[T]
]:
    """Run one step of `task` on a new thread named `name`, record the
    thread's name, and hand back what the run handed back."""
    var thread = NamedThread[_StepThread[T]](name, _StepThread[T](task^))
    var body = thread.join()
    threads.append(body.thread_name)
    var again = Optional[Notified[T]]()
    swap(again, body.again)
    return again^


struct _Feed(Movable):
    """What the test does each time a task parks: write the next chunk to
    `fd`, or, once every chunk is written, advance the timer wheel past the
    hour."""

    var fd: Int32
    var chunks: List[String]
    var next: Int

    def __init__(out self, fd: Int32, var chunks: List[String]):
        self.fd = fd
        self.chunks = chunks^
        self.next = 0


def _has(tokens: List[UInt64], token: UInt64) -> Bool:
    for i in range(len(tokens)):
        if tokens[i] == token:
            return True
    return False


def _await_wake(mut reactor: SharedReactor, mut feed: _Feed) raises:
    """Make the event the parked task waits for happen, then poll the shared
    reactor until a poll hands back the task's waiter token."""
    var tokens = List[UInt64]()
    if feed.next < len(feed.chunks):
        _send(feed.fd, feed.chunks[feed.next])
        feed.next += 1
    else:
        _advance_timers(reactor, Int64(now_ns()) + 2 * _HOUR_NS, tokens)
    while not _has(tokens, _TOKEN):
        tokens.clear()
        _ = _driver_turn(reactor, Int32(-1), tokens)


struct _Run[O: Movable & Deinitable](Movable):
    """How a task ended, and the name of the thread each step ran on."""

    var outcome: TaskOutcome[Self.O]
    var threads: List[String]

    def __init__(out self, var outcome: TaskOutcome[Self.O], var threads: List[String]):
        self.outcome = outcome^
        self.threads = threads^


def _run_task[
    T: StealableTask
](var body: T, mut reactor: SharedReactor, mut feed: _Feed, new_threads: Bool) raises -> _Run[
    T.Output
]:
    """Run a task to its end, each step on a new thread or each on the test
    thread, with the test as its driver between steps."""
    var task = TaskRef[T].new(body^)
    task._set_waiter(_TOKEN)
    var queued = task.wake()
    var threads = List[String]()
    while True:
        var notified = queued.take()
        if new_threads:
            queued = _step_on_new_thread[T](
                notified^, String("hstep-") + String(len(threads) + 1), threads
            )
        else:
            threads.append(current_thread_name())
            queued = notified^.run()
        if queued:
            continue
        if task.state().is_complete():
            break
        _await_wake(reactor, feed)
        queued = task.wake()
        assert_true(Bool(queued), "the wake of a parked task queues it")
    var outcome = task.take_outcome()
    return _Run[T.Output](outcome.take(), threads^)


def _shared_reactor() raises -> SharedReactor:
    var reactor = SharedReactor(max_registrations=8)
    assert_true(reactor._try_take_driver(0), "the test holds the driver")
    return reactor^


def _assert_moved_every_step(moved: List[String], steps: Int) raises:
    assert_equal(len(moved), steps)
    for i in range(len(moved)):
        assert_equal(moved[i], String("hstep-") + String(i + 1))
        if i > 0:
            assert_not_equal(moved[i], moved[i - 1])


def _assert_stayed(stayed: List[String], steps: Int) raises:
    assert_equal(len(stayed), steps)
    for i in range(len(stayed)):
        assert_equal(stayed[i], current_thread_name())


def _real_backend() -> UInt8:
    comptime if CompilationTarget.is_macos():
        return BACKEND_KQUEUE
    else:
        return BACKEND_EPOLL


# -----------------------------------------------------------------------------
# The design's test.
# -----------------------------------------------------------------------------


def _read_bytes_case(new_threads: Bool) raises -> _Run[String]:
    var reactor = _shared_reactor()
    var pair = unix_socketpair()
    var feed = _Feed(pair.second.raw(), [String("ab"), String("cd"), String("ef")])
    var run = _run_task(
        HandlerTask[_ReadBytes](_ReadBytes(pair.first.raw(), 6), reactor),
        reactor,
        feed,
        new_threads,
    )
    assert_equal(reactor._registrations(), 0)
    _ = pair^
    return run^


def _two_reads_case(new_threads: Bool) raises -> _Run[String]:
    var reactor = _shared_reactor()
    var pair = unix_socketpair()
    var feed = _Feed(pair.second.raw(), [String("ab"), String("c"), String("de")])
    var run = _run_task(
        HandlerTask[_TwoReads](_two_reads(pair.first.raw()), reactor),
        reactor,
        feed,
        new_threads,
    )
    assert_equal(reactor._registrations(), 0)
    _ = pair^
    return run^


def _sleeps_case(new_threads: Bool) raises -> _Run[Int]:
    var reactor = _shared_reactor()
    var feed = _Feed(Int32(-1), List[String]())
    var run = _run_task(
        HandlerTask[_Sleeps](_Sleeps(2), reactor), reactor, feed, new_threads
    )
    assert_equal(reactor._registrations(), 0)
    return run^


def test_every_step_on_a_new_thread() raises:
    """Each `StealableTask` in async_rt, `HandlerTask` over each kind of
    handler async_rt has (a handler that parks on a socket read through
    `PollPgRead`, a two-stage `StagedHandler`, and a handler that parks on
    timers), gives the same result, in the same number of steps, when each
    step runs on a new thread as when every step runs on the test thread;
    and each leaves no registration behind."""
    # A read of 6 bytes that come 2 at a time: it parks 3 times.
    var stayed = _read_bytes_case(False)
    var moved = _read_bytes_case(True)
    assert_equal(stayed.outcome.kind(), OUTCOME_DONE)
    assert_equal(moved.outcome.kind(), OUTCOME_DONE)
    assert_equal(stayed.outcome.take_value(), String("abcdef"))
    assert_equal(moved.outcome.take_value(), String("abcdef"))
    _assert_stayed(stayed.threads, 4)
    _assert_moved_every_step(moved.threads, 4)

    # Two stages, of 2 and 3 bytes; the second starts in the step the first
    # ends in.
    var staged_stayed = _two_reads_case(False)
    var staged_moved = _two_reads_case(True)
    assert_equal(staged_stayed.outcome.kind(), OUTCOME_DONE)
    assert_equal(staged_moved.outcome.kind(), OUTCOME_DONE)
    assert_equal(staged_stayed.outcome.take_value(), String("abcde"))
    assert_equal(staged_moved.outcome.take_value(), String("abcde"))
    _assert_stayed(staged_stayed.threads, 4)
    _assert_moved_every_step(staged_moved.threads, 4)

    # Two timers, one after the other.
    var timers_stayed = _sleeps_case(False)
    var timers_moved = _sleeps_case(True)
    assert_equal(timers_stayed.outcome.kind(), OUTCOME_DONE)
    assert_equal(timers_moved.outcome.kind(), OUTCOME_DONE)
    assert_equal(timers_stayed.outcome.take_value(), 2)
    assert_equal(timers_moved.outcome.take_value(), 2)
    _assert_stayed(timers_stayed.threads, 3)
    _assert_moved_every_step(timers_moved.threads, 3)


# -----------------------------------------------------------------------------
# The parts it rests on.
# -----------------------------------------------------------------------------


def test_handler_task_runs_on_the_work_stealing_runtime() raises:
    """A handler task spawned on `WorkStealingRuntime` parks on its read
    through the runtime's shared reactor; the data arrives, a worker's poll
    wakes it, and its join gives the bytes. Its registration is freed."""
    var rt = WorkStealingRuntime[HandlerTask[_ReadBytes]](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=4,
            worker_threads=Optional[Int](2),
        )
    )
    var pair = unix_socketpair()
    var handle = rt.spawn(
        HandlerTask[_ReadBytes](_ReadBytes(pair.first.raw(), 3), rt.reactor())
    )
    _send(pair.second.raw(), String("xyz"))
    var outcome = handle^.join()
    assert_equal(outcome.kind(), OUTCOME_DONE)
    assert_equal(outcome.take_value(), String("xyz"))
    while rt.metrics().registrations != 0:
        cpu_pause()
    _ = rt^
    _ = pair^


def test_edge_during_a_handler_step_runs_it_again() raises:
    """The socket becomes ready after the handler's EAGAIN and before its
    step returns PARKED, and the driver reads that edge in between. The park
    sees the readiness tick move and refuses: the run hands the task back to
    be queued again, with no wake, and the next step reads the byte."""
    var board = ArcPointer[_Board](_Board())
    var reactor = _shared_reactor()
    var pair = unix_socketpair()
    var task = TaskRef[HandlerTask[_Scripted]].new(
        HandlerTask[_Scripted](
            _Scripted(_S_EDGE, board, pair.first.raw()), reactor
        )
    )
    task._set_waiter(_TOKEN)
    var queued = task.wake()

    var thread = NamedThread[_StepThread[HandlerTask[_Scripted]]](
        String("hstep-edge"), _StepThread[HandlerTask[_Scripted]](queued.take())
    )
    _wait_until(board, 0, Int32(1))  # EAGAIN came; the step waits to return
    _send(pair.second.raw(), String("q"))
    var tokens = List[UInt64]()
    while _driver_turn(reactor, Int32(-1), tokens) == 0:
        pass
    assert_equal(len(tokens), 0)  # no waiter was stored yet
    _raise(board, 1)
    var body = thread.join()

    assert_true(Bool(body.again), "a refused park hands the task back")
    assert_false(task.state().is_complete())
    var threads = List[String]()
    var again = _step_on_new_thread[HandlerTask[_Scripted]](
        body.again.take(), String("hstep-2"), threads
    )
    assert_false(Bool(again))
    var finished = task.take_outcome()
    var outcome = finished.take()
    assert_equal(outcome.kind(), OUTCOME_DONE)
    assert_equal(outcome.take_value(), Int(ord("q")))
    _ = task^
    assert_equal(reactor._registrations(), 0)
    _ = pair^


def _end_of(kind: Int) raises -> TaskOutcome[Int]:
    """Run a scripted handler task for one step on the test thread; it must
    end in that step."""
    var board = ArcPointer[_Board](_Board())
    var reactor = _shared_reactor()
    var task = TaskRef[HandlerTask[_Scripted]].new(
        HandlerTask[_Scripted](_Scripted(kind, board), reactor)
    )
    task._set_waiter(_TOKEN)
    var queued = task.wake()
    assert_false(Bool(queued.take().run()))
    assert_true(task.state().is_complete())
    var finished = task.take_outcome()
    return finished.take()


def test_a_handler_that_cannot_go_on_ends_its_task_with_err() raises:
    """A handler that parks on an op id it did not register through its
    reactor handle, returns ERR, raises, returns EMIT, or returns a result of
    no known kind ends its task with ERR in that step, each with its full
    message; no step is left waiting for a wake that cannot come."""
    var unknown = _end_of(_S_PARK_UNKNOWN)
    assert_equal(unknown.kind(), OUTCOME_ERR)
    assert_equal(
        unknown.message(),
        String(
            "work-stealing runtime: a handler parked on op id 77, which it"
            " did not register through its reactor handle"
        ),
    )
    var err = _end_of(_S_ERR)
    assert_equal(err.kind(), OUTCOME_ERR)
    assert_equal(err.message(), String("bad request"))
    var raised = _end_of(_S_RAISE)
    assert_equal(raised.kind(), OUTCOME_ERR)
    assert_equal(raised.message(), String("boom"))
    var emit = _end_of(_S_EMIT)
    assert_equal(emit.kind(), OUTCOME_ERR)
    assert_equal(
        emit.message(),
        String("work-stealing runtime: a handler task does not run EMIT"),
    )
    var no_kind = _end_of(_S_UNKNOWN_KIND)
    assert_equal(no_kind.kind(), OUTCOME_ERR)
    assert_equal(
        no_kind.message(),
        String("work-stealing runtime: a handler step returned the kind 9"),
    )


def test_cancel_of_a_parked_handler_task_frees_its_entries() raises:
    """A handler task parked on a read, holding a read and a timer, is
    cancelled. Its run ends it CANCELLED with no step, and once its last
    reference is dropped both entries are free."""
    var board = ArcPointer[_Board](_Board())
    var reactor = _shared_reactor()
    var pair = unix_socketpair()
    var task = TaskRef[HandlerTask[_Scripted]].new(
        HandlerTask[_Scripted](
            _Scripted(_S_HOLD, board, pair.first.raw()), reactor
        )
    )
    task._set_waiter(_TOKEN)
    var queued = task.wake()
    assert_false(Bool(queued.take().run()))  # parked on the read
    assert_false(task.state().is_complete())
    assert_equal(reactor._registrations(), 2)

    var cancelled = task.cancel()
    assert_false(Bool(cancelled.take().run()))
    var finished = task.take_outcome()
    var outcome = finished.take()
    assert_equal(outcome.kind(), OUTCOME_CANCELLED)
    assert_equal(_word(board, 0), Int32(0))  # no second step ran
    _ = task^
    assert_equal(reactor._registrations(), 0)
    _ = pair^


def test_task_reactor_refuses_past_max_registrations() raises:
    """A `TaskReactor` takes one entry of the shared reactor's table for each
    read or timer it registers. Past `max_registrations` the next one raises
    `RegistrationLimitError`'s message; `deregister` frees the entry, and a
    `deregister` of an op id it does not hold does nothing. A descriptor the
    kernel refuses raises and takes no entry."""
    var reactor = SharedReactor(max_registrations=1)
    var pair = unix_socketpair()
    var handle = TaskReactor(reactor)
    var read_id = handle.register_read(pair.first.raw())
    assert_true(read_id >= OP_ID_ALLOC_BASE)
    assert_equal(reactor._registrations(), 1)
    try:
        _ = handle.register_timer(_HOUR_NS)
        assert_true(False, "a timer past the limit must raise")
    except e:
        assert_equal(String(e), String(RegistrationLimitError(1)))
    assert_equal(reactor._registrations(), 1)

    handle.deregister(read_id)
    assert_equal(reactor._registrations(), 0)
    handle.deregister(read_id)  # not held any more: nothing happens
    var timer_id = handle.register_timer(_HOUR_NS)
    assert_true(timer_id >= OP_ID_ALLOC_BASE)
    assert_equal(reactor._registrations(), 1)
    handle.deregister(timer_id)

    try:
        _ = handle.register_read(Int32(-1))
        assert_true(False, "a refused descriptor must raise")
    except e:
        assert_true(
            String(e).startswith(
                "work-stealing runtime: registering descriptor -1 failed: "
            )
        )
    assert_equal(reactor._registrations(), 0)
    _ = handle^
    _ = pair^


def _register_and_deregister[
    RH: ReactorHandle
](mut reactor: RH, fd: Int32) raises -> Int64:
    """Code generic over the handle: register a read and a timer, drop both,
    and hand back the read's op id."""
    var read_id = reactor.register_read(fd)
    var timer_id = reactor.register_timer(_HOUR_NS)
    assert_not_equal(read_id, timer_id)
    reactor.deregister(timer_id)
    reactor.deregister(read_id)
    return read_id


def _next_op_id[RH: ReactorHandle](mut reactor: RH) -> Int64:
    """Per-core code generic over the handle reaches the `Reactor` itself."""
    return per_core_reactor(reactor).alloc_op_id()


def test_reactor_and_task_reactor_conform_reactor_handle() raises:
    """The per-core `Reactor` and the work-stealing `TaskReactor` both run
    code generic over `ReactorHandle`: each hands out op ids at or above
    `OP_ID_ALLOC_BASE`, and each is left with nothing registered. Through
    `per_core_reactor`, generic code reaches the `Reactor` it was given."""
    var pair = unix_socketpair()
    var per_core = Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), _real_backend())
    var per_core_id = _register_and_deregister(per_core, pair.first.raw())
    assert_true(per_core_id >= OP_ID_ALLOC_BASE)
    assert_false(per_core.is_ready(per_core_id))
    var next_id = _next_op_id(per_core)
    assert_true(next_id > per_core_id)
    assert_equal(per_core.alloc_op_id(), next_id + 1)

    var reactor = SharedReactor(max_registrations=2)
    var handle = TaskReactor(reactor)
    var shared_id = _register_and_deregister(handle, pair.first.raw())
    assert_true(shared_id >= OP_ID_ALLOC_BASE)
    assert_equal(reactor._registrations(), 0)
    _ = handle^
    _ = per_core^
    _ = pair^


def main() raises:
    test_every_step_on_a_new_thread()
    test_handler_task_runs_on_the_work_stealing_runtime()
    test_edge_during_a_handler_step_runs_it_again()
    test_a_handler_that_cannot_go_on_ends_its_task_with_err()
    test_cancel_of_a_parked_handler_task_frees_its_entries()
    test_task_reactor_refuses_past_max_registrations()
    test_reactor_and_task_reactor_conform_reactor_handle()
    print("PASS async_rt.work_stealing handler task")
