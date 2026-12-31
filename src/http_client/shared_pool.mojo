# =============================================================================
# http_client.shared_pool — SharedPool, the connection pool of the
# work-stealing runtime
# =============================================================================
# docs/design/work_stealing_runtime.md, "Where generic code assumes a task
# stays on its worker". `PerCorePool` (pool.mojo) is single-thread access: a
# connection checked out on one thread is checked back in on the same
# thread. On `WorkStealingRuntime` a task's next step may run on another
# worker, and many tasks on many workers share one pool. `SharedPool` keeps
# the same rules (the `ConnectionPool` trait) behind one lock:
#
#   try_checkout   an idle connection of the key, newest first (READY); else
#                  NEEDS_DIAL while the key's connections, in use, idle and
#                  being dialed, are fewer than `max_conns_per_host`; else
#                  AT_CAPACITY. NEEDS_DIAL reserves the place it hands out:
#                  from that moment it counts as being dialed.
#   insert_dialed  the caller's dial succeeded: the reservation becomes a
#                  connection in use, and a dial is counted. With no
#                  reservation of the key it counts one more in use.
#   cancel_dial    the caller's dial failed: the reservation is given back.
#   checkin        back to the idle list; dropped when it is unhealthy or the
#                  key already has `max_idle_per_host` idle.
#   release_in_use the caller dropped a checked-out connection.
#   evict_idle     drops each idle connection unused for longer than the
#                  threshold.
#
# A handle is a share of the pool's state: `clone` gives another, and any
# thread or task may use its own. A connection checked out through one handle
# may be checked in through another, on another thread.
#
# Bounds. The pool holds the connections of at most `max_hosts` keys at a
# time, with at most `max_idle_per_host` idle each; every key's place and
# its idle list are made when the pool is made, and never grow. A key has
# at most `max_conns_per_host` connections in use, idle and being dialed
# while every dial is asked for with `try_checkout`: a reservation is taken
# under the lock, so two tasks that ask at once cannot both be told to dial
# the last one. A key's place is free again once it has no connection in
# use, idle or being dialed. A
# checkout or a dial for a new key when every place is taken raises with
# `PoolHostLimitError`'s message. There is no queue of waiters: a checkout
# at capacity returns AT_CAPACITY, and the caller decides.
#
# Locks. The lock is held only to move connections and counts; never across
# a system call. A connection the pool drops (unhealthy, past the idle cap,
# evicted, or of a key the pool does not hold) is dropped after the lock is
# released, because dropping it closes its socket.
# =============================================================================

from std.memory import ArcPointer, OwnedPointer
from std.memory.alloc import unsafe_alloc

from atomic_alias import AtomicI64
from containers.slab import Slab
from sync import SpinMutex

from http_client.pool import (
    CheckoutOutcome,
    ClientConn,
    ConnectionPool,
    PoolKey,
    PoolSizingKnobs,
)
from http_core.transport.io_stream import IoStream


struct PoolHostLimitError(Copyable, Movable, Writable):
    """Every place of a `SharedPool` holds another key's connections, so a
    connection of a new key has none."""

    var max_hosts: Int

    def __init__(out self, max_hosts: Int):
        self.max_hosts = max_hosts

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            "http_client: shared pool host limit reached (max_hosts=",
            self.max_hosts,
            ")",
        )


def _new_counter() -> OwnedPointer[AtomicI64]:
    var raw = unsafe_alloc[AtomicI64](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI64 that this function
    # alone holds; it is initialised once here and handed to the
    # OwnedPointer, which frees it. The cell is zeroed through its integer
    # storage, as the atomic is not movable.
    raw.unsafe_bitcast[Scalar[DType.int64]]().unsafe_write(Scalar[DType.int64](0))
    return OwnedPointer[AtomicI64](unsafe_from_raw_pointer=raw)


struct _Place[S: IoStream](Movable, Deinitable):
    """The connections of one key, or of none while `key` is empty."""

    var key: Optional[PoolKey]
    var idle: Slab[OwnedPointer[ClientConn[Self.S]]]
    var in_use: Int
    # Places handed out by NEEDS_DIAL whose dial is neither inserted nor
    # cancelled yet.
    var dialing: Int

    def __init__(out self, max_idle: Int):
        self.key = Optional[PoolKey]()
        self.idle = Slab[OwnedPointer[ClientConn[Self.S]]].with_capacity(max_idle)
        self.in_use = 0
        self.dialing = 0

    def holds(self, key: PoolKey) -> Bool:
        return Bool(self.key) and self.key.value() == key

    def total(self) -> Int:
        return self.in_use + self.idle.len() + self.dialing

    def is_empty(self) -> Bool:
        return self.total() == 0


struct _SharedPoolState[S: IoStream](Movable, Deinitable):
    """What every handle of one pool shares. Every size is fixed when it is
    made; `places` is touched only under `lock`."""

    var sizing: PoolSizingKnobs
    var max_hosts: Int
    var lock: SpinMutex
    var places: Slab[_Place[Self.S]]
    var dials: OwnedPointer[AtomicI64]

    def __init__(out self, sizing: PoolSizingKnobs, max_hosts: Int):
        self.sizing = sizing
        self.max_hosts = max_hosts
        self.lock = SpinMutex()
        self.places = Slab[_Place[Self.S]].with_capacity(max_hosts)
        for _ in range(max_hosts):
            self.places.append(_Place[Self.S](sizing.max_idle_per_host))
        self.dials = _new_counter()


def _find[S: IoStream](state: ArcPointer[_SharedPoolState[S]], key: PoolKey) -> Int:
    """The place that holds `key`, or -1. Under the lock."""
    for i in range(state[].max_hosts):
        if state[].places[i].holds(key):
            return i
    return -1


def _claim[S: IoStream](
    mut state: ArcPointer[_SharedPoolState[S]], key: PoolKey
) -> Int:
    """The place that holds `key`; else the first empty place, given to
    `key`; else -1. Under the lock."""
    var free = -1
    for i in range(state[].max_hosts):
        if state[].places[i].holds(key):
            return i
        if free < 0 and state[].places[i].is_empty():
            free = i
    if free >= 0:
        state[].places[free].key = Optional[PoolKey](key)
    return free


struct SharedPool[S: IoStream](ConnectionPool, Movable):
    """A connection pool that any thread or task may use, through its own
    handle (`clone`). The rules of `PerCorePool`, behind one lock, with a
    fixed number of keys (`max_hosts`)."""

    comptime Stream = Self.S

    var _state: ArcPointer[_SharedPoolState[Self.S]]

    def __init__(out self, sizing: PoolSizingKnobs, *, max_hosts: Int) raises:
        """A pool for the connections of at most `max_hosts` keys at a time,
        each with at most `sizing.max_conns_per_host` connections (in use,
        idle and being dialed) and
        `sizing.max_idle_per_host` of them idle, made now. Raises for a
        `max_hosts` below 1, a `max_conns_per_host` below 1, or a
        `max_idle_per_host` below 0."""
        if max_hosts < 1:
            raise Error(
                "http_client: SharedPool max_hosts must be at least 1 (max_hosts="
                + String(max_hosts)
                + ")"
            )
        if sizing.max_conns_per_host < 1 or sizing.max_idle_per_host < 0:
            raise Error(
                "http_client: SharedPool needs max_conns_per_host >= 1 and"
                + " max_idle_per_host >= 0 (max_conns_per_host="
                + String(sizing.max_conns_per_host)
                + ", max_idle_per_host="
                + String(sizing.max_idle_per_host)
                + ")"
            )
        self._state = ArcPointer[_SharedPoolState[Self.S]](
            _SharedPoolState[Self.S](sizing, max_hosts)
        )

    def __init__(out self, *, var state: ArcPointer[_SharedPoolState[Self.S]]):
        self._state = state^

    def clone(self) -> Self:
        """Another handle to this pool."""
        return Self(state=ArcPointer[_SharedPoolState[Self.S]](copy=self._state))

    def sizing(self) -> PoolSizingKnobs:
        return self._state[].sizing

    def max_hosts(self) -> Int:
        return self._state[].max_hosts

    # -- ConnectionPool -------------------------------------------------------

    def try_checkout(
        mut self, var key: PoolKey, now_us: Int
    ) raises -> CheckoutOutcome[Self.Stream]:
        """An idle connection of `key`, newest first (READY); else
        NEEDS_DIAL while the key has fewer than `max_conns_per_host`
        connections in use, idle and being dialed; else AT_CAPACITY.
        NEEDS_DIAL reserves the place it hands out, under the lock: it
        counts as being dialed until the caller gives it to `insert_dialed`
        (the dial succeeded) or to `cancel_dial` (it failed, on every
        failure path). Raises with `PoolHostLimitError`'s message when `key`
        has no place and none is free."""
        var dropped = Slab[OwnedPointer[ClientConn[Self.S]]]()
        var outcome = CheckoutOutcome[Self.S].at_capacity()
        var max_conns = self._state[].sizing.max_conns_per_host
        self._state[].lock.lock()
        var i = _claim(self._state, key)
        if i < 0:
            self._state[].lock.unlock()
            raise Error(String(PoolHostLimitError(self._state[].max_hosts)))
        ref place = self._state[].places[i]
        var found = False
        while place.idle.len() > 0 and not found:
            var popped = place.idle.pop()
            var conn = popped.take()
            if conn[].is_healthy():
                conn[].mark_used(now_us)
                place.in_use += 1
                outcome = CheckoutOutcome[Self.S].ready(conn^)
                found = True
            else:
                dropped.append(conn^)
        if not found:
            if place.total() < max_conns:
                place.dialing += 1
                outcome = CheckoutOutcome[Self.S].needs_dial()
        self._state[].lock.unlock()
        _ = dropped^
        return outcome^

    def insert_dialed(mut self, var key: PoolKey) raises:
        """Count a connection of `key` that the caller dialed and holds: it
        is in use, and one more dial. A place of `key` that NEEDS_DIAL
        reserved becomes this connection; with none reserved, it is one
        more in use, past `max_conns_per_host` if the key is at it. Raises
        as `try_checkout` does when `key` has no place and none is free."""
        self._state[].lock.lock()
        var i = _claim(self._state, key)
        if i < 0:
            self._state[].lock.unlock()
            raise Error(String(PoolHostLimitError(self._state[].max_hosts)))
        ref place = self._state[].places[i]
        if place.dialing > 0:
            place.dialing -= 1
        place.in_use += 1
        self._state[].lock.unlock()
        _ = self._state[].dials[].fetch_add(Int64(1))

    def checkin(
        mut self, var conn: OwnedPointer[ClientConn[Self.Stream]], now_us: Int
    ) raises:
        """Give back `conn`, checked out or dialed through any handle: it
        is no longer in use, and joins the idle list of its key with
        `now_us` as its last use. It is dropped instead when it is
        unhealthy, when its key already has `max_idle_per_host` idle, or
        when the pool holds no place for its key."""
        var dropped = Optional[OwnedPointer[ClientConn[Self.S]]]()
        var max_idle = self._state[].sizing.max_idle_per_host
        self._state[].lock.lock()
        var conn_key = conn[].key()
        var i = _find(self._state, conn_key)
        if i < 0:
            dropped = Optional[OwnedPointer[ClientConn[Self.S]]](conn^)
        else:
            ref place = self._state[].places[i]
            if place.in_use > 0:
                place.in_use -= 1
            if (
                not conn[].is_healthy()
                or place.idle.len() >= max_idle
            ):
                dropped = Optional[OwnedPointer[ClientConn[Self.S]]](conn^)
            else:
                conn[].mark_used(now_us)
                place.idle.append(conn^)
        self._state[].lock.unlock()
        _ = dropped^

    def cancel_dial(mut self, var key: PoolKey):
        """The dial of `key` that NEEDS_DIAL reserved a place for failed:
        give the place back, so the next `try_checkout` may be told to dial
        again. Call it on every path on which the dial did not reach
        `insert_dialed`, a raised error included. With no place of `key`
        reserved it changes nothing; it never raises."""
        self._state[].lock.lock()
        var i = _find(self._state, key)
        if i >= 0 and self._state[].places[i].dialing > 0:
            self._state[].places[i].dialing -= 1
        self._state[].lock.unlock()

    def release_in_use(mut self, var key: PoolKey):
        """A connection of `key` checked out or dialed was dropped by its
        holder: one fewer in use."""
        self._state[].lock.lock()
        var i = _find(self._state, key)
        if i >= 0 and self._state[].places[i].in_use > 0:
            self._state[].places[i].in_use -= 1
        self._state[].lock.unlock()

    def evict_idle(mut self, now_us: Int, idle_threshold_us: Int) -> Int:
        """Drop every idle connection whose last use is more than
        `idle_threshold_us` before `now_us`; the count dropped."""
        var dropped = Slab[OwnedPointer[ClientConn[Self.S]]]()
        self._state[].lock.lock()
        for p in range(self._state[].max_hosts):
            ref place = self._state[].places[p]
            var i = place.idle.len() - 1
            while i >= 0:
                if (now_us - place.idle[i][].last_used_us()) > idle_threshold_us:
                    dropped.append(place.idle.take_at(i))
                i -= 1
        self._state[].lock.unlock()
        var count = dropped.len()
        _ = dropped^
        return count

    # -- counts ---------------------------------------------------------------

    def note_dial(mut self):
        """Count a dial whose connection the pool does not keep (as
        `PerCorePool.note_dial`)."""
        _ = self._state[].dials[].fetch_add(Int64(1))

    def dials_total(self) -> Int:
        """The dials counted through every handle: `insert_dialed` and
        `note_dial`."""
        return Int(self._state[].dials[].load())

    def idle_count_for(self, key: PoolKey) -> Int:
        """The idle connections of `key`; 0 when the pool holds none."""
        return self._count(key, idle=True, in_use=False, dialing=False)

    def in_use_for(self, key: PoolKey) -> Int:
        """The connections of `key` in use; 0 when the pool holds none."""
        return self._count(key, idle=False, in_use=True, dialing=False)

    def dialing_for(self, key: PoolKey) -> Int:
        """The places of `key` that NEEDS_DIAL reserved and no
        `insert_dialed` or `cancel_dial` has given back yet."""
        return self._count(key, idle=False, in_use=False, dialing=True)

    def total_for(self, key: PoolKey) -> Int:
        """The connections of `key`, in use, idle and being dialed."""
        return self._count(key, idle=True, in_use=True, dialing=True)

    def hosts_held(self) -> Int:
        """The places that hold a key now: connections of it in use, idle
        or being dialed."""
        var state = ArcPointer[_SharedPoolState[Self.S]](copy=self._state)
        var n = 0
        state[].lock.lock()
        for i in range(state[].max_hosts):
            if not state[].places[i].is_empty():
                n += 1
        state[].lock.unlock()
        return n

    def _count(
        self, key: PoolKey, *, idle: Bool, in_use: Bool, dialing: Bool
    ) -> Int:
        var state = ArcPointer[_SharedPoolState[Self.S]](copy=self._state)
        var n = 0
        state[].lock.lock()
        var i = _find(state, key)
        if i >= 0:
            if idle:
                n += state[].places[i].idle.len()
            if in_use:
                n += state[].places[i].in_use
            if dialing:
                n += state[].places[i].dialing
        state[].lock.unlock()
        return n
