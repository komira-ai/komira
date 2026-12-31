# =============================================================================
# test_shared_pool.mojo — SharedPool: one pool for many tasks on many workers
# =============================================================================
# Step 12 of docs/design/work_stealing_runtime.md, "Order of work". A
# `SharedPool` keeps `PerCorePool`'s rules behind one lock, so a connection
# checked out on one worker may be checked in on another, by another task,
# through another handle.
#
# A connection is a `ClientConn` over a `ScriptedStream` (no socket); its
# identity is the length of its read script, which nothing here reads from.
# No test reads a clock or sleeps: the pool's `now_us` is a number the test
# passes, and a test forces its schedule with words that the steps raise and
# wait on. A step that waits on a word holds its worker.
# =============================================================================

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

from atomic_alias import AtomicI32, AtomicI64
from containers.slab import Slab
from libc.posix import _thread_self

from async_rt.runtime.wake_primitives import (
    wait_on_address,
    wake_all_by_address,
)
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingJoinHandle,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_DONE,
    OUTCOME_ERR,
    StealableTask,
    TaskStep,
)
from http_client.pool import (
    CHECKOUT_AT_CAPACITY,
    CHECKOUT_NEEDS_DIAL,
    ClientConn,
    PoolKey,
    PoolSizingKnobs,
    VERIFY_PEER,
    VERIFY_SKIP,
)
from http_client.shared_pool import PoolHostLimitError, SharedPool
from http_core.transport.scripted import ScriptedStream


comptime _Conn = OwnedPointer[ClientConn[ScriptedStream]]
comptime _Pool = SharedPool[ScriptedStream]


def _key() -> PoolKey:
    return PoolKey.http(String("pool.test"), UInt16(80))


def _other_key() -> PoolKey:
    return PoolKey.http(String("other.test"), UInt16(80))


def _conn(key: PoolKey, id: Int) -> _Conn:
    """A connection of `key` whose identity is `id` (at least 1)."""
    var script = List[UInt8](length=id, fill=UInt8(0))
    var stream = ScriptedStream.from_read_script(script^)
    return _Conn(ClientConn[ScriptedStream].new(stream^, key, 0))


def _id(conn: _Conn) -> Int:
    return conn[].stream_ref().read_remaining()


def _sizing(max_conns: Int, max_idle: Int) -> PoolSizingKnobs:
    var s = PoolSizingKnobs.defaults()
    s.max_conns_per_host = max_conns
    s.max_idle_per_host = max_idle
    return s


def _pool(max_conns: Int, max_idle: Int, max_hosts: Int) raises -> _Pool:
    return _Pool(_sizing(max_conns, max_idle), max_hosts=max_hosts)


def _checkout_id(mut pool: _Pool, key: PoolKey) raises -> Int:
    """Check out a connection of `key` that must be ready; its identity. The
    connection is dropped, so the caller releases it."""
    var got = pool.try_checkout(key, 0)
    assert_true(got.is_ready())
    var conn = got.take_conn()
    return _id(conn)


def _message(e: Error) -> String:
    return String(e)


def _refused_dial() raises -> _Conn:
    """A dial whose connect is refused."""
    raise Error("connect refused")


# -----------------------------------------------------------------------------
# A board of words the steps raise and wait on.
# -----------------------------------------------------------------------------


def _new_word() -> OwnedPointer[AtomicI32]:
    var raw = unsafe_alloc[AtomicI32](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI32 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it. The cell is zeroed through its integer storage, as
    # the atomic is not movable.
    raw.unsafe_bitcast[Scalar[DType.int32]]().unsafe_write(Scalar[DType.int32](0))
    return OwnedPointer[AtomicI32](unsafe_from_raw_pointer=raw)


def _new_count() -> OwnedPointer[AtomicI64]:
    var raw = unsafe_alloc[AtomicI64](1)
    # SAFETY: as `_new_word`: a fresh allocation of one AtomicI64 that this
    # function alone holds, handed to the OwnedPointer, zeroed through its
    # integer storage.
    raw.unsafe_bitcast[Scalar[DType.int64]]().unsafe_write(Scalar[DType.int64](0))
    return OwnedPointer[AtomicI64](unsafe_from_raw_pointer=raw)


struct _Board(Movable, Deinitable):
    var words: List[OwnedPointer[AtomicI32]]
    # One per connection identity: how many tasks hold it now.
    var held: List[OwnedPointer[AtomicI64]]
    # A second holder seen; the next identity to dial; rounds finished.
    var overlaps: OwnedPointer[AtomicI64]
    var next_id: OwnedPointer[AtomicI64]
    var rounds: OwnedPointer[AtomicI64]

    def __init__(out self, ids: Int):
        self.words = List[OwnedPointer[AtomicI32]](capacity=4)
        for _ in range(4):
            self.words.append(_new_word())
        self.held = List[OwnedPointer[AtomicI64]](capacity=ids + 1)
        for _ in range(ids + 1):
            self.held.append(_new_count())
        self.overlaps = _new_count()
        self.next_id = _new_count()
        self.rounds = _new_count()


def _raise(mut board: ArcPointer[_Board], w: Int):
    _ = board[].words[w][].fetch_add(Int32(1))
    _ = wake_all_by_address(board[].words[w][])


def _wait_until(mut board: ArcPointer[_Board], w: Int, value: Int32):
    while True:
        var cur = board[].words[w][].load()
        if cur >= value:
            return
        _ = wait_on_address(board[].words[w][], expected=cur)


def _thread_id() -> Int64:
    """The calling thread's `pthread_self()`, as an identity only."""
    return Int64(_thread_self())


# -----------------------------------------------------------------------------
# The task body.
# -----------------------------------------------------------------------------


comptime _HOLD = 0  # raise `w1`, wait until `w2` holds 1, finish
comptime _CHECKOUT = 1  # check a connection out; finish with it
comptime _CHECKIN = 2  # check its connection in; finish
comptime _CHURN = 3  # `rounds` times: check out (or dial) and check in
comptime _ASK = 4  # ask for a connection (holding as `_HOLD` when `hold`), dial what it was told to
comptime _DIAL_FAILS = 5  # ask; the dial it is told to make raises: give the place back


struct _End(Movable):
    var conn: Optional[_Conn]
    var thread: Int64
    # What `try_checkout` answered an `_ASK` task.
    var answer: UInt8

    def __init__(
        out self, var conn: Optional[_Conn], thread: Int64, answer: UInt8 = 0
    ):
        self.conn = conn^
        self.thread = thread
        self.answer = answer


struct _PoolTask(StealableTask):
    comptime Output = _End

    var kind: Int
    var board: ArcPointer[_Board]
    var pool: _Pool
    var conn: Optional[_Conn]
    var w1: Int
    var w2: Int
    var rounds: Int
    var hold: Bool

    def __init__(
        out self,
        kind: Int,
        board: ArcPointer[_Board],
        pool: _Pool,
        var conn: Optional[_Conn] = None,
        w1: Int = 0,
        w2: Int = 0,
        rounds: Int = 0,
        hold: Bool = False,
    ):
        self.kind = kind
        self.board = ArcPointer[_Board](copy=board)
        self.pool = pool.clone()
        self.conn = conn^
        self.w1 = w1
        self.w2 = w2
        self.rounds = rounds
        self.hold = hold

    def step(mut self, mut io: StepIo) -> TaskStep[_End]:
        try:
            return self._step()
        except e:
            return TaskStep[_End].error(String(e))

    def _step(mut self) raises -> TaskStep[_End]:
        if self.kind == _HOLD:
            _raise(self.board, self.w1)
            _wait_until(self.board, self.w2, Int32(1))
            return TaskStep[_End].done(_End(None, _thread_id()))
        if self.kind == _CHECKOUT:
            var got = self.pool.try_checkout(_key(), 1)
            if not got.is_ready():
                return TaskStep[_End].error(String("no idle connection"))
            return TaskStep[_End].done(_End(got.take_conn(), _thread_id()))
        if self.kind == _CHECKIN:
            self.pool.checkin(self.conn.take(), 2)
            return TaskStep[_End].done(_End(None, _thread_id()))
        if self.kind == _ASK:
            var got = self.pool.try_checkout(_key(), 0)
            var answer = got.state()
            if self.hold:
                _raise(self.board, self.w1)
                _wait_until(self.board, self.w2, Int32(1))
            if got.is_needs_dial():
                self.pool.insert_dialed(_key())
            return TaskStep[_End].done(_End(None, _thread_id(), answer))
        if self.kind == _DIAL_FAILS:
            var got = self.pool.try_checkout(_key(), 0)
            if not got.is_needs_dial():
                return TaskStep[_End].error(String("not told to dial"))
            try:
                var conn = _refused_dial()
                self.pool.insert_dialed(_key())
                self.pool.checkin(conn^, 0)
            except e:
                self.pool.cancel_dial(_key())
                raise e^
            return TaskStep[_End].done(_End(None, _thread_id()))
        while self.rounds > 0:
            var got = self.pool.try_checkout(_key(), 0)
            if got.is_at_capacity():
                return TaskStep[_End].yielded()
            var conn: _Conn
            if got.is_ready():
                conn = got.take_conn()
            else:
                self.pool.insert_dialed(_key())
                var dialed = Int(self.board[].next_id[].fetch_add(Int64(1))) + 1
                conn = _conn(_key(), dialed)
            var id = _id(conn)
            if self.board[].held[id][].fetch_add(Int64(1)) != Int64(0):
                _ = self.board[].overlaps[].fetch_add(Int64(1))
            _ = self.board[].held[id][].fetch_sub(Int64(1))
            self.pool.checkin(conn^, 0)
            self.rounds -= 1
            _ = self.board[].rounds[].fetch_add(Int64(1))
        return TaskStep[_End].done(_End(None, _thread_id()))


def _runtime(workers: Int) raises -> WorkStealingRuntime[_PoolTask]:
    return WorkStealingRuntime[_PoolTask](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=16,
            worker_threads=Optional[Int](workers),
        )
    )


def _join(var handle: WorkStealingJoinHandle[_PoolTask]) raises -> _End:
    var outcome = handle^.join()
    assert_equal(outcome.kind(), OUTCOME_DONE, outcome.message())
    return outcome.take_value()


# -----------------------------------------------------------------------------
# The tests.
# -----------------------------------------------------------------------------


def test_conn_checked_out_on_one_worker_is_checked_in_on_another() raises:
    """One task checks a connection out on worker B; another task, through
    its own handle, checks it in on worker A. The pool then holds it idle
    and nothing in use, and the next checkout gets that same connection."""
    var board = ArcPointer[_Board](_Board(1))
    var pool = _pool(4, 4, 1)
    pool.insert_dialed(_key())
    pool.checkin(_conn(_key(), 7), 0)
    var rt = _runtime(2)

    # Hold worker A, so the checkout can run only on worker B.
    var hold_a = rt.spawn(_PoolTask(_HOLD, board, pool, w1=0, w2=1))
    _wait_until(board, 0, Int32(1))
    var out = _join(rt.spawn(_PoolTask(_CHECKOUT, board, pool)))
    assert_equal(_id(out.conn.value()), 7)
    assert_equal(pool.in_use_for(_key()), 1)
    assert_equal(pool.idle_count_for(_key()), 0)

    # Hold B, free A: the checkin can run only on worker A.
    var hold_b = rt.spawn(_PoolTask(_HOLD, board, pool, w1=2, w2=3))
    _wait_until(board, 2, Int32(1))
    _raise(board, 1)
    var held_a = _join(hold_a^)
    var back = _join(
        rt.spawn(_PoolTask(_CHECKIN, board, pool, conn=out.conn.take()))
    )
    assert_not_equal(back.thread, out.thread)
    assert_equal(back.thread, held_a.thread)

    assert_equal(pool.in_use_for(_key()), 0)
    assert_equal(pool.idle_count_for(_key()), 1)
    assert_equal(pool.dials_total(), 1)
    assert_equal(_checkout_id(pool, _key()), 7)
    _raise(board, 3)
    _ = _join(hold_b^)
    _ = rt^


def test_concurrent_tasks_never_hold_one_conn_at_once() raises:
    """Eight tasks on four workers each check a connection out (or dial
    one) and check it in, 200 times. No connection is ever held by two
    tasks at once, every round finishes, and at the end the pool holds
    nothing in use, no more idle than its cap, and one dial for each
    connection made."""
    comptime TASKS = 8
    comptime ROUNDS = 200
    var board = ArcPointer[_Board](_Board(TASKS * ROUNDS))
    var pool = _pool(4, 4, 1)
    var rt = _runtime(4)
    var handles = Slab[WorkStealingJoinHandle[_PoolTask]].with_capacity(TASKS)
    for _ in range(TASKS):
        handles.append(rt.spawn(_PoolTask(_CHURN, board, pool, rounds=ROUNDS)))
    for _ in range(TASKS):
        _ = _join(handles.take_at(0))

    assert_equal(board[].overlaps[].load(), Int64(0))
    assert_equal(board[].rounds[].load(), Int64(TASKS * ROUNDS))
    assert_equal(pool.in_use_for(_key()), 0)
    assert_true(pool.idle_count_for(_key()) <= 4)
    assert_true(pool.idle_count_for(_key()) >= 1)
    assert_equal(pool.dials_total(), Int(board[].next_id[].load()))
    _ = rt^


def test_two_tasks_asking_at_once_on_two_workers_get_one_dial() raises:
    """At `max_conns_per_host = 1`, a task on one worker asks for a
    connection of a key and is told to dial; before its dial is inserted, a
    task on the other worker asks for the same key. The second is told
    AT_CAPACITY, not to dial: the place handed to the first counts from the
    moment it was handed out. Once the first inserts its dial, the key has
    one connection, in use, and the pool counts one dial."""
    var board = ArcPointer[_Board](_Board(1))
    var pool = _pool(1, 1, 1)
    var rt = _runtime(2)

    # The first asks, then holds its worker until word 1.
    var first = rt.spawn(_PoolTask(_ASK, board, pool, w1=0, w2=1, hold=True))
    _wait_until(board, 0, Int32(1))
    # So the second can run only on the other worker.
    var second = _join(rt.spawn(_PoolTask(_ASK, board, pool)))
    _raise(board, 1)
    var first_end = _join(first^)

    assert_not_equal(second.thread, first_end.thread)
    assert_equal(first_end.answer, CHECKOUT_NEEDS_DIAL)
    assert_equal(second.answer, CHECKOUT_AT_CAPACITY)
    assert_equal(pool.total_for(_key()), 1)
    assert_equal(pool.in_use_for(_key()), 1)
    assert_equal(pool.dials_total(), 1)
    _ = rt^


def test_a_key_told_to_dial_keeps_its_place() raises:
    """With one place, a key told to dial holds it until its dial is
    inserted: a checkout for another key in the meantime raises with
    `PoolHostLimitError`'s message, and the dial is then inserted in the
    place it was given."""
    var pool = _pool(1, 1, 1)
    assert_true(pool.try_checkout(_key(), 0).is_needs_dial())
    assert_equal(pool.hosts_held(), 1)
    var got = String()
    try:
        _ = pool.try_checkout(_other_key(), 0)
    except e:
        got = _message(e)
    assert_equal(got, "http_client: shared pool host limit reached (max_hosts=1)")
    pool.insert_dialed(_key())
    assert_equal(pool.in_use_for(_key()), 1)
    assert_equal(pool.total_for(_other_key()), 0)


def test_a_dial_that_raises_on_a_worker_gives_its_place_back() raises:
    """At `max_conns_per_host = 1`, a task told to dial whose dial raises
    gives its place back with `cancel_dial` on that error path. Twice in a
    row, the next task is told to dial again, not AT_CAPACITY; when a dial
    then succeeds the key has its one connection."""
    var board = ArcPointer[_Board](_Board(1))
    var pool = _pool(1, 1, 1)
    var rt = _runtime(2)
    for _ in range(2):
        var failed = rt.spawn(_PoolTask(_DIAL_FAILS, board, pool))
        var outcome = failed^.join()
        assert_equal(outcome.kind(), OUTCOME_ERR)
        assert_equal(outcome.message(), "connect refused")
        assert_equal(pool.dialing_for(_key()), 0)
        assert_equal(pool.total_for(_key()), 0)
        assert_equal(pool.hosts_held(), 0)
    var ok = _join(rt.spawn(_PoolTask(_ASK, board, pool)))
    assert_equal(ok.answer, CHECKOUT_NEEDS_DIAL)
    assert_equal(pool.in_use_for(_key()), 1)
    assert_equal(pool.total_for(_key()), 1)
    assert_equal(pool.dials_total(), 1)
    _ = rt^


def test_cancel_dial_gives_back_only_a_reserved_place() raises:
    """A reservation counts toward the key's connections and holds its
    place (`dialing_for`, `total_for`, `hosts_held`); `cancel_dial` gives it
    back, and the place is then free for another key. With nothing
    reserved, `cancel_dial` frees no connection in use, and for a key the
    pool holds no place for it changes nothing."""
    var pool = _pool(2, 1, 1)
    assert_true(pool.try_checkout(_key(), 0).is_needs_dial())
    assert_true(pool.try_checkout(_key(), 0).is_needs_dial())
    assert_equal(pool.dialing_for(_key()), 2)
    assert_equal(pool.total_for(_key()), 2)
    assert_equal(pool.in_use_for(_key()), 0)
    assert_true(pool.try_checkout(_key(), 0).is_at_capacity())
    pool.insert_dialed(_key())
    assert_equal(pool.dialing_for(_key()), 1)
    assert_equal(pool.in_use_for(_key()), 1)
    pool.cancel_dial(_key())
    assert_equal(pool.dialing_for(_key()), 0)
    assert_equal(pool.total_for(_key()), 1)
    pool.cancel_dial(_key())  # nothing reserved: the one in use stays
    assert_equal(pool.in_use_for(_key()), 1)
    pool.cancel_dial(_other_key())  # no place for it
    assert_equal(pool.total_for(_other_key()), 0)

    pool.release_in_use(_key())
    assert_true(pool.try_checkout(_key(), 0).is_needs_dial())
    assert_equal(pool.hosts_held(), 1)
    pool.cancel_dial(_key())
    assert_equal(pool.hosts_held(), 0)
    assert_true(pool.try_checkout(_other_key(), 0).is_needs_dial())
    assert_equal(pool.dialing_for(_other_key()), 1)


def test_clones_share_one_pool() raises:
    """What one handle does, every clone sees: a dial, a checkin, a
    checkout and a dial counted outside the pool."""
    var a = _pool(4, 4, 2)
    var b = a.clone()
    a.insert_dialed(_key())
    assert_equal(b.dials_total(), 1)
    assert_equal(b.in_use_for(_key()), 1)
    b.checkin(_conn(_key(), 3), 0)
    assert_equal(a.idle_count_for(_key()), 1)
    assert_equal(a.in_use_for(_key()), 0)
    assert_equal(_checkout_id(a, _key()), 3)
    b.note_dial()
    assert_equal(a.dials_total(), 2)
    assert_equal(b.max_hosts(), 2)
    assert_equal(b.sizing().max_conns_per_host, 4)


def test_checkout_follows_the_per_core_pool_rules() raises:
    """`PerCorePool`'s rules: an empty key needs a dial; in use and idle
    together are capped by `max_conns_per_host`; past `max_idle_per_host` a
    checkin is dropped; the newest idle connection goes out first; an
    unhealthy connection is dropped; keys that differ only in their verify
    mode are kept apart."""
    var pool = _pool(3, 2, 2)
    assert_true(pool.try_checkout(_key(), 0).is_needs_dial())
    for _ in range(3):
        pool.insert_dialed(_key())
    assert_equal(pool.in_use_for(_key()), 3)
    assert_true(pool.try_checkout(_key(), 0).is_at_capacity())

    pool.checkin(_conn(_key(), 1), 0)
    pool.checkin(_conn(_key(), 2), 0)
    pool.checkin(_conn(_key(), 3), 0)  # past the idle cap: dropped
    assert_equal(pool.idle_count_for(_key()), 2)
    assert_equal(pool.total_for(_key()), 2)
    assert_equal(_checkout_id(pool, _key()), 2)
    assert_equal(_checkout_id(pool, _key()), 1)
    assert_equal(pool.in_use_for(_key()), 2)
    assert_true(pool.try_checkout(_key(), 0).is_needs_dial())

    var sick = _conn(_key(), 4)
    sick[].mark_unhealthy()
    pool.checkin(sick^, 0)
    assert_equal(pool.in_use_for(_key()), 1)
    assert_equal(pool.idle_count_for(_key()), 0)

    var peer = PoolKey.https(String("pool.test"), UInt16(443), VERIFY_PEER)
    var skip = PoolKey.https(String("pool.test"), UInt16(443), VERIFY_SKIP)
    var pool2 = _pool(1, 1, 2)
    pool2.insert_dialed(peer)
    pool2.checkin(_conn(peer, 5), 0)
    assert_true(pool2.try_checkout(skip, 0).is_needs_dial())
    assert_equal(_checkout_id(pool2, peer), 5)


def test_a_new_host_past_max_hosts_raises_pool_host_limit_error() raises:
    """With every place holding another key's connections, a checkout and
    a dial for a new key raise with the full message and change nothing. A
    place whose key has nothing in use or idle is free again. A checkin for
    a key the pool holds no place for is dropped."""
    var pool = _pool(2, 2, 1)
    pool.insert_dialed(_other_key())
    var want = String(PoolHostLimitError(1))
    assert_equal(want, "http_client: shared pool host limit reached (max_hosts=1)")

    var got = String()
    try:
        _ = pool.try_checkout(_key(), 0)
    except e:
        got = _message(e)
    assert_equal(got, want)
    got = String()
    try:
        pool.insert_dialed(_key())
    except e:
        got = _message(e)
    assert_equal(got, want)
    assert_equal(pool.in_use_for(_other_key()), 1)
    assert_equal(pool.total_for(_key()), 0)
    assert_equal(pool.dials_total(), 1)
    assert_equal(pool.hosts_held(), 1)

    pool.checkin(_conn(_key(), 1), 0)  # no place for its key: dropped
    assert_equal(pool.total_for(_key()), 0)
    assert_equal(pool.in_use_for(_other_key()), 1)

    pool.release_in_use(_other_key())
    assert_equal(pool.hosts_held(), 0)
    assert_true(pool.try_checkout(_key(), 0).is_needs_dial())
    pool.insert_dialed(_key())
    assert_equal(pool.in_use_for(_key()), 1)
    assert_equal(pool.total_for(_other_key()), 0)
    assert_equal(pool.hosts_held(), 1)


def test_evict_idle_drops_only_conns_idle_past_the_threshold() raises:
    """`evict_idle` drops an idle connection whose last use is more than the
    threshold ago, keeps one exactly at it and one newer, and leaves the
    connections in use alone."""
    var pool = _pool(4, 4, 1)
    for _ in range(3):
        pool.insert_dialed(_key())
    pool.checkin(_conn(_key(), 1), 100)
    pool.checkin(_conn(_key(), 2), 200)
    assert_equal(pool.evict_idle(300, 150), 1)  # 200 > 150: id 1 goes
    assert_equal(pool.idle_count_for(_key()), 1)
    assert_equal(pool.evict_idle(350, 150), 0)  # exactly 150: kept
    assert_equal(pool.in_use_for(_key()), 1)
    assert_equal(_checkout_id(pool, _key()), 2)
    assert_equal(pool.evict_idle(10_000, 0), 0)  # nothing idle


def test_release_in_use_frees_room_for_a_dial() raises:
    """A dropped checked-out connection, given back with `release_in_use`,
    makes room for a dial; releasing with nothing in use, or a key the pool
    holds no place for, changes nothing."""
    var pool = _pool(1, 1, 1)
    pool.insert_dialed(_key())
    assert_true(pool.try_checkout(_key(), 0).is_at_capacity())
    pool.release_in_use(_key())
    assert_equal(pool.in_use_for(_key()), 0)
    assert_true(pool.try_checkout(_key(), 0).is_needs_dial())
    pool.release_in_use(_key())
    assert_equal(pool.in_use_for(_key()), 0)
    pool.release_in_use(_other_key())
    assert_equal(pool.total_for(_other_key()), 0)


def test_shared_pool_refuses_sizes_it_cannot_hold() raises:
    """`max_hosts` below 1, `max_conns_per_host` below 1 and
    `max_idle_per_host` below 0 are refused, each with the full message;
    `max_idle_per_host` 0 is a pool that keeps nothing idle."""
    var got = String()
    try:
        _ = _pool(1, 1, 0)
    except e:
        got = _message(e)
    assert_equal(got, "http_client: SharedPool max_hosts must be at least 1 (max_hosts=0)")
    got = String()
    try:
        _ = _pool(0, 1, 1)
    except e:
        got = _message(e)
    assert_equal(
        got,
        "http_client: SharedPool needs max_conns_per_host >= 1 and"
        + " max_idle_per_host >= 0 (max_conns_per_host=0, max_idle_per_host=1)",
    )
    got = String()
    try:
        _ = _pool(1, -1, 1)
    except e:
        got = _message(e)
    assert_equal(
        got,
        "http_client: SharedPool needs max_conns_per_host >= 1 and"
        + " max_idle_per_host >= 0 (max_conns_per_host=1, max_idle_per_host=-1)",
    )
    var none_idle = _pool(1, 0, 1)
    none_idle.insert_dialed(_key())
    none_idle.checkin(_conn(_key(), 1), 0)
    assert_equal(none_idle.total_for(_key()), 0)
    assert_false(none_idle.try_checkout(_key(), 0).is_ready())


def main() raises:
    test_conn_checked_out_on_one_worker_is_checked_in_on_another()
    test_concurrent_tasks_never_hold_one_conn_at_once()
    test_two_tasks_asking_at_once_on_two_workers_get_one_dial()
    test_a_key_told_to_dial_keeps_its_place()
    test_a_dial_that_raises_on_a_worker_gives_its_place_back()
    test_cancel_dial_gives_back_only_a_reserved_place()
    test_clones_share_one_pool()
    test_checkout_follows_the_per_core_pool_rules()
    test_a_new_host_past_max_hosts_raises_pool_host_limit_error()
    test_evict_idle_drops_only_conns_idle_past_the_threshold()
    test_release_in_use_frees_room_for_a_dial()
    test_shared_pool_refuses_sizes_it_cannot_hold()
    print("PASS http_client shared_pool")
