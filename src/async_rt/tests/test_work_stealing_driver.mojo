# =============================================================================
# test_work_stealing_driver.mojo — the shared reactor, the registration table,
# the driver and its eager hand-off, and the cooperative budget
# =============================================================================
# Step 5 of docs/design/work_stealing_runtime.md, "Order of work". A task
# reads one byte at a time from one end of a Unix socket pair through a
# `Registration` of the runtime's shared reactor; the test writes to the
# other end. What a step does is set by the task's kind.
#
# No test reads a clock or sleeps. A test forces its schedule with words on
# a shared board that the steps raise and wait on, and with the counters of
# the metrics snapshot, read again after a `cpu_pause` until they hold the
# value. A step that waits on a board word holds its worker, which is what
# the OS does to the thread when it gives the core to another process. A
# wake that is lost shows as a hang that the build's time limit stops.
# =============================================================================

from std.ffi import external_call
from std.memory import (
    ArcPointer,
    OwnedPointer,
)
from std.memory.alloc import unsafe_alloc
from std.testing import (
    assert_equal,
    assert_false,
    assert_not_equal,
    assert_true,
)

from atomic_alias import (
    AtomicI32,
    AtomicI64,
)
from libc.unix_socket import unix_socketpair

from async_rt.reactor.socket_io import try_io_write
from async_rt.runtime.wake_primitives import (
    cpu_pause,
    wait_on_address,
    wake_all_by_address,
)
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingJoinHandle,
    WorkStealingRuntime,
)
from async_rt.work_stealing.shared_reactor import (
    IO_READY,
    IO_WOULD_BLOCK,
    IO_YIELD,
    READY_READ,
    Registration,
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


# -----------------------------------------------------------------------------
# The board: words the test and the steps raise and wait on, and values the
# steps record (counts, thread ids).
# -----------------------------------------------------------------------------


comptime _WORDS: Int = 8
comptime _VALUES: Int = 16


def _new_word() -> OwnedPointer[AtomicI32]:
    var raw = unsafe_alloc[AtomicI32](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI32 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it.
    raw[] = AtomicI32(Int32(0))
    return OwnedPointer[AtomicI32](unsafe_from_raw_pointer=raw)


def _new_value() -> OwnedPointer[AtomicI64]:
    var raw = unsafe_alloc[AtomicI64](1)
    # SAFETY: as `_new_word`: a fresh allocation of one AtomicI64 that this
    # function alone holds, handed to the OwnedPointer.
    raw[] = AtomicI64(Int64(0))
    return OwnedPointer[AtomicI64](unsafe_from_raw_pointer=raw)


struct _Board(Movable, Deinitable):
    var words: List[OwnedPointer[AtomicI32]]
    var values: List[OwnedPointer[AtomicI64]]

    def __init__(out self):
        self.words = List[OwnedPointer[AtomicI32]](capacity=_WORDS)
        for _ in range(_WORDS):
            self.words.append(_new_word())
        self.values = List[OwnedPointer[AtomicI64]](capacity=_VALUES)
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


def _word(board: ArcPointer[_Board], w: Int) -> Int32:
    return board[].words[w][].load()


def _record(mut board: ArcPointer[_Board], v: Int, value: Int64):
    board[].values[v][].store(value)


def _bump(mut board: ArcPointer[_Board], v: Int):
    _ = board[].values[v][].fetch_add(Int64(1))


def _value(board: ArcPointer[_Board], v: Int) -> Int64:
    return board[].values[v][].load()


def _thread_id() -> Int64:
    """The calling thread's `pthread_self()`, as an identity only."""
    return Int64(external_call["pthread_self", UInt64]())


# -----------------------------------------------------------------------------
# The task body.
# -----------------------------------------------------------------------------


comptime _READ = 0  # read one byte; park on EAGAIN; finish with the byte
comptime _EDGE = 1  # as _READ, but after the first EAGAIN raise `w1` and
# wait until `w2` holds 1 before it parks
comptime _READ_HOLD = 2  # as _READ; once it has the byte, raise `w1` and
# wait until `w2` holds 1, then finish
comptime _DRAIN = 3  # park until the socket has data; then read bytes until
# an operation reports yield; the next step finishes with the count
comptime _HOLD = 4  # raise `w1`, wait until `w2` holds 1, finish
comptime _MARK = 5  # raise `w1`, finish

# The values a step records, by slot of the board: each task names a base,
# and records at base + one of these.
comptime _V_STEPS = 0  # steps run
comptime _V_RETRIES = 1  # parks refused because an edge came (`park_read`
# returned False)
comptime _V_FIRST_THREAD = 2  # the thread of the first step
comptime _V_LAST_THREAD = 3  # the thread of the last step


struct _IoProbe(StealableTask):
    """A task whose steps follow its kind (above)."""

    comptime Output = Int

    var kind: Int
    var board: ArcPointer[_Board]
    var reg: Optional[Registration]
    var buf: List[UInt8]
    var w1: Int
    var w2: Int
    var base: Int
    var reads: Int
    var yielded: Bool

    def __init__(
        out self,
        kind: Int,
        board: ArcPointer[_Board],
        var reg: Optional[Registration],
        w1: Int = 0,
        w2: Int = 0,
        base: Int = 0,
    ):
        self.kind = kind
        self.board = ArcPointer[_Board](copy=board)
        self.reg = reg^
        self.buf = List[UInt8](length=1, fill=UInt8(0))
        self.w1 = w1
        self.w2 = w2
        self.base = base
        self.reads = 0
        self.yielded = False

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        _bump(self.board, self.base + _V_STEPS)
        if _value(self.board, self.base + _V_STEPS) == Int64(1):
            _record(self.board, self.base + _V_FIRST_THREAD, _thread_id())
        _record(self.board, self.base + _V_LAST_THREAD, _thread_id())
        if self.kind == _HOLD:
            _raise(self.board, self.w1)
            _wait_until(self.board, self.w2, Int32(1))
            return TaskStep[Int].done(0)
        if self.kind == _MARK:
            _raise(self.board, self.w1)
            return TaskStep[Int].done(0)
        if self.kind == _DRAIN:
            return self._drain(io)
        return self._read_one(io)

    def _read_one(mut self, mut io: StepIo) -> TaskStep[Int]:
        var waited = False
        while True:
            var got = self.reg.value().try_read(io, Span(self.buf))
            if got.kind() == IO_READY:
                if self.kind == _READ_HOLD:
                    _raise(self.board, self.w1)
                    _wait_until(self.board, self.w2, Int32(1))
                return TaskStep[Int].done(Int(self.buf[0]))
            if got.kind() == IO_YIELD:
                return TaskStep[Int].yielded()
            if got.kind() != IO_WOULD_BLOCK:
                return TaskStep[Int].error(
                    String("read failed, errno ") + String(got.errno())
                )
            if self.kind == _EDGE and not waited:
                waited = True
                _raise(self.board, self.w1)
                _wait_until(self.board, self.w2, Int32(1))
            if self.reg.value().park_read(io, got):
                return TaskStep[Int].parked()
            _bump(self.board, self.base + _V_RETRIES)

    def _drain(mut self, mut io: StepIo) -> TaskStep[Int]:
        """Each step records the budget it starts with (base + 4). A step
        that finds no data parks. One that finds data reads until an
        operation reports something else, records what that was (base + 5)
        and yields. The step after it records the steps of the task whose
        base is `w1` (base + 6) and its own budget (base + 7), and finishes
        with the count of bytes read."""
        if self.yielded:
            _record(self.board, self.base + 6, _value(self.board, self.w1 + _V_STEPS))
            _record(self.board, self.base + 7, Int64(io.budget()))
            return TaskStep[Int].done(self.reads)
        _record(self.board, self.base + 4, Int64(io.budget()))
        while True:
            var got = self.reg.value().try_read(io, Span(self.buf))
            if got.kind() == IO_READY:
                self.reads += 1
                continue
            if got.kind() == IO_WOULD_BLOCK and self.reads == 0:
                if self.reg.value().park_read(io, got):
                    return TaskStep[Int].parked()
                continue
            _record(self.board, self.base + 5, Int64(got.kind()))
            self.yielded = True
            return TaskStep[Int].yielded()

    def __deinit__(deinit self):
        # The registration goes first: its descriptor belongs to the test,
        # which closes it only after this.
        _ = self.reg^


# -----------------------------------------------------------------------------
# Helpers.
# -----------------------------------------------------------------------------


def _runtime(
    workers: Int, max_registrations: Int
) raises -> WorkStealingRuntime[_IoProbe]:
    return WorkStealingRuntime[_IoProbe](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=max_registrations,
            max_tasks=16,
            worker_threads=Optional[Int](workers),
        )
    )


def _no_reg() -> Optional[Registration]:
    return Optional[Registration]()


def _reg(var reg: Registration) -> Optional[Registration]:
    return Optional[Registration](reg^)


def _send(fd: Int32, count: Int) raises:
    """Write `count` bytes, each its index mod 256 plus 1, to `fd`."""
    var bytes = List[UInt8](capacity=count)
    for i in range(count):
        bytes.append(UInt8((i % 255) + 1))
    var sent = 0
    while sent < count:
        var r = try_io_write(fd, Span(bytes)[sent:])
        assert_true(r.is_ready(), "the test's write must not block")
        sent += Int(r.value())


def _join(var handle: WorkStealingJoinHandle[_IoProbe]) raises -> Int:
    var outcome = handle^.join()
    assert_equal(outcome.kind(), OUTCOME_DONE)
    return outcome.take_value()


def _await_events(rt: WorkStealingRuntime[_IoProbe], above: Int):
    """Wait until the driver has dispatched more than `above` events."""
    while rt.metrics().driver_events <= above:
        cpu_pause()


def _await_parked(rt: WorkStealingRuntime[_IoProbe], count: Int):
    while rt.metrics().parked_workers != count:
        cpu_pause()


def _await_registrations(rt: WorkStealingRuntime[_IoProbe], count: Int):
    while rt.metrics().registrations != count:
        cpu_pause()


# -----------------------------------------------------------------------------
# The design's tests.
# -----------------------------------------------------------------------------


def test_task_finishes_when_its_starting_worker_is_held() raises:
    """A task parks on a socket read on worker B, then B is held in another
    task's step. The data arrives; the other worker polls the shared
    reactor, takes the task and runs it to its end while B is still held:
    the thread of its last step is not the held one, and the thread of its
    first step is."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(2, 4)
    var pair = unix_socketpair()
    var reactor = rt.reactor()

    # Hold worker A, so the reader can only start on worker B.
    var first_hold = rt.spawn(_IoProbe(_HOLD, board, _no_reg(), w1=0, w2=1, base=8))
    _wait_until(board, 0, Int32(1))
    var reader = rt.spawn(
        _IoProbe(_READ, board, _reg(reactor.register(pair.first.raw())), base=0)
    )
    while _value(board, _V_STEPS) < Int64(1) or rt.metrics().parked_workers < 1:
        cpu_pause()
    # Hold worker B, the only one free, in a step of its own.
    var second_hold = rt.spawn(_IoProbe(_HOLD, board, _no_reg(), w1=2, w2=3, base=4))
    _wait_until(board, 2, Int32(1))
    assert_equal(
        _value(board, _V_FIRST_THREAD), _value(board, 4 + _V_FIRST_THREAD)
    )
    # Free A, then the data comes.
    _raise(board, 1)
    _ = _join(first_hold^)
    _send(pair.second.raw(), 1)

    assert_equal(_join(reader^), 1)
    assert_equal(_value(board, _V_STEPS), Int64(2))
    assert_not_equal(
        _value(board, _V_LAST_THREAD), _value(board, 4 + _V_LAST_THREAD)
    )
    assert_equal(_word(board, 3), Int32(0))  # B was held all the while

    _raise(board, 3)
    _ = _join(second_hold^)
    _await_registrations(rt, 0)
    _ = rt^
    _ = pair^


def test_edge_between_eagain_and_park_is_not_lost() raises:
    """The descriptor becomes ready after the task's EAGAIN and before it
    parks, and the driver reads that edge in between. The park sees the
    readiness tick move, refuses to park, and the task reads the data in
    the same step: one refused park, no park, one step."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(2, 4)
    var pair = unix_socketpair()
    var reactor = rt.reactor()
    var reg = reactor.register(pair.first.raw())
    # Both workers park, one of them in the driver, which reads the edge of
    # the new registration (the socket is writable) before the task runs.
    _await_parked(rt, 2)
    _await_events(rt, 0)

    var task = rt.spawn(_IoProbe(_EDGE, board, _reg(reg^), w1=0, w2=1, base=0))
    _wait_until(board, 0, Int32(1))  # EAGAIN came; the task waits to park
    var before = rt.metrics().driver_events
    _send(pair.second.raw(), 1)
    _await_events(rt, before)  # the driver has read the edge of the data
    _raise(board, 1)

    assert_equal(_join(task^), 1)
    assert_equal(_value(board, _V_RETRIES), Int64(1))
    assert_equal(_value(board, _V_STEPS), Int64(1))
    _await_registrations(rt, 0)
    _ = rt^
    _ = pair^


def test_stale_event_after_entry_reuse_wakes_nothing() raises:
    """An entry is freed and taken again while an event for its old
    generation is in flight: the event is dropped, wakes no waiter, and
    leaves the readiness tick as it was. An event for the live generation
    wakes the waiter, and an event for an entry that is free wakes
    nothing."""
    var reactor = SharedReactor(max_registrations=2)
    var old_pair = unix_socketpair()
    var new_pair = unix_socketpair()

    var old_reg = reactor.register(old_pair.first.raw())
    var stale = old_reg.op_id()
    var index = old_reg._index
    _ = old_reg^  # freed: its generation moves on
    var reg = reactor.register(new_pair.first.raw())
    assert_equal(reg._index, index)  # the same entry, taken again
    assert_not_equal(reg.op_id(), stale)

    var io = StepIo()
    io._begin(UInt64(77))
    var buf = List[UInt8](length=1, fill=UInt8(0))
    var got = reg.try_read(io, Span(buf))
    assert_equal(got.kind(), IO_WOULD_BLOCK)
    assert_true(reg.park_read(io, got))

    var woken = List[UInt64]()
    assert_false(reactor._dispatch(UInt64(stale), READY_READ, woken))
    assert_equal(len(woken), 0)
    assert_equal(reg._tick(), got._tick)

    assert_true(reactor._dispatch(UInt64(reg.op_id()), READY_READ, woken))
    assert_equal(len(woken), 1)
    assert_equal(woken[0], UInt64(77))
    assert_not_equal(reg._tick(), got._tick)

    var live = reg.op_id()
    _ = reg^
    assert_false(reactor._dispatch(UInt64(live), READY_READ, woken))
    assert_equal(len(woken), 1)
    _ = old_pair^
    _ = new_pair^


def test_registration_table_full_raises() raises:
    """With `max_registrations` entries in use, the next registration
    raises `RegistrationLimitError`'s message and counts the refusal; the
    entries in use do not change. A freed entry is taken again. A
    descriptor the kernel refuses raises with its number and takes no
    entry. A `max_registrations` below 1 or above 2^24 is refused at
    start."""
    var rt = _runtime(1, 2)
    var reactor = rt.reactor()
    var p1 = unix_socketpair()
    var p2 = unix_socketpair()
    var p3 = unix_socketpair()
    var a = reactor.register(p1.first.raw())
    var b = reactor.register(p2.first.raw())

    var refused = String()
    try:
        _ = reactor.register(p3.first.raw())
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "work-stealing runtime: registration limit reached"
        " (max_registrations=2)",
    )
    assert_equal(String(RegistrationLimitError(2)), refused)
    var m = rt.metrics()
    assert_equal(m.registrations, 2)
    assert_equal(m.registration_refused, 1)

    _ = a^
    assert_equal(rt.metrics().registrations, 1)
    var c = reactor.register(p3.first.raw())
    assert_equal(rt.metrics().registrations, 2)

    _ = b^
    var bad = String()
    try:
        _ = reactor.register(Int32(-1))
    except e:
        bad = String(e)
    assert_true(
        bad.startswith("work-stealing runtime: registering descriptor -1 failed: "),
        bad,
    )
    m = rt.metrics()
    assert_equal(m.registrations, 1)
    assert_equal(m.registration_refused, 1)
    _ = c^
    _ = rt^

    var limits: List[Int] = [0, (1 << 24) + 1]
    for i in range(len(limits)):
        var msg = String()
        try:
            _ = _runtime(1, limits[i])
        except e:
            msg = String(e)
        assert_equal(
            msg,
            "work-stealing runtime: max_registrations must be in [1, 16777216]"
            " (max_registrations="
            + String(limits[i])
            + ")",
        )
    _ = p1^
    _ = p2^
    _ = p3^


def test_driver_is_handed_on_when_its_holder_runs_a_task() raises:
    """Two tasks park on two sockets and both workers park, one of them in
    the driver. Data for the first wakes it on the driver holder, which
    hands the driver on before it runs the task and is then held in it.
    Data for the second then comes: the other worker, now in the driver,
    reads it and runs the second task to its end while the first holds its
    worker."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(2, 4)
    var reactor = rt.reactor()
    var held_pair = unix_socketpair()
    var free_pair = unix_socketpair()
    var held = rt.spawn(
        _IoProbe(
            _READ_HOLD,
            board,
            _reg(reactor.register(held_pair.first.raw())),
            w1=0,
            w2=1,
            base=4,
        )
    )
    var other = rt.spawn(
        _IoProbe(_READ, board, _reg(reactor.register(free_pair.first.raw())), base=0)
    )
    while _value(board, _V_STEPS) < Int64(1) or _value(board, 4 + _V_STEPS) < Int64(1):
        cpu_pause()
    _await_parked(rt, 2)

    _send(held_pair.second.raw(), 1)
    _wait_until(board, 0, Int32(1))  # the first task holds its worker
    _send(free_pair.second.raw(), 1)

    assert_equal(_join(other^), 1)
    assert_equal(_value(board, _V_STEPS), Int64(2))
    assert_not_equal(
        _value(board, _V_LAST_THREAD), _value(board, 4 + _V_LAST_THREAD)
    )
    assert_equal(_word(board, 1), Int32(0))  # still held

    _raise(board, 1)
    assert_equal(_join(held^), 1)
    _await_registrations(rt, 0)
    _ = rt^
    _ = held_pair^
    _ = free_pair^


def test_cancel_of_parked_task_ends_it_and_frees_its_entries() raises:
    """A task parked on a socket read is cancelled from the test's thread:
    it runs once more with no step, its join gives CANCELLED, and its
    registration is freed with its body, so `registrations` goes back to 0.
    A cancel of a task that has finished leaves its outcome."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(2, 4)
    var reactor = rt.reactor()
    var pair = unix_socketpair()
    var task = rt.spawn(
        _IoProbe(_READ, board, _reg(reactor.register(pair.first.raw())), base=0)
    )
    while _value(board, _V_STEPS) < Int64(1):
        cpu_pause()
    _await_parked(rt, 2)
    assert_equal(rt.metrics().registrations, 1)

    task.cancel()
    var outcome = task^.join()
    assert_equal(outcome.kind(), OUTCOME_CANCELLED)
    assert_equal(_value(board, _V_STEPS), Int64(1))
    _await_registrations(rt, 0)
    assert_equal(rt.metrics().live_tasks, 0)

    var finished = rt.spawn(_IoProbe(_MARK, board, _no_reg(), w1=0, base=4))
    while not finished.is_finished():
        cpu_pause()
    finished.cancel()
    assert_equal(_join(finished^), 0)
    _ = rt^
    _ = pair^


def test_budget_forces_a_yield_after_128_ready_operations() raises:
    """A task whose socket always has data reads 128 times in one step; the
    129th read reports yield and the step returns YIELDED. The other task
    on the same worker's ring runs before the first goes on, the next step
    starts with a full budget, and `budget_yields` counts the one step that
    ran out.

    Both tasks park on their sockets first. The data for both comes while
    the one worker is held, so one poll of the driver puts both on that
    worker's ring, the reader first (epoll gives the events in the order
    they came)."""
    assert_equal(COOP_BUDGET, 128)
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(1, 2)
    var reactor = rt.reactor()
    var drain_pair = unix_socketpair()
    var other_pair = unix_socketpair()
    var drain = rt.spawn(
        _IoProbe(
            _DRAIN,
            board,
            _reg(reactor.register(drain_pair.first.raw())),
            w1=8,
            base=0,
        )
    )
    var other = rt.spawn(
        _IoProbe(_READ, board, _reg(reactor.register(other_pair.first.raw())), base=8)
    )
    while _value(board, _V_STEPS) < Int64(1) or _value(board, 8 + _V_STEPS) < Int64(1):
        cpu_pause()
    _await_parked(rt, 1)

    var gate = rt.spawn(_IoProbe(_HOLD, board, _no_reg(), w1=0, w2=1, base=12))
    _wait_until(board, 0, Int32(1))
    _send(drain_pair.second.raw(), 300)
    _send(other_pair.second.raw(), 1)
    _raise(board, 1)

    assert_equal(_join(drain^), 128)
    assert_equal(_value(board, 4), Int64(128))  # the reading step's budget
    assert_equal(_value(board, 5), Int64(IO_YIELD))  # the 129th read
    assert_equal(_value(board, 6), Int64(2))  # the other task finished first
    assert_equal(_value(board, 7), Int64(128))  # the budget is new again
    assert_equal(_value(board, _V_STEPS), Int64(3))
    assert_equal(_join(other^), 1)
    _ = _join(gate^)
    assert_equal(rt.metrics().workers[0].budget_yields, 1)
    _await_registrations(rt, 0)
    _ = rt^
    _ = drain_pair^
    _ = other_pair^


def main() raises:
    test_task_finishes_when_its_starting_worker_is_held()
    test_edge_between_eagain_and_park_is_not_lost()
    test_stale_event_after_entry_reuse_wakes_nothing()
    test_registration_table_full_raises()
    test_driver_is_handed_on_when_its_holder_runs_a_task()
    test_cancel_of_parked_task_ends_it_and_frees_its_entries()
    test_budget_forces_a_yield_after_128_ready_operations()
    print("PASS async_rt.work_stealing driver")
