# =============================================================================
# test_work_stealing_task_join_and_receive.mojo — a task that waits on a
# completion entry: a join (`TaskJoin`) and an mpsc receive (`TaskReceiver`)
# =============================================================================
# Step 11 of docs/design/work_stealing_runtime.md, "Order of work". A task
# that waits for another task's outcome, or for a value on a channel, parks
# on a completion entry of the shared reactor, and the completion or the send
# wakes it, from a worker or from a thread outside the runtime. What a task's
# step does is set by its kind.
#
# No test reads a clock or sleeps. A test forces its schedule with words on
# a shared board that the steps raise and wait on, and with the counters of
# the metrics snapshot, read again after a `cpu_pause` until they hold the
# value. A step that waits on a board word holds its worker. A wake that is
# lost shows as a hang that the build's time limit stops.
# =============================================================================

from std.memory import (
    ArcPointer,
    OwnedPointer,
)
from std.memory.alloc import unsafe_alloc
from std.testing import (
    assert_equal,
    assert_false,
    assert_true,
)

from atomic_alias import (
    AtomicI32,
    AtomicI64,
)
from containers.slab import Slab

from async_rt.channel.spsc import (
    TRY_SEND_CLOSED,
    TRY_SEND_OK,
)
from async_rt.runtime.wake_primitives import (
    cpu_pause,
    wait_on_address,
    wake_all_by_address,
)
from async_rt.work_stealing.runtime import (
    TaskLimitError,
    WorkStealingConfig,
    WorkStealingRuntime,
)
from async_rt.work_stealing.shared_reactor import (
    RegistrationLimitError,
    SharedReactor,
)
from async_rt.work_stealing.step_io import (
    COOP_BUDGET,
    StepIo,
)
from async_rt.work_stealing.task_cell import (
    OUTCOME_CANCELLED,
    OUTCOME_DONE,
    OUTCOME_ERR,
    StealableTask,
    TaskStep,
)
from async_rt.work_stealing.task_channel import (
    RECV_CLOSED,
    RECV_EMPTY,
    RECV_VALUE,
    RECV_YIELD,
    TaskReceiver,
    TaskSender,
    task_channel,
)
from async_rt.work_stealing.task_join import TaskJoin
from async_rt.work_stealing.waits import (
    WAIT_DONE,
    WAIT_PENDING,
    WAIT_YIELD,
    _drain_posted,
)


# -----------------------------------------------------------------------------
# The board: words the test and the steps raise and wait on, and values they
# record.
# -----------------------------------------------------------------------------


comptime _WORDS: Int = 8
comptime _VALUES: Int = 16


def _new_word() -> OwnedPointer[AtomicI32]:
    var raw = unsafe_alloc[AtomicI32](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI32 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it. The cell is zeroed through its integer storage, as
    # the atomic is not movable.
    raw.unsafe_bitcast[Scalar[DType.int32]]().unsafe_write(Scalar[DType.int32](0))
    return OwnedPointer[AtomicI32](unsafe_from_raw_pointer=raw)


def _new_value() -> OwnedPointer[AtomicI64]:
    var raw = unsafe_alloc[AtomicI64](1)
    # SAFETY: as `_new_word`: a fresh allocation of one AtomicI64 that this
    # function alone holds, handed to the OwnedPointer, zeroed through its
    # Int64 storage.
    raw.unsafe_bitcast[Scalar[DType.int64]]().unsafe_write(Scalar[DType.int64](0))
    return OwnedPointer[AtomicI64](unsafe_from_raw_pointer=raw)


struct _Board(Movable, Deinitable):
    var words: Slab[OwnedPointer[AtomicI32]]
    var values: Slab[OwnedPointer[AtomicI64]]

    def __init__(out self):
        self.words = Slab[OwnedPointer[AtomicI32]].with_capacity(_WORDS)
        for _ in range(_WORDS):
            self.words.append(_new_word())
        self.values = Slab[OwnedPointer[AtomicI64]].with_capacity(_VALUES)
        for _ in range(_VALUES):
            self.values.append(_new_value())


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


def _record(mut board: ArcPointer[_Board], v: Int, value: Int64):
    board[].values[v][].store(value)


def _bump(mut board: ArcPointer[_Board], v: Int):
    _ = board[].values[v][].fetch_add(Int64(1))


def _value(board: ArcPointer[_Board], v: Int) -> Int64:
    return board[].values[v][].load()


# -----------------------------------------------------------------------------
# The task body.
# -----------------------------------------------------------------------------


comptime _VALUE = 0  # finish with `value` in its first step
comptime _HOLD = 1  # raise `signal`, wait until `hold` holds 1, then finish
# with `value`
comptime _FAIL = 2  # end ERR with "child failed"
comptime _JOINER = 3  # poll `join` each step; park while it is pending; end
# with the joined value, or ERR "joined: " + the joined message
comptime _RECEIVER = 4  # take values from `rx` until `value` were taken or
# the channel closed, parking on an empty ring; finish with their sum
comptime _RECEIVER_HOLD = 5  # as _RECEIVER, but after its first empty try
# the first step raises `signal` and waits until `hold` holds 1 before it
# parks
comptime _SENDER = 6  # send `value` on `tx`, then finish with the send's
# result

# What a step records, at the task's base on the board.
comptime _T_STEPS = 0  # steps run
comptime _T_FIRST = 1  # what the first poll or try reported, + 1
comptime _T_TAKEN = 2  # values taken
comptime _T_REFUSED = 3  # parks refused because a send came first


struct _Task(StealableTask):
    comptime Output = Int

    var kind: Int
    var board: ArcPointer[_Board]
    var base: Int
    var value: Int
    var signal: Int
    var hold: Int
    var join: Optional[TaskJoin[Int]]
    var rx: Optional[TaskReceiver[Int]]
    var tx: Optional[TaskSender[Int]]
    var sum: Int

    def __init__(
        out self,
        kind: Int,
        board: ArcPointer[_Board],
        *,
        base: Int = 0,
        value: Int = 0,
        signal: Int = 0,
        hold: Int = 0,
    ):
        self.kind = kind
        self.board = ArcPointer[_Board](copy=board)
        self.base = base
        self.value = value
        self.signal = signal
        self.hold = hold
        self.join = Optional[TaskJoin[Int]]()
        self.rx = Optional[TaskReceiver[Int]]()
        self.tx = Optional[TaskSender[Int]]()
        self.sum = 0

    @staticmethod
    def joiner(
        board: ArcPointer[_Board], var join: TaskJoin[Int], *, base: Int
    ) -> Self:
        var task = Self(_JOINER, board, base=base)
        task.join = Optional[TaskJoin[Int]](join^)
        return task^

    @staticmethod
    def receiver(
        kind: Int,
        board: ArcPointer[_Board],
        var rx: TaskReceiver[Int],
        *,
        base: Int,
        want: Int,
        signal: Int = 0,
        hold: Int = 0,
    ) -> Self:
        var task = Self(
            kind, board, base=base, value=want, signal=signal, hold=hold
        )
        task.rx = Optional[TaskReceiver[Int]](rx^)
        return task^

    @staticmethod
    def sender(
        board: ArcPointer[_Board],
        var tx: TaskSender[Int],
        *,
        base: Int,
        value: Int,
    ) -> Self:
        var task = Self(_SENDER, board, base=base, value=value)
        task.tx = Optional[TaskSender[Int]](tx^)
        return task^

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        _bump(self.board, self.base + _T_STEPS)
        var first = _value(self.board, self.base + _T_STEPS) == Int64(1)
        if self.kind == _VALUE:
            return TaskStep[Int].done(self.value)
        if self.kind == _HOLD:
            _raise(self.board, self.signal)
            _wait_until(self.board, self.hold, Int32(1))
            return TaskStep[Int].done(self.value)
        if self.kind == _FAIL:
            return TaskStep[Int].error(String("child failed"))
        if self.kind == _JOINER:
            var got = self.join.value().poll(io)
            if first:
                _record(
                    self.board, self.base + _T_FIRST, Int64(got.kind()) + 1
                )
            if got.kind() == WAIT_PENDING:
                return TaskStep[Int].parked()
            if got.kind() == WAIT_YIELD:
                return TaskStep[Int].yielded()
            var outcome = got.take_value()
            if outcome.kind() == OUTCOME_DONE:
                return TaskStep[Int].done(outcome.take_value())
            return TaskStep[Int].error("joined: " + outcome.message())
        if self.kind == _SENDER:
            return TaskStep[Int].done(
                Int(self.tx.value().try_send(self.value))
            )
        return self._receive(io, first)

    def _receive(mut self, mut io: StepIo, first: Bool) -> TaskStep[Int]:
        var held = False
        while True:
            var got = self.rx.value().try_recv(io)
            if first and _value(self.board, self.base + _T_FIRST) == Int64(0):
                _record(
                    self.board, self.base + _T_FIRST, Int64(got.kind()) + 1
                )
            if got.kind() == RECV_VALUE:
                self.sum += got.take_value()
                _bump(self.board, self.base + _T_TAKEN)
                if _value(self.board, self.base + _T_TAKEN) == Int64(
                    self.value
                ):
                    return TaskStep[Int].done(self.sum)
                continue
            if got.kind() == RECV_CLOSED:
                return TaskStep[Int].done(self.sum)
            if got.kind() == RECV_YIELD:
                return TaskStep[Int].yielded()
            if self.kind == _RECEIVER_HOLD and first and not held:
                held = True
                _raise(self.board, self.signal)
                _wait_until(self.board, self.hold, Int32(1))
            if self.rx.value().park(io, got):
                return TaskStep[Int].parked()
            _bump(self.board, self.base + _T_REFUSED)


# -----------------------------------------------------------------------------
# Helpers.
# -----------------------------------------------------------------------------


def _runtime(
    *, workers: Int, max_registrations: Int = 8, max_tasks: Int = 8
) raises -> WorkStealingRuntime[_Task]:
    return WorkStealingRuntime[_Task](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=max_registrations,
            max_tasks=max_tasks,
            worker_threads=Optional[Int](workers),
        )
    )


def _await_parked(rt: WorkStealingRuntime[_Task], count: Int):
    while rt.metrics().parked_workers != count:
        cpu_pause()


def _await_value(board: ArcPointer[_Board], v: Int, value: Int64):
    while _value(board, v) != value:
        cpu_pause()


def _await_live(rt: WorkStealingRuntime[_Task], count: Int):
    while rt.metrics().live_tasks != count:
        cpu_pause()


def _await_registrations(rt: WorkStealingRuntime[_Task], count: Int):
    """Wait until `count` entries are in use. A task's body, and the
    entries it owns, go with its last reference, which its worker may drop
    just after a join returns."""
    while rt.metrics().registrations != count:
        cpu_pause()


def _await_finished(join: TaskJoin[Int]):
    """Wait until the join holds its task's outcome: the outcome is
    handed over just after the task stops counting as alive."""
    while not join.is_finished():
        cpu_pause()


def _spent() -> StepIo:
    """A `StepIo` whose budget is spent."""
    var io = StepIo()
    for _ in range(COOP_BUDGET):
        io._spend()
    return io^


# -----------------------------------------------------------------------------
# The join.
# -----------------------------------------------------------------------------


def test_task_join_wakes_the_joining_task_with_the_outcome() raises:
    """A task that joins a running task parks on the join's entry, and the
    other task's completion wakes it once with the value: its first poll is
    pending, and it runs two steps in all."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=2)
    var join = rt.spawn_with_task_join(
        _Task(_HOLD, board, base=0, value=42, signal=0, hold=1)
    )
    _wait_until(board, 0, Int32(1))  # the child holds one worker
    assert_equal(rt.metrics().registrations, 1)
    var joiner = rt.spawn(_Task.joiner(board, join^, base=4))
    _await_value(board, 4 + _T_STEPS, Int64(1))
    _await_parked(rt, 1)  # its worker parked after the joiner's step
    assert_equal(_value(board, 4 + _T_FIRST), Int64(WAIT_PENDING) + 1)
    _raise(board, 1)
    var outcome = joiner^.join()
    assert_equal(outcome.kind(), OUTCOME_DONE)
    assert_equal(outcome.take_value(), 42)
    assert_equal(_value(board, 4 + _T_STEPS), Int64(2))
    _await_registrations(rt, 0)
    _ = rt^


def test_task_join_of_a_finished_task_is_ready_at_once() raises:
    """A join of a task that has completed gives its value at the first
    poll: the joining task runs one step."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=1)
    var join = rt.spawn_with_task_join(_Task(_VALUE, board, base=0, value=7))
    _await_finished(join)
    var joiner = rt.spawn(_Task.joiner(board, join^, base=4))
    var outcome = joiner^.join()
    assert_equal(outcome.take_value(), 7)
    assert_equal(_value(board, 4 + _T_STEPS), Int64(1))
    assert_equal(_value(board, 4 + _T_FIRST), Int64(WAIT_DONE) + 1)
    _ = rt^


def test_task_join_gives_the_err_outcome_with_its_message() raises:
    """A joined task that ends ERR gives the joining task the ERR outcome
    with the step's message, word for word."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=2)
    var join = rt.spawn_with_task_join(_Task(_FAIL, board, base=0))
    var joiner = rt.spawn(_Task.joiner(board, join^, base=4))
    var outcome = joiner^.join()
    assert_equal(outcome.kind(), OUTCOME_ERR)
    assert_equal(outcome.message(), String("joined: child failed"))
    _ = rt^


def test_late_outcome_does_not_reach_a_reused_entry() raises:
    """A dropped join frees its entry at once, and its task runs on to its
    end. The entry is taken again by the next join; the first task's outcome,
    which comes after that, does not reach it: the new join stays pending
    until its own task ends, and then gives that task's value."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=2)
    var first = rt.spawn_with_task_join(
        _Task(_HOLD, board, base=0, value=1, signal=0, hold=1)
    )
    _wait_until(board, 0, Int32(1))
    var first_op = first.op_id()
    _ = first^
    assert_equal(rt.metrics().registrations, 0)
    var second = rt.spawn_with_task_join(
        _Task(_HOLD, board, base=4, value=2, signal=2, hold=3)
    )
    _wait_until(board, 2, Int32(1))
    # The same entry, one generation on.
    assert_equal(second.op_id() - first_op, Int64(1) << 24)
    _raise(board, 1)
    # The first task's worker parks only after it has completed the task and
    # handed its outcome on; the other worker is held by the second task.
    _await_parked(rt, 1)
    var io = StepIo()
    var before = second.poll(io)
    assert_equal(before.kind(), WAIT_PENDING)
    assert_false(second.is_finished())
    _raise(board, 3)
    _await_finished(second)
    var after = second.poll(io)
    assert_equal(after.kind(), WAIT_DONE)
    var outcome = after.take_value()
    assert_equal(outcome.take_value(), 2)
    _ = second^
    assert_equal(rt.metrics().registrations, 0)
    _ = rt^


def test_spawn_with_task_join_past_a_limit_raises_and_spawns_nothing() raises:
    """With every registration entry in use, `spawn_with_task_join` raises
    `RegistrationLimitError`'s message and spawns nothing; with `max_tasks`
    tasks alive it raises `TaskLimitError`'s and keeps no entry."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=2, max_registrations=1, max_tasks=2)
    var held = rt.spawn_with_task_join(
        _Task(_HOLD, board, base=0, signal=0, hold=1)
    )
    _wait_until(board, 0, Int32(1))
    var refused = String()
    try:
        _ = rt.spawn_with_task_join(_Task(_VALUE, board, base=4))
    except e:
        refused = String(e)
    assert_equal(refused, String(RegistrationLimitError(1)))
    assert_equal(rt.metrics().live_tasks, 1)

    var other = rt.spawn(_Task(_HOLD, board, base=8, signal=2, hold=1))
    _wait_until(board, 2, Int32(1))
    _ = held^  # its entry is free again
    var limited = String()
    try:
        _ = rt.spawn_with_task_join(_Task(_VALUE, board, base=4))
    except e:
        limited = String(e)
    assert_equal(limited, String(TaskLimitError(2)))
    assert_equal(rt.metrics().registrations, 0)
    assert_equal(_value(board, 4 + _T_STEPS), Int64(0))
    _raise(board, 1)
    var released = other^.join()
    assert_equal(released.kind(), OUTCOME_DONE)
    _ = rt^


def test_task_join_poll_with_spent_budget_yields() raises:
    """A poll made with the step's budget spent reports yield and leaves the
    outcome; with a fresh budget the outcome is there, and taking it spends
    one unit."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=1)
    var join = rt.spawn_with_task_join(_Task(_VALUE, board, base=0, value=5))
    _await_finished(join)
    var spent = _spent()
    var yielded = join.poll(spent)
    assert_equal(yielded.kind(), WAIT_YIELD)
    var fresh = StepIo()
    var got = join.poll(fresh)
    assert_equal(got.kind(), WAIT_DONE)
    var outcome = got.take_value()
    assert_equal(outcome.take_value(), 5)
    assert_equal(fresh.budget(), COOP_BUDGET - 1)
    _ = join^
    _ = rt^


# -----------------------------------------------------------------------------
# The receive.
# -----------------------------------------------------------------------------


def test_task_receive_parks_until_a_send_from_outside_wakes_it() raises:
    """A receiving task parks on an empty channel; with every worker parked,
    a send from the test's thread wakes it, and it takes the value in its
    second step."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=2)
    var ch = task_channel[Int](rt.reactor(), UInt(4))
    var tx = ch.take_sender()
    var rx = rt.spawn(
        _Task.receiver(_RECEIVER, board, ch.take_receiver(), base=0, want=1)
    )
    _await_value(board, _T_STEPS, Int64(1))
    _await_parked(rt, 2)
    assert_equal(_value(board, _T_FIRST), Int64(RECV_EMPTY) + 1)
    var other = tx.clone()  # a clone sends on the same channel
    assert_equal(other.try_send(5), TRY_SEND_OK)
    _ = other^
    var outcome = rx^.join()
    assert_equal(outcome.take_value(), 5)
    assert_equal(_value(board, _T_STEPS), Int64(2))
    _ = tx^
    _ = rt^


def test_task_receive_wakes_on_a_send_from_another_task() raises:
    """A send from another task's step wakes the parked receiving task,
    which takes the value."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=2)
    var ch = task_channel[Int](rt.reactor(), UInt(4))
    var tx = ch.take_sender()
    var rx = rt.spawn(
        _Task.receiver(_RECEIVER, board, ch.take_receiver(), base=0, want=1)
    )
    _await_value(board, _T_STEPS, Int64(1))
    _await_parked(rt, 2)
    var sent = rt.spawn(_Task.sender(board, tx^, base=8, value=9))
    var send_outcome = sent^.join()
    assert_equal(send_outcome.take_value(), Int(TRY_SEND_OK))
    var outcome = rx^.join()
    assert_equal(outcome.take_value(), 9)
    assert_equal(_value(board, _T_STEPS), Int64(2))
    _ = rt^


def test_send_between_the_empty_check_and_the_park_is_not_lost() raises:
    """A send after the receive found the ring empty and before it parks
    makes the park refuse, and the next try takes the value. By hand: a park
    with no send in between is taken; one after a send is refused. In a
    task: the step that saw the ring empty takes the value in the same step,
    after one refused park."""
    var reactor = SharedReactor(max_registrations=2)
    var ch = task_channel[Int](reactor, UInt(4))
    var tx = ch.take_sender()
    var rx = ch.take_receiver()
    var io = StepIo()
    var empty = rx.try_recv(io)
    assert_equal(empty.kind(), RECV_EMPTY)
    assert_true(rx.park(io, empty))
    var again = rx.try_recv(io)
    assert_equal(again.kind(), RECV_EMPTY)
    assert_equal(tx.try_send(3), TRY_SEND_OK)
    assert_false(rx.park(io, again))
    var got = rx.try_recv(io)
    assert_equal(got.kind(), RECV_VALUE)
    assert_equal(got.take_value(), 3)
    _ = tx^
    _ = rx^

    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=2)
    var ch2 = task_channel[Int](rt.reactor(), UInt(4))
    var tx2 = ch2.take_sender()
    var task = rt.spawn(
        _Task.receiver(
            _RECEIVER_HOLD,
            board,
            ch2.take_receiver(),
            base=0,
            want=1,
            signal=0,
            hold=1,
        )
    )
    _wait_until(board, 0, Int32(1))  # it found the ring empty
    assert_equal(tx2.try_send(4), TRY_SEND_OK)
    _raise(board, 1)
    var outcome = task^.join()
    assert_equal(outcome.take_value(), 4)
    assert_equal(_value(board, _T_STEPS), Int64(1))
    assert_equal(_value(board, _T_REFUSED), Int64(1))
    _ = tx2^
    _ = rt^


def test_task_receive_takes_every_value_then_sees_closed() raises:
    """A parked receiving task is woken by a close, and sees RECV_CLOSED
    only after the values sent before the close; a send after the receiver
    closed is refused."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=2)
    var ch = task_channel[Int](rt.reactor(), UInt(4))
    var tx = ch.take_sender()
    var rx = rt.spawn(
        _Task.receiver(_RECEIVER, board, ch.take_receiver(), base=0, want=100)
    )
    _await_value(board, _T_STEPS, Int64(1))
    _await_parked(rt, 2)
    assert_equal(tx.try_send(1), TRY_SEND_OK)
    assert_equal(tx.try_send(2), TRY_SEND_OK)
    assert_equal(tx.try_send(3), TRY_SEND_OK)
    tx.close()
    var outcome = rx^.join()
    assert_equal(outcome.take_value(), 6)
    assert_equal(_value(board, _T_TAKEN), Int64(3))

    var board2 = ArcPointer[_Board](_Board())
    var ch2 = task_channel[Int](rt.reactor(), UInt(4))
    var tx2 = ch2.take_sender()
    var rx2 = rt.spawn(
        _Task.receiver(_RECEIVER, board2, ch2.take_receiver(), base=0, want=1)
    )
    _await_value(board2, _T_STEPS, Int64(1))
    _await_parked(rt, 2)
    tx2.close()
    var closed = rx2^.join()
    assert_equal(closed.take_value(), 0)
    assert_equal(_value(board2, _T_STEPS), Int64(2))

    var reactor = SharedReactor(max_registrations=1)
    var ch3 = task_channel[Int](reactor, UInt(2))
    var tx3 = ch3.take_sender()
    var rx3 = ch3.take_receiver()
    rx3.close()
    assert_equal(tx3.try_send(1), TRY_SEND_CLOSED)
    _ = rx3^
    _ = tx3^
    _ = rt^


def test_send_to_a_dropped_receiver_does_not_reach_a_reused_entry() raises:
    """A dropped receiver frees its entry. The entry is taken again by a new
    channel's receiver; a send on the old channel moves no tick of it, so
    the new receiver's park is taken."""
    var reactor = SharedReactor(max_registrations=1)
    var old = task_channel[Int](reactor, UInt(2))
    var old_tx = old.take_sender()
    _ = old.take_receiver()
    var sender_twice = String()
    try:
        _ = old.take_sender()
    except e:
        sender_twice = String(e)
    assert_equal(sender_twice, String("TaskChannel: sender already taken"))
    var receiver_twice = String()
    try:
        _ = old.take_receiver()
    except e:
        receiver_twice = String(e)
    assert_equal(receiver_twice, String("TaskChannel: receiver already taken"))
    var refused = String()
    try:
        _ = task_channel[Int](reactor, UInt(3))
    except e:
        refused = String(e)
    assert_equal(refused, String("MpscChannel: capacity must be a power of 2"))
    var fresh = task_channel[Int](reactor, UInt(2))
    var rx = fresh.take_receiver()
    var full = String()
    try:
        _ = task_channel[Int](reactor, UInt(2))
    except e:
        full = String(e)
    assert_equal(full, String(RegistrationLimitError(1)))
    var io = StepIo()
    var empty = rx.try_recv(io)
    assert_equal(empty.kind(), RECV_EMPTY)
    assert_equal(old_tx.try_send(1), TRY_SEND_OK)
    assert_true(rx.park(io, empty))
    _ = rx^
    _ = old_tx^


def test_task_receive_with_spent_budget_yields() raises:
    """A try made with the step's budget spent reports yield and takes
    nothing; with a fresh budget the value is there, and taking it spends
    one unit. A close is taken the same way."""
    var reactor = SharedReactor(max_registrations=1)
    var ch = task_channel[Int](reactor, UInt(2))
    var tx = ch.take_sender()
    var rx = ch.take_receiver()
    assert_equal(tx.try_send(8), TRY_SEND_OK)
    var spent = _spent()
    var yielded = rx.try_recv(spent)
    assert_equal(yielded.kind(), RECV_YIELD)
    assert_false(rx.park(spent, yielded))
    var fresh = StepIo()
    var got = rx.try_recv(fresh)
    assert_equal(got.kind(), RECV_VALUE)
    assert_equal(got.take_value(), 8)
    assert_equal(fresh.budget(), COOP_BUDGET - 1)
    tx.close()
    var closed = rx.try_recv(fresh)
    assert_equal(closed.kind(), RECV_CLOSED)
    assert_equal(fresh.budget(), COOP_BUDGET - 2)
    _ = rx^
    _ = tx^


def test_posted_list_holds_an_entry_once_until_a_drain_takes_it() raises:
    """A send to a receiver whose task waits posts its entry once: a second
    send before a drain posts nothing more. The drain hands back the
    waiter's token once and empties the list; a send after it, with no
    waiter left, posts nothing."""
    var reactor = SharedReactor(max_registrations=1)
    var ch = task_channel[Int](reactor, UInt(4))
    var tx = ch.take_sender()
    var rx = ch.take_receiver()
    var io = StepIo()
    io._begin(UInt64(5))  # as a worker does for the task of token 5
    var empty = rx.try_recv(io)
    assert_true(rx.park(io, empty))
    assert_equal(tx.try_send(1), TRY_SEND_OK)
    assert_equal(tx.try_send(2), TRY_SEND_OK)
    assert_equal(Int(reactor._state[].posted_len[].load()), 1)
    var tokens = List[UInt64]()
    assert_equal(_drain_posted(reactor._state, tokens), 1)
    assert_equal(len(tokens), 1)
    assert_equal(tokens[0], UInt64(5))
    assert_equal(tx.try_send(3), TRY_SEND_OK)
    assert_equal(Int(reactor._state[].posted_len[].load()), 0)
    tokens.clear()
    assert_equal(_drain_posted(reactor._state, tokens), 0)
    assert_equal(len(tokens), 0)
    _ = rx^
    _ = tx^


# -----------------------------------------------------------------------------
# Cancellation.
# -----------------------------------------------------------------------------


def test_cancelled_task_parked_on_a_join_or_a_receive_frees_its_entry() raises:
    """A task parked on a join, and one parked on a receive, are cancelled
    from the test's thread: each joins CANCELLED with no further step, and
    once both are joined every entry is free again."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=2)
    var join = rt.spawn_with_task_join(
        _Task(_HOLD, board, base=0, signal=0, hold=1)
    )
    _wait_until(board, 0, Int32(1))
    var joiner = rt.spawn(_Task.joiner(board, join^, base=4))
    _await_value(board, 4 + _T_STEPS, Int64(1))
    _await_parked(rt, 1)
    var ch = task_channel[Int](rt.reactor(), UInt(2))
    var tx = ch.take_sender()
    var rx = rt.spawn(
        _Task.receiver(_RECEIVER, board, ch.take_receiver(), base=8, want=1)
    )
    _await_value(board, 8 + _T_STEPS, Int64(1))
    _await_parked(rt, 1)
    assert_equal(rt.metrics().registrations, 2)
    joiner.cancel()
    rx.cancel()
    var joined = joiner^.join()
    assert_equal(joined.kind(), OUTCOME_CANCELLED)
    var received = rx^.join()
    assert_equal(received.kind(), OUTCOME_CANCELLED)
    assert_equal(_value(board, 4 + _T_STEPS), Int64(1))
    assert_equal(_value(board, 8 + _T_STEPS), Int64(1))
    _await_registrations(rt, 0)
    _raise(board, 1)
    _await_live(rt, 0)
    _ = tx^
    _ = rt^


def main() raises:
    test_task_join_wakes_the_joining_task_with_the_outcome()
    test_task_join_of_a_finished_task_is_ready_at_once()
    test_task_join_gives_the_err_outcome_with_its_message()
    test_late_outcome_does_not_reach_a_reused_entry()
    test_spawn_with_task_join_past_a_limit_raises_and_spawns_nothing()
    test_task_join_poll_with_spent_budget_yields()
    test_task_receive_parks_until_a_send_from_outside_wakes_it()
    test_task_receive_wakes_on_a_send_from_another_task()
    test_send_between_the_empty_check_and_the_park_is_not_lost()
    test_task_receive_takes_every_value_then_sees_closed()
    test_send_to_a_dropped_receiver_does_not_reach_a_reused_entry()
    test_task_receive_with_spent_budget_yields()
    test_posted_list_holds_an_entry_once_until_a_drain_takes_it()
    test_cancelled_task_parked_on_a_join_or_a_receive_frees_its_entry()
