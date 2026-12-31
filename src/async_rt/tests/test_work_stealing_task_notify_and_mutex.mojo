# =============================================================================
# test_work_stealing_task_notify_and_mutex.mojo — a task that waits on a
# completion entry: a notify (`TaskNotify`) and a mutex (`TaskMutex`)
# =============================================================================
# Step 11 of docs/design/work_stealing_runtime.md, "Order of work". A task
# that waits for a notification, or for a lock that another holds, parks on
# a completion entry of the shared reactor, and the notify or the unlock
# wakes it, from a worker or from a thread outside the runtime. What a task's
# step does is set by its kind. A wait made on the test's thread is polled by
# hand with a `StepIo` that names no task.
#
# No test reads a clock or sleeps. A test forces its schedule with the
# counters of the metrics snapshot and the values the steps record, read
# again after a `cpu_pause` until they hold the value. A wake that is lost
# shows as a hang that the build's time limit stops.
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

from atomic_alias import AtomicI64
from containers.slab import Slab

from async_rt.runtime.wake_primitives import cpu_pause
from async_rt.work_stealing.runtime import (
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
    StealableTask,
    TaskStep,
)
from async_rt.work_stealing.task_mutex import (
    TaskLock,
    TaskMutex,
    TaskMutexGuard,
)
from async_rt.work_stealing.task_notify import (
    TaskNotified,
    TaskNotify,
)
from async_rt.work_stealing.waits import (
    WAIT_DONE,
    WAIT_PENDING,
    WAIT_YIELD,
    WaiterLimitError,
)


# -----------------------------------------------------------------------------
# The board: values the steps record.
# -----------------------------------------------------------------------------


comptime _VALUES: Int = 16
comptime _ORDER: Int = 15  # the next place in the order tasks are woken


def _new_value() -> OwnedPointer[AtomicI64]:
    var raw = unsafe_alloc[AtomicI64](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI64 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it. The cell is zeroed through its integer storage, as
    # the atomic is not movable.
    raw.unsafe_bitcast[Scalar[DType.int64]]().unsafe_write(Scalar[DType.int64](0))
    return OwnedPointer[AtomicI64](unsafe_from_raw_pointer=raw)


struct _Board(Movable, Deinitable):
    var values: Slab[OwnedPointer[AtomicI64]]

    def __init__(out self):
        self.values = Slab[OwnedPointer[AtomicI64]].with_capacity(_VALUES)
        for _ in range(_VALUES):
            self.values.append(_new_value())


def _record(mut board: ArcPointer[_Board], v: Int, value: Int64):
    board[].values[v][].store(value)


def _bump(mut board: ArcPointer[_Board], v: Int):
    _ = board[].values[v][].fetch_add(Int64(1))


def _value(board: ArcPointer[_Board], v: Int) -> Int64:
    return board[].values[v][].load()


def _next_place(mut board: ArcPointer[_Board]) -> Int:
    """The next place in the order tasks are woken: 0, 1, 2, ..."""
    return Int(board[].values[_ORDER][].fetch_add(Int64(1)))


# -----------------------------------------------------------------------------
# The task body.
# -----------------------------------------------------------------------------


comptime _WAITER = 0  # first step: wait on `notify`; poll each step, park
# while pending; finish with its place in the wake order
comptime _LOCKER = 1  # first step: ask `mutex` for the lock; poll each step,
# park while pending; with the guard, add 1 to the value and finish with its
# place in the wake order
comptime _ADDER = 2  # add 1 to the value under `mutex`'s lock, `count`
# times, asking again each time; park while a poll is pending, yield when
# the budget is spent; finish with `count`

# What a step records, at the task's base on the board.
comptime _T_STEPS = 0  # steps run
comptime _T_FIRST = 1  # what the first poll reported, + 1


struct _Task(StealableTask):
    comptime Output = Int

    var kind: Int
    var board: ArcPointer[_Board]
    var base: Int
    var count: Int
    var added: Int
    var notify: Optional[TaskNotify]
    var wait: Optional[TaskNotified]
    var mutex: Optional[TaskMutex[Int]]
    var lock: Optional[TaskLock[Int]]

    def __init__(
        out self, kind: Int, board: ArcPointer[_Board], *, base: Int, count: Int = 0
    ):
        self.kind = kind
        self.board = ArcPointer[_Board](copy=board)
        self.base = base
        self.count = count
        self.added = 0
        self.notify = Optional[TaskNotify]()
        self.wait = Optional[TaskNotified]()
        self.mutex = Optional[TaskMutex[Int]]()
        self.lock = Optional[TaskLock[Int]]()

    @staticmethod
    def waiter(board: ArcPointer[_Board], notify: TaskNotify, *, base: Int) -> Self:
        var task = Self(_WAITER, board, base=base)
        task.notify = Optional[TaskNotify](notify.clone())
        return task^

    @staticmethod
    def locker(
        kind: Int,
        board: ArcPointer[_Board],
        mutex: TaskMutex[Int],
        *,
        base: Int,
        count: Int = 0,
    ) -> Self:
        var task = Self(kind, board, base=base, count=count)
        task.mutex = Optional[TaskMutex[Int]](mutex.clone())
        return task^

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        _bump(self.board, self.base + _T_STEPS)
        var first = _value(self.board, self.base + _T_STEPS) == Int64(1)
        if self.kind == _WAITER:
            if not self.wait:
                try:
                    self.wait = Optional[TaskNotified](
                        self.notify.value().notified()
                    )
                except e:
                    return TaskStep[Int].error(String(e))
            var kind = self.wait.value().poll(io)
            if first:
                _record(self.board, self.base + _T_FIRST, Int64(kind) + 1)
            if kind == WAIT_PENDING:
                return TaskStep[Int].parked()
            if kind == WAIT_YIELD:
                return TaskStep[Int].yielded()
            return TaskStep[Int].done(_next_place(self.board))
        while self.kind == _LOCKER or self.added < self.count:
            if not self.lock:
                try:
                    self.lock = Optional[TaskLock[Int]](
                        self.mutex.value().lock()
                    )
                except e:
                    return TaskStep[Int].error(String(e))
            var got = self.lock.value().poll(io)
            if first and _value(self.board, self.base + _T_FIRST) == Int64(0):
                _record(
                    self.board, self.base + _T_FIRST, Int64(got.kind()) + 1
                )
            if got.kind() == WAIT_PENDING:
                return TaskStep[Int].parked()
            if got.kind() == WAIT_YIELD:
                return TaskStep[Int].yielded()
            var `guard` = got.take_value()
            `guard`.set_data(`guard`.data() + 1)
            if self.kind == _LOCKER:
                var place = _next_place(self.board)
                _ = `guard`^
                return TaskStep[Int].done(place)
            _ = `guard`^
            self.lock = Optional[TaskLock[Int]]()
            self.added += 1
        return TaskStep[Int].done(self.added)


# -----------------------------------------------------------------------------
# Helpers.
# -----------------------------------------------------------------------------


def _runtime(*, workers: Int, max_registrations: Int = 8) raises -> WorkStealingRuntime[_Task]:
    return WorkStealingRuntime[_Task](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=max_registrations,
            max_tasks=8,
            worker_threads=Optional[Int](workers),
        )
    )


def _await_parked_after_step(
    rt: WorkStealingRuntime[_Task], board: ArcPointer[_Board], base: Int, workers: Int
):
    """Wait until the task at `base` has run its first step and every worker
    has parked after it."""
    while _value(board, base + _T_STEPS) != Int64(1):
        cpu_pause()
    while rt.metrics().parked_workers != workers:
        cpu_pause()


def _await_registrations(rt: WorkStealingRuntime[_Task], count: Int):
    """Wait until `count` entries are in use. A task's body, and the entries
    it owns, go with its last reference, which its worker may drop just
    after a join returns."""
    while rt.metrics().registrations != count:
        cpu_pause()


def _spent() -> StepIo:
    """A `StepIo` whose budget is spent."""
    var io = StepIo()
    for _ in range(COOP_BUDGET):
        io._spend()
    return io^


def _guard_now(mut mutex: TaskMutex[Int]) raises -> TaskMutexGuard[Int]:
    """The lock of a mutex that is free, taken by hand."""
    var lock = mutex.lock()
    var io = StepIo()
    var got = lock.poll(io)
    assert_equal(got.kind(), WAIT_DONE)
    return got.take_value()


# -----------------------------------------------------------------------------
# The notify.
# -----------------------------------------------------------------------------


def test_notify_one_wakes_the_first_parked_task_only() raises:
    """Two tasks park on a notify in turn. One `notify_one` from the test's
    thread wakes the first, once; the second stays parked until the next
    `notify_one`. No permit is left over."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=2)
    var notify = TaskNotify(rt.reactor(), max_waiters=4)
    var first = rt.spawn(_Task.waiter(board, notify, base=0))
    _await_parked_after_step(rt, board, 0, 2)
    var second = rt.spawn(_Task.waiter(board, notify, base=4))
    _await_parked_after_step(rt, board, 4, 2)
    assert_equal(rt.metrics().registrations, 2)
    assert_equal(_value(board, _T_FIRST), Int64(WAIT_PENDING) + 1)
    notify.notify_one()
    var woke = first^.join()
    assert_equal(woke.take_value(), 0)
    assert_equal(_value(board, _T_STEPS), Int64(2))
    assert_false(second.is_finished())
    assert_equal(_value(board, 4 + _T_STEPS), Int64(1))
    notify.notify_one()
    var then = second^.join()
    assert_equal(then.take_value(), 1)
    assert_equal(_value(board, 4 + _T_STEPS), Int64(2))
    var late = notify.notified()
    var io = StepIo()
    assert_equal(late.poll(io), WAIT_PENDING)
    _ = late^
    _await_registrations(rt, 0)
    _ = rt^


def test_notify_one_with_no_waiter_stores_one_permit() raises:
    """`notify_one` with no wait queued stores one permit, however often it
    is called: the next wait is ready at once, the one after it is not. A
    poll after the wait was seen ready reports it again and spends
    nothing."""
    var reactor = SharedReactor(max_registrations=4)
    var notify = TaskNotify(reactor, max_waiters=2)
    notify.notify_one()
    notify.notify_one()
    var io = StepIo()
    var first = notify.notified()
    assert_equal(first.poll(io), WAIT_DONE)
    assert_equal(io.budget(), COOP_BUDGET - 1)
    assert_equal(first.poll(io), WAIT_DONE)
    assert_equal(io.budget(), COOP_BUDGET - 1)
    var second = notify.notified()
    assert_equal(second.poll(io), WAIT_PENDING)
    notify.notify_one()
    assert_equal(second.poll(io), WAIT_DONE)
    _ = first^
    _ = second^
    assert_equal(reactor._registrations(), 0)


def test_notify_waiters_wakes_every_parked_task_and_stores_no_permit() raises:
    """Three tasks park on a notify; one `notify_waiters` wakes all three.
    It stores no permit, and a wait made after it is not woken by it."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=2)
    var notify = TaskNotify(rt.reactor(), max_waiters=4)
    var a = rt.spawn(_Task.waiter(board, notify, base=0))
    _await_parked_after_step(rt, board, 0, 2)
    var b = rt.spawn(_Task.waiter(board, notify, base=4))
    _await_parked_after_step(rt, board, 4, 2)
    var c = rt.spawn(_Task.waiter(board, notify, base=8))
    _await_parked_after_step(rt, board, 8, 2)
    notify.notify_waiters()
    var oa = a^.join()
    var ob = b^.join()
    var oc = c^.join()
    assert_equal(oa.take_value() + ob.take_value() + oc.take_value(), 3)
    var io = StepIo()
    var after = notify.notified()
    assert_equal(after.poll(io), WAIT_PENDING)
    var queued = notify.notified()
    notify.notify_waiters()
    var later = notify.notified()
    assert_equal(queued.poll(io), WAIT_DONE)
    assert_equal(later.poll(io), WAIT_PENDING)
    _ = after^
    _ = queued^
    _ = later^
    _await_registrations(rt, 0)
    _ = rt^


def test_dropped_notified_passes_its_notify_one_on() raises:
    """A wait that `notify_one` woke and that is dropped before a poll saw
    it hands the notification to the next wait; a dropped wait that is
    still queued leaves the queue, so the next `notify_one` stores a permit;
    a wait woken by `notify_waiters` hands nothing on."""
    var reactor = SharedReactor(max_registrations=4)
    var notify = TaskNotify(reactor, max_waiters=4)
    var io = StepIo()
    var n1 = notify.notified()
    var n2 = notify.notified()
    notify.notify_one()
    _ = n1^
    assert_equal(n2.poll(io), WAIT_DONE)
    _ = n2^

    var n3 = notify.notified()
    var n3b = notify.notified()
    _ = n3^  # leaves the queue ahead of n3b
    notify.notify_one()
    assert_equal(n3b.poll(io), WAIT_DONE)
    _ = n3b^
    var n3c = notify.notified()
    _ = n3c^
    notify.notify_one()  # no wait queued: a permit
    var n4 = notify.notified()
    assert_equal(n4.poll(io), WAIT_DONE)
    _ = n4^

    var n5 = notify.notified()
    var n6 = notify.notified()
    notify.notify_waiters()
    _ = n5^
    var n7 = notify.notified()
    assert_equal(n7.poll(io), WAIT_PENDING)
    assert_equal(n6.poll(io), WAIT_DONE)
    _ = n6^
    _ = n7^
    assert_equal(reactor._registrations(), 0)


def test_notified_past_a_limit_raises_and_queues_nothing() raises:
    """A notify of fewer than one place is refused by name. Past
    `max_waiters` queued waits, `notified` raises `WaiterLimitError`'s
    message and keeps no entry; with every registration entry in use it
    raises `RegistrationLimitError`'s."""
    var reactor = SharedReactor(max_registrations=2)
    var refused = String()
    try:
        _ = TaskNotify(reactor, max_waiters=0)
    except e:
        refused = String(e)
    assert_equal(
        refused,
        String(
            "work-stealing runtime: max_waiters must be at least 1"
            " (max_waiters=0)"
        ),
    )
    var notify = TaskNotify(reactor, max_waiters=1)
    var queued = notify.notified()
    var limited = String()
    try:
        _ = notify.notified()
    except e:
        limited = String(e)
    assert_equal(limited, String(WaiterLimitError(1)))
    assert_equal(reactor._registrations(), 1)

    var wide = TaskNotify(reactor, max_waiters=4)
    var other = wide.notified()
    var full = String()
    try:
        _ = wide.notified()
    except e:
        full = String(e)
    assert_equal(full, String(RegistrationLimitError(2)))
    # The refused waits left nothing queued: one notify_one each reaches
    # the wait that is.
    notify.notify_one()
    wide.notify_one()
    var io = StepIo()
    assert_equal(queued.poll(io), WAIT_DONE)
    assert_equal(other.poll(io), WAIT_DONE)
    _ = queued^
    _ = other^


def test_notified_poll_with_spent_budget_yields() raises:
    """A poll made with the step's budget spent reports yield and leaves the
    notification; with a fresh budget it is there, and seeing it spends one
    unit."""
    var reactor = SharedReactor(max_registrations=1)
    var notify = TaskNotify(reactor, max_waiters=1)
    var wait = notify.notified()
    notify.notify_one()
    var spent = _spent()
    assert_equal(wait.poll(spent), WAIT_YIELD)
    var fresh = StepIo()
    assert_equal(wait.poll(fresh), WAIT_DONE)
    assert_equal(fresh.budget(), COOP_BUDGET - 1)
    _ = wait^


# -----------------------------------------------------------------------------
# The mutex.
# -----------------------------------------------------------------------------


def test_mutex_hands_the_lock_to_parked_tasks_in_order() raises:
    """The test's thread holds the lock while three tasks park on it in
    turn. Its unlock hands the lock to the first; each task's unlock, in its
    step, hands it to the next: the tasks get the lock in the order they
    asked, and each adds 1 to the value."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=2)
    var mutex = TaskMutex[Int](rt.reactor(), 0, max_waiters=4)
    var held = _guard_now(mutex)
    var t0 = rt.spawn(_Task.locker(_LOCKER, board, mutex, base=0))
    _await_parked_after_step(rt, board, 0, 2)
    var t1 = rt.spawn(_Task.locker(_LOCKER, board, mutex, base=4))
    _await_parked_after_step(rt, board, 4, 2)
    var t2 = rt.spawn(_Task.locker(_LOCKER, board, mutex, base=8))
    _await_parked_after_step(rt, board, 8, 2)
    assert_equal(rt.metrics().registrations, 3)
    assert_equal(_value(board, _T_FIRST), Int64(WAIT_PENDING) + 1)
    _ = held^
    var o0 = t0^.join()
    var o1 = t1^.join()
    var o2 = t2^.join()
    assert_equal(o0.take_value(), 0)
    assert_equal(o1.take_value(), 1)
    assert_equal(o2.take_value(), 2)
    var after = _guard_now(mutex)
    assert_equal(after.data(), 3)
    _ = after^
    _await_registrations(rt, 0)
    _ = rt^


def test_mutex_keeps_its_value_exclusive_across_tasks() raises:
    """Four tasks on three workers each add 1 to the value 200 times under
    the lock, asking for it again each time, parking while it is held and
    yielding when the budget runs out. No addition is lost."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=3)
    var mutex = TaskMutex[Int](rt.reactor(), 0, max_waiters=4)
    var a = rt.spawn(_Task.locker(_ADDER, board, mutex, base=0, count=200))
    var b = rt.spawn(_Task.locker(_ADDER, board, mutex, base=4, count=200))
    var c = rt.spawn(_Task.locker(_ADDER, board, mutex, base=8, count=200))
    var d = rt.spawn(_Task.locker(_ADDER, board, mutex, base=12, count=200))
    var oa = a^.join()
    var ob = b^.join()
    var oc = c^.join()
    var od = d^.join()
    assert_equal(oa.kind(), OUTCOME_DONE)
    assert_equal(oa.take_value() + ob.take_value() + oc.take_value() + od.take_value(), 800)
    var after = _guard_now(mutex)
    assert_equal(after.data(), 800)
    _ = after^
    _await_registrations(rt, 0)
    _ = rt^


def test_dropped_lock_wait_passes_a_handed_lock_on() raises:
    """A wait that was handed the lock and is dropped before a poll saw it
    hands the lock to the next wait. When the last guard goes with no wait
    queued the lock is free, and the next ask takes it at once, with no
    entry."""
    var reactor = SharedReactor(max_registrations=4)
    var mutex = TaskMutex[Int](reactor, 0, max_waiters=4)
    var held = _guard_now(mutex)
    var w1 = mutex.lock()
    var w2 = mutex.lock()
    assert_equal(reactor._registrations(), 2)
    _ = held^
    _ = w1^
    var io = StepIo()
    var got = w2.poll(io)
    assert_equal(got.kind(), WAIT_DONE)
    var `guard` = got.take_value()
    `guard`.set_data(5)
    _ = `guard`^
    _ = w2^
    assert_equal(reactor._registrations(), 0)
    var w3 = mutex.lock()
    assert_equal(reactor._registrations(), 0)
    var free = w3.poll(io)
    assert_equal(free.kind(), WAIT_DONE)
    var g3 = free.take_value()
    assert_equal(g3.data(), 5)
    _ = g3^
    _ = w3^


def test_dropped_queued_lock_wait_leaves_the_queue() raises:
    """A queued wait that is dropped leaves the queue and frees its entry:
    the holder's unlock then frees the lock, and the next ask takes it at
    once. An ask dropped while it holds the lock, before its guard was
    taken, unlocks too."""
    var reactor = SharedReactor(max_registrations=4)
    var mutex = TaskMutex[Int](reactor, 0, max_waiters=4)
    var held = _guard_now(mutex)
    var w1 = mutex.lock()
    assert_equal(reactor._registrations(), 1)
    _ = w1^
    assert_equal(reactor._registrations(), 0)
    _ = held^
    var owned = mutex.lock()
    _ = owned^
    var w2 = mutex.lock()
    assert_equal(reactor._registrations(), 0)
    var io = StepIo()
    var got = w2.poll(io)
    assert_equal(got.kind(), WAIT_DONE)
    # The guard is given once: a later poll reports done with none.
    var again = w2.poll(io)
    assert_equal(again.kind(), WAIT_DONE)
    _ = again^
    _ = got^
    _ = w2^
    var w3 = mutex.lock()  # the guard unlocked: free at once
    assert_equal(reactor._registrations(), 0)
    _ = w3^


def test_lock_past_a_limit_raises_and_queues_nothing() raises:
    """A mutex of fewer than one place is refused by name. Past
    `max_waiters` queued waits, `lock` raises `WaiterLimitError`'s message
    and keeps no entry; with every registration entry in use it raises
    `RegistrationLimitError`'s. A free lock needs no entry."""
    var reactor = SharedReactor(max_registrations=2)
    var refused = String()
    try:
        _ = TaskMutex[Int](reactor, 0, max_waiters=0)
    except e:
        refused = String(e)
    assert_equal(
        refused,
        String(
            "work-stealing runtime: max_waiters must be at least 1"
            " (max_waiters=0)"
        ),
    )
    var mutex = TaskMutex[Int](reactor, 0, max_waiters=1)
    var held = _guard_now(mutex)
    assert_equal(reactor._registrations(), 0)
    var w1 = mutex.lock()
    var limited = String()
    try:
        _ = mutex.lock()
    except e:
        limited = String(e)
    assert_equal(limited, String(WaiterLimitError(1)))
    assert_equal(reactor._registrations(), 1)

    var other = TaskMutex[Int](reactor, 0, max_waiters=2)
    var other_held = _guard_now(other)
    var o1 = other.lock()
    var full = String()
    try:
        _ = other.lock()
    except e:
        full = String(e)
    assert_equal(full, String(RegistrationLimitError(2)))
    assert_equal(reactor._registrations(), 2)
    _ = other_held^
    _ = o1^
    _ = held^
    var io = StepIo()
    var got = w1.poll(io)
    assert_equal(got.kind(), WAIT_DONE)
    _ = got^
    _ = w1^
    assert_equal(reactor._registrations(), 0)


def test_lock_poll_with_spent_budget_yields_and_keeps_a_handed_lock() raises:
    """A poll of a wait that was handed the lock, made with the step's
    budget spent, reports yield; the lock stays the wait's, so a new ask
    queues. With a fresh budget the guard is there, and taking it spends one
    unit."""
    var reactor = SharedReactor(max_registrations=2)
    var mutex = TaskMutex[Int](reactor, 0, max_waiters=2)
    var held = _guard_now(mutex)
    var w1 = mutex.lock()
    _ = held^
    var spent = _spent()
    var yielded = w1.poll(spent)
    assert_equal(yielded.kind(), WAIT_YIELD)
    var w2 = mutex.lock()
    assert_equal(reactor._registrations(), 2)
    var fresh = StepIo()
    var got = w1.poll(fresh)
    assert_equal(got.kind(), WAIT_DONE)
    assert_equal(fresh.budget(), COOP_BUDGET - 1)
    var next = w2.poll(fresh)
    assert_equal(next.kind(), WAIT_PENDING)
    _ = got^
    var handed = w2.poll(fresh)
    assert_equal(handed.kind(), WAIT_DONE)
    _ = handed^
    _ = w1^
    _ = w2^
    assert_equal(reactor._registrations(), 0)


# -----------------------------------------------------------------------------
# Cancellation.
# -----------------------------------------------------------------------------


def test_cancelled_task_parked_on_a_notify_or_a_lock_frees_its_entry() raises:
    """A task parked on a notify, and one queued for a lock, are cancelled
    from the test's thread: each joins CANCELLED with no further step, and
    once their bodies are gone their entries are free and they are off the
    queues: the holder's unlock frees the lock, and a `notify_one` stores a
    permit."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=2)
    var notify = TaskNotify(rt.reactor(), max_waiters=2)
    var mutex = TaskMutex[Int](rt.reactor(), 0, max_waiters=2)
    var held = _guard_now(mutex)
    var waiter = rt.spawn(_Task.waiter(board, notify, base=0))
    _await_parked_after_step(rt, board, 0, 2)
    var locker = rt.spawn(_Task.locker(_LOCKER, board, mutex, base=4))
    _await_parked_after_step(rt, board, 4, 2)
    assert_equal(rt.metrics().registrations, 2)
    waiter.cancel()
    locker.cancel()
    var ow = waiter^.join()
    assert_equal(ow.kind(), OUTCOME_CANCELLED)
    var ol = locker^.join()
    assert_equal(ol.kind(), OUTCOME_CANCELLED)
    assert_equal(_value(board, _T_STEPS), Int64(1))
    assert_equal(_value(board, 4 + _T_STEPS), Int64(1))
    _await_registrations(rt, 0)
    _ = held^
    var io = StepIo()
    var free = mutex.lock()
    assert_equal(rt.metrics().registrations, 0)
    var got = free.poll(io)
    assert_equal(got.kind(), WAIT_DONE)
    var `guard` = got.take_value()
    assert_equal(`guard`.data(), 0)
    _ = `guard`^
    _ = free^
    notify.notify_one()
    var permit = notify.notified()
    assert_equal(permit.poll(io), WAIT_DONE)
    _ = permit^
    _ = rt^


def main() raises:
    test_notify_one_wakes_the_first_parked_task_only()
    test_notify_one_with_no_waiter_stores_one_permit()
    test_notify_waiters_wakes_every_parked_task_and_stores_no_permit()
    test_dropped_notified_passes_its_notify_one_on()
    test_notified_past_a_limit_raises_and_queues_nothing()
    test_notified_poll_with_spent_budget_yields()
    test_mutex_hands_the_lock_to_parked_tasks_in_order()
    test_mutex_keeps_its_value_exclusive_across_tasks()
    test_dropped_lock_wait_passes_a_handed_lock_on()
    test_dropped_queued_lock_wait_leaves_the_queue()
    test_lock_past_a_limit_raises_and_queues_nothing()
    test_lock_poll_with_spent_budget_yields_and_keeps_a_handed_lock()
    test_cancelled_task_parked_on_a_notify_or_a_lock_frees_its_entry()
