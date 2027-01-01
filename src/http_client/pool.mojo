# =============================================================================
# src/http_client/pool.mojo — Connection pool
# =============================================================================
#
# This file ships the connection-pool surface:
#   * `PoolKey` — 5-field identity (scheme + host + port + verify_mode +
#     negotiated_alpn).
#   * `ClientConn[S: IoStream]` — per-connection state owned by the pool.
#   * `ConnectionPool` — trait (associated `Stream` type) for the pool surface.
#   * `PerCorePool[S: IoStream]` — per-pthread, lock-free conformer.
#     The other conformer, `SharedPool`, is in shared_pool.mojo.
#   * `PendingCheckout[S: IoStream]` — late-binding race handle.
#   * `DialCancelledError` — what a waiter's `await_conn` raises when a
#     cancelled dial freed a place instead of a connection.
#   * `PoolSizingKnobs` — POD config (max_conns_per_host / max_idle_per_host /
#     idle_threshold_us / recv_ring_size).
#
# Where each is defined: the sentinels, `PoolKey` and `PoolSizingKnobs` in
# pool_key.mojo (§1-§3); `ClientConn`, `PendingCheckout`,
# `DialCancelledError`, the bucket and `CheckoutOutcome` in pool_conn.mojo
# (§4-§6); the trait, `PerCorePool` and `CheckoutOrPendingOutcome` here
# (§7-§8). This file imports the other two, so every name above is
# importable from `http_client.pool`.
#
# Design:
#   * The pool is runtime-model-dependent. PerCorePool is the
#     critical path; on a work-stealing runtime the client holds a
#     `SharedPool` (shared_pool.mojo: one lock, any thread) instead.
#   * Per-pthread, lock-free — every operation is single-thread access
#     under PerCoreAsync. ClientConn is non-Copyable (owns an fd via
#     TcpStream / TlsStream), so the buckets are Slab-backed.
#   * PoolKey carries `verify_mode` — a connection
#     opened with verify=true MUST NEVER be returned to a checkout
#     expecting verify=false (silent security downgrade).
#   * PendingCheckout is the late-binding race winner — backed by
#     `SelectFirstNotify` from `async_rt.sync.select`.
#
# Why ClientConn is parametric on `S: IoStream`:
#   The same pool shape works for KernelTcpConnector.Stream (production),
#   ScriptedConnector.Stream (tests), and TlsConnector[
#   KernelTcpConnector].Stream (HTTPS). Single-trait monomorphization
#   per call site; ZERO fn-ptr indirection per the zero-`blr` rule.
#
# Why ConnectionPool is a trait with `comptime Stream: IoStream`:
#   A `trait ConnectionPool[RT: Runtime]` with a `PerCorePool` conformer
#   was the starting point. Empirical Mojo 1.0.0b1 finding: the cleanest shape is a trait that carries
#   the Stream as an associated type — single-pool-instance per Stream
#   type, no RT parameter on the trait itself. The RT.RUNTIME_MODEL
#   selection happens at the consumer: `HttpClient`'s generic methods pick
#   its `SharedPool` with `comptime if RT.RUNTIME_MODEL ==
#   MODEL_WORK_STEALING`, and its `PerCorePool` otherwise
#   (client.mojo, `_note_h1_dial`).
#
# Pointer discipline:
#   * ZERO Pointer in any signature.
#   * ZERO wildcard origins.
#   * ZERO `unsafe_from_address`.
#   * ZERO `take_pointee` (the `swap` / Optional.take / OwnedPointer.into_inner
#     patterns suffice).
#   * ZERO ArcPointer (the one ArcPointer in this slot's surface lives
#     INSIDE SelectFirstNotify — we consume the handle, never the inner
#     Arc).
#   * ZERO additive parallel API.
#   * Pointer audit: ClientConn[S] owns a heap-owning S field
#     (TcpStream / TlsStream); IF stored in a byte-slab via wildcard
#     origin, this is the stale-pointer shape. We use Slab[OwnedPointer[ClientConn[S]]]
#     — OwnedPointer is the stable heap handle the slab cannot defeat
#     lifetime-tracking on. specifically
#     specifies this shape.
# =============================================================================

from std.memory import ArcPointer, OwnedPointer

from containers.slab import Slab

from async_rt.sync.select import SelectFirstNotify

from http_client.clock import Clock
from http_client.pool_conn import (
    CHECKOUT_AT_CAPACITY,
    CHECKOUT_NEEDS_DIAL,
    CHECKOUT_READY,
    CheckoutOutcome,
    ClientConn,
    DialCancelledError,
    PendingCheckout,
    _PendingCheckoutShared,
    _PoolBucket,
)
from http_client.pool_key import (
    ALPN_H1,
    ALPN_H2,
    ALPN_UNKNOWN,
    PoolKey,
    PoolSizingKnobs,
    SCHEME_HTTP,
    SCHEME_HTTPS,
    VERIFY_PEER,
    VERIFY_SKIP,
)
from http_core.transport.io_stream import IoStream


# =============================================================================
# §7 — ConnectionPool trait + PerCorePool[S] conformer
# =============================================================================
#
# The trait surface — `try_checkout` returns a CheckoutOutcome; `checkin`
# takes a conn back. `insert_dialed` adds a freshly-dialed conn. The
# race API (`checkout_or_pending`) wraps the trait surface with the
# SelectFirstNotify-backed PendingCheckout.
#
# Why not a parametric `[RT: Runtime]` on the trait: the comptime
# selection happens at the consumer, with `comptime if RT.RUNTIME_MODEL ==
# MODEL_WORK_STEALING` in `HttpClient`'s generic methods (client.mojo,
# `_note_h1_dial`) — the trait itself stays minimal.


trait ConnectionPool(Movable, Deinitable):
    """Connection-pool surface. Conformers: PerCorePool,
    SharedPool.

    Associated type `Stream`: the IoStream type buckets store. One
    pool instance = one Stream type;'s HTTPS path constructs a
    second pool instance bound to TlsConnector[KernelTcpConnector].Stream.

    Methods are non-blocking (no parking — that's PendingCheckout's
    job). Single-thread-access for PerCorePool; SharedPool takes its one
    lock under the same surface.
    """

    comptime Stream: IoStream & Movable & Deinitable

    def try_checkout(
        mut self, var key: PoolKey, now_us: Int,
    ) raises -> CheckoutOutcome[Self.Stream]:
        """Attempt to check out a connection for `key`.

        Returns:
          * CheckoutOutcome.ready(conn)  — idle conn available.
          * CheckoutOutcome.needs_dial() — a place of `key` is reserved
            for the caller: it counts toward max_conns_per_host from now.
            The caller dials via Connector and calls insert_dialed when
            the dial succeeds, or cancel_dial on every path on which it
            does not (a raised error included).
          * CheckoutOutcome.at_capacity() — the key's connections in
            use, idle and being dialed are max_conns_per_host; caller
            must wait via PendingCheckout


        `now_us` is passed in so the caller's clock controls the
        eviction window.
        """
        ...

    def checkin(
        mut self,
        var conn: OwnedPointer[ClientConn[Self.Stream]],
        now_us: Int,
    ) raises:
        """Return `conn` to the pool. If unhealthy or the bucket
        exceeds max_idle_per_host, the conn is dropped instead of
        pooled. The conn's last_used_us is set to `now_us`.
        """
        ...

    def insert_dialed(mut self, var key: PoolKey) raises:
        """Record a freshly-dialed connection in the pool's in-use
        counter for `key`. The caller HOLDS the conn (the pool
        doesn't take ownership at dial time — only at checkin).
        A place of `key` that NEEDS_DIAL reserved becomes this
        connection; with none reserved it is one more in use, past
        max_conns_per_host if the key is at it. Counts one dial.

        Call flow:
          1. try_checkout(key) -> NEEDS_DIAL (a place is reserved).
          2. var stream = connector.connect(...); if it raises,
             pool.cancel_dial(key) and stop.
          3. var conn = OwnedPointer(ClientConn.new(stream, key, now)).
          4. pool.insert_dialed(key).
          5. ... caller uses conn ...
          6. pool.checkin(conn, now) when done.

        A caller that dials a key without asking (no step 1) must not
        share the key with callers that ask: its insert takes one of
        their reservations.
        """
        ...

    def cancel_dial(mut self, var key: PoolKey):
        """Give back the place NEEDS_DIAL reserved for a dial of `key`
        that failed, so the next checkout may be told to dial again. The
        caller makes this call on every path on which the dial did not
        reach insert_dialed, a raised error included. With no place of
        `key` reserved it changes nothing. Never raises."""
        ...

    def evict_idle(mut self, now_us: Int, idle_threshold_us: Int) -> Int:
        """Evict idle connections that have been idle longer than
        `idle_threshold_us`. Returns the number of evicted conns.

        Single-pass sweep across all buckets. The caller's clock is
        consulted via `now_us`."""
        ...

    def release_in_use(mut self, var key: PoolKey):
        """Decrement the in-use counter for `key`. Called when a
        conn was checked out (via try_checkout READY) but the
        caller does NOT want to return it to the pool (drop path).
        """
        ...


struct PerCorePool[S: IoStream](
    ConnectionPool, Movable, Deinitable,
):
    """Per-pthread, lock-free connection pool.

    Storage: a flat Slab of `_PoolBucket[S]`, indexed by linear scan
    on PoolKey. The PoolKey count is small (1-16 distinct origins
    in any realistic load) so linear scan is cheaper than the Dict
    workaround (the in-tree Dict has Copyable-value constraints
    that conflict with `OwnedPointer[_PoolBucket]`).

    Single-thread-access by design. NO atomics. NO locks. Every
    operation is single-thread-access under PerCoreAsync.

    NEEDS_DIAL reserves the place it hands out, as in SharedPool, so a
    key never has more than max_conns_per_host connections in use, idle
    and being dialed while every dial is asked for. Under PerCoreAsync a
    dial parks its own thread inside `connect` (the reactor's
    poll_completions runs no other task), so no other task on the core
    runs between NEEDS_DIAL and insert_dialed; one caller can still ask
    again before it inserts, and the reservation holds the cap then too.

    Parametric on `S: IoStream` — one pool instance per IoStream type
    (production HTTPS path constructs a separate PerCorePool[TlsStream
    [TcpIoStream]] in).

    Fields:
      _buckets       — Slab of buckets (linear-scan resolved by key).
      _sizing        — PoolSizingKnobs (max_conns / max_idle / etc.).
      _dials_total   — diagnostic counter; a reuse check uses this to
                       verify ≥95% reuse warm.
    """

    comptime Stream = Self.S

    var _buckets: Slab[_PoolBucket[Self.S]]
    var _sizing: PoolSizingKnobs
    var _dials_total: Int

    @staticmethod
    def new(sizing: PoolSizingKnobs) -> PerCorePool[Self.S]:
        return PerCorePool[Self.S](
            _buckets=Slab[_PoolBucket[Self.S]](),
            _sizing=sizing,
            _dials_total=0,
        )

    @staticmethod
    def with_defaults() -> PerCorePool[Self.S]:
        return PerCorePool[Self.S].new(PoolSizingKnobs.defaults())

    def __init__(
        out self,
        var _buckets: Slab[_PoolBucket[Self.S]],
        _sizing: PoolSizingKnobs,
        _dials_total: Int,
    ):
        self._buckets = _buckets^
        self._sizing = _sizing
        self._dials_total = _dials_total

    def sizing(self) -> PoolSizingKnobs:
        return self._sizing

    def dials_total(self) -> Int:
        """Diagnostic: total dials performed (insert_dialed calls).
        Used by the pool-reuse test to verify reuse ratio."""
        return self._dials_total

    def bucket_count(self) -> Int:
        return self._buckets.len()

    # ----- Internal: linear-scan bucket lookup -------------------------------

    def _find_bucket_idx(self, key: PoolKey) -> Int:
        """Return the slab index of the bucket for `key`, or -1 if
        no bucket exists yet."""
        var n = self._buckets.len()
        var i = 0
        while i < n:
            if self._buckets[i].key() == key:
                return i
            i = i + 1
        return -1

    def _ensure_bucket(mut self, var key: PoolKey) -> Int:
        """Return the slab index of the bucket for `key`, creating
        an empty bucket if none exists. Returns the index of the
        possibly-newly-created bucket."""
        var idx = self._find_bucket_idx(key)
        if idx >= 0:
            return idx
        self._buckets.append(_PoolBucket[Self.S](key^))
        return self._buckets.len() - 1

    # ----- Public surface ----------------------------------------------------

    def try_checkout(
        mut self, var key: PoolKey, now_us: Int,
    ) raises -> CheckoutOutcome[Self.Stream]:
        """Attempt to check out a connection for `key`.

        Algorithm:
          1. Find the bucket (creating empty if absent).
          2. If idle has any conn (and the conn is healthy), pop the
             newest one (LIFO — cache-warm), bump in_use, mark used,
             return READY.
          3. Else if in_use + idle + dialing < max_conns_per_host,
             reserve a place (dialing += 1) and return NEEDS_DIAL.
          4. Else return AT_CAPACITY (caller waits via PendingCheckout).
        """
        var idx = self._ensure_bucket(key^)
        # Pop a healthy idle conn (LIFO for cache locality).
        # We pop until we hit a healthy one OR the idle slab is empty.
        while self._buckets[idx]._idle.len() > 0:
            var maybe = self._buckets[idx]._idle.pop()
            if not maybe.__bool__():
                break
            # Optional[OwnedPointer].take() moves out (OwnedPointer is
            # Movable not Copyable; .value() would try to copy).
            var conn_ptr = maybe.take()
            if conn_ptr[].is_healthy():
                # Mark used; bump in_use; return.
                conn_ptr[].mark_used(now_us)
                self._buckets[idx]._in_use_count = (
                    self._buckets[idx]._in_use_count + 1
                )
                return CheckoutOutcome[Self.Stream].ready(conn_ptr^)
            # Unhealthy idle conn — let it drop here (conn_ptr drops).
            _ = conn_ptr^
        # No idle conn; check capacity.
        var total = self._buckets[idx].total_count()
        if total < self._sizing.max_conns_per_host:
            self._buckets[idx]._dialing_count += 1
            return CheckoutOutcome[Self.Stream].needs_dial()
        return CheckoutOutcome[Self.Stream].at_capacity()

    def insert_dialed(mut self, var key: PoolKey) raises:
        """A fresh dial completed — bump in_use for `key`. The caller
        HOLDS the conn (the pool doesn't take ownership at dial time);
        the conn comes back to the pool only via checkin.

        This records the dial in `dials_total` for the reuse-ratio
        diagnostic + bumps the bucket's in_use counter so the bucket's
        capacity math is correct. A place NEEDS_DIAL reserved becomes
        this connection; with none reserved it is one more in use.
        """
        var idx = self._ensure_bucket(key^)
        if self._buckets[idx]._dialing_count > 0:
            self._buckets[idx]._dialing_count -= 1
        self._buckets[idx]._in_use_count = (
            self._buckets[idx]._in_use_count + 1
        )
        self._dials_total = self._dials_total + 1

    def note_dial(mut self):
        """Record one h1 dial that this pool does NOT manage the connection
        for — `_dials_total` only, no bucket and no `_in_use_count`.

        ★ WHY THIS IS NOT `insert_dialed`. That one also bumps the bucket's
        `_in_use_count`, on the contract "the caller HOLDS the conn and returns
        it via `checkin`". The keepalive paths that call THIS one
        (`HttpClient._call_pooled_self_c`, and the stale-conn redial arm of
        `_dispatch_pooled_buffered`) never check a connection in — they stash it
        on the client's own `_h1_idle_conn` slot — so `insert_dialed` there
        would ratchet `_in_use_count` up forever against a bucket nothing ever
        releases.

        `dials_total` is the client's ONLY dial counter, and a dial it cannot
        see is an observability hole that lets a client churn its
        pool for a long time while reading exactly like a healthy one:
        a stale-connection redial is otherwise INVISIBLE. Counting the dial and
        declining to fake the bucket accounting is the honest half."""
        self._dials_total = self._dials_total + 1

    def checkin(
        mut self,
        var conn: OwnedPointer[ClientConn[Self.Stream]],
        now_us: Int,
    ) raises:
        """Return `conn` to the pool. If unhealthy OR the bucket's
        idle list is at max_idle_per_host, drop the conn instead of
        pooling.

        Late-binding: if the bucket has pending waiters AND
        the conn is healthy, the conn is handed to the oldest waiter
        (FIFO) via its shared slot + fire_source_0. The waiter's
        `await_conn` then takes the conn. The in_use counter stays the
        same (the conn moved from this caller to the waiter; both count
        as in_use).

        Decrements in_use_count when the conn is NOT handed to a
        waiter (the normal pool-back-to-idle or drop path).
        """
        var k = conn[].key()
        var idx = self._find_bucket_idx(k)
        if idx < 0:
            # No bucket -- conn must have come from outside the pool;
            # drop it.
            return
        # Healthy + waiter present -> hand to waiter (no in_use change;
        # conn ownership transfers from this caller to the waiter).
        if (
            conn[].is_healthy()
            and self._buckets[idx]._waiters.len() > 0
        ):
            # Pop oldest waiter (FIFO -- the queue is push-back, so
            # the head is index 0).
            var waiter = self._buckets[idx]._waiters.take_at(0)
            # Install conn in the waiter's shared slot.
            conn[].mark_used(now_us)
            waiter[]._slot = Optional[
                OwnedPointer[ClientConn[Self.Stream]]
            ](conn^)
            # Fire source 0 -- the awaiter wakes up.
            waiter[]._race.fire_source_0()
            # Drop the bucket's ArcPointer clone; the awaiter's clone
            # remains.
            _ = waiter^
            return
        # No waiter (or unhealthy) -- standard path.
        self._buckets[idx]._in_use_count = (
            self._buckets[idx]._in_use_count - 1
        )
        if not conn[].is_healthy():
            # Drop unhealthy.
            return
        if self._buckets[idx]._idle.len() >= self._sizing.max_idle_per_host:
            # Idle list full -- drop.
            return
        # Mark used + push to idle.
        conn[].mark_used(now_us)
        self._buckets[idx]._idle.append(conn^)

    def cancel_dial(mut self, var key: PoolKey):
        """A dial of `key` that NEEDS_DIAL reserved a place for failed:
        give the place back. When the key has waiters, the oldest is
        woken with no connection (source 1): its `await_conn` raises with
        `DialCancelledError`'s message, and it asks again. With no place
        of `key` reserved it changes nothing. Never raises."""
        var idx = self._find_bucket_idx(key)
        if idx < 0 or self._buckets[idx]._dialing_count == 0:
            return
        self._buckets[idx]._dialing_count -= 1
        if self._buckets[idx]._waiters.len() > 0:
            var waiter = self._buckets[idx]._waiters.take_at(0)
            waiter[]._race.fire_source_1()
            _ = waiter^

    def release_in_use(mut self, var key: PoolKey):
        """Decrement in_use without inserting a conn. Used when the
        caller intentionally drops a checked-out conn (e.g. response
        framing error)."""
        var idx = self._find_bucket_idx(key)
        if idx < 0:
            return
        if self._buckets[idx]._in_use_count > 0:
            self._buckets[idx]._in_use_count = (
                self._buckets[idx]._in_use_count - 1
            )

    def evict_idle(mut self, now_us: Int, idle_threshold_us: Int) -> Int:
        """Evict idle conns whose last_used_us + idle_threshold_us <
        now_us. Returns the count of evicted conns.

        Sweep is per-bucket: for each bucket, scan idle slab and
        swap-remove evicted conns. The order within a bucket is
        rearranged (LIFO → out-of-order), which is fine — pool order
        is not load-bearing.
        """
        var evicted: Int = 0
        var nb = self._buckets.len()
        var bi = 0
        while bi < nb:
            # Walk idle slab in reverse so swap_remove(i) doesn't
            # invalidate indices we still need to visit.
            var ni = self._buckets[bi]._idle.len()
            var i = ni - 1
            while i >= 0:
                var lu = self._buckets[bi]._idle[i][].last_used_us()
                if (now_us - lu) > idle_threshold_us:
                    var _evicted_conn = (
                        self._buckets[bi]._idle.swap_remove(i)
                    )
                    # OwnedPointer drops the ClientConn (which closes
                    # the stream).
                    _ = _evicted_conn^
                    evicted = evicted + 1
                i = i - 1
            bi = bi + 1
        return evicted

    def idle_count_for(self, key: PoolKey) -> Int:
        """Diagnostic: how many idle conns the bucket for `key` holds.
        Returns 0 if no bucket exists."""
        var idx = self._find_bucket_idx(key)
        if idx < 0:
            return 0
        return self._buckets[idx]._idle.len()

    def in_use_for(self, key: PoolKey) -> Int:
        """Diagnostic: how many in-use conns the bucket for `key`
        records. Returns 0 if no bucket exists."""
        var idx = self._find_bucket_idx(key)
        if idx < 0:
            return 0
        return self._buckets[idx]._in_use_count

    def dialing_for(self, key: PoolKey) -> Int:
        """Diagnostic: the places of `key` that NEEDS_DIAL reserved and
        no insert_dialed or cancel_dial has given back yet."""
        var idx = self._find_bucket_idx(key)
        if idx < 0:
            return 0
        return self._buckets[idx].dialing()

    def total_for(self, key: PoolKey) -> Int:
        """Diagnostic: total conns (in-use + idle + being dialed) for
        `key`."""
        var idx = self._find_bucket_idx(key)
        if idx < 0:
            return 0
        return self._buckets[idx].total_count()

    def waiter_count_for(self, key: PoolKey) -> Int:
        """Diagnostic: how many pending checkouts the bucket for `key`
        currently queues."""
        var idx = self._find_bucket_idx(key)
        if idx < 0:
            return 0
        return self._buckets[idx]._waiters.len()

    def checkout_or_pending(
        mut self, var key: PoolKey, now_us: Int,
    ) raises -> CheckoutOrPendingOutcome[Self.Stream]:
        """The race-aware checkout primitive.

        Algorithm:
          * try_checkout(key) -> READY  -> return ready(conn).
          * try_checkout(key) -> NEEDS_DIAL -> return needs_dial(); a
            place is reserved, and the caller dials + calls
            insert_dialed, or cancel_dial if the dial fails.
          * try_checkout(key) -> AT_CAPACITY -> create a PendingCheckout,
            push the bucket-side clone of its shared ArcPointer to the
            bucket's FIFO waiter queue, and return pending(handle).
            The caller awaits via PendingCheckout.await_conn.

        Acceptance gate (g) is exercised by saturating the bucket past
        max_conns_per_host and verifying that the second checkout
        returns PENDING. Gate (f) is exercised by then checking in a
        conn and verifying the PENDING's await_conn resolves with
        the freed conn.
        """
        var outcome = self.try_checkout(key.copy(), now_us)
        if outcome.is_ready():
            var conn = outcome.take_conn()
            return CheckoutOrPendingOutcome[Self.Stream].ready(conn^)
        if outcome.is_needs_dial():
            return CheckoutOrPendingOutcome[Self.Stream].needs_dial()
        # AT_CAPACITY -> register a waiter on the bucket.
        var idx = self._ensure_bucket(key.copy())
        var pending = PendingCheckout[Self.Stream]._new(key^)
        # Clone for the bucket side.
        self._buckets[idx]._waiters.append(
            pending._clone_handle_for_bucket()
        )
        return CheckoutOrPendingOutcome[Self.Stream].pending(pending^)


# =============================================================================
# §8 — CheckoutOrPendingOutcome[S] — discriminated result of checkout_or_pending
# =============================================================================
#
# Three states:
#   * READY(conn)         -> consumer drives the conn.
#   * NEEDS_DIAL          -> a place is reserved; consumer dials via
#                            Connector + insert_dialed (cancel_dial on a
#                            failed dial).
#   * PENDING(handle)     -> consumer awaits via PendingCheckout.await_conn.
#
# Tests use the discriminator + appropriate take_* to extract payloads.

comptime COP_READY: UInt8 = 0
comptime COP_NEEDS_DIAL: UInt8 = 1
comptime COP_PENDING: UInt8 = 2


struct CheckoutOrPendingOutcome[S: IoStream](
    Movable, Deinitable,
):
    """Result of PerCorePool.checkout_or_pending — one of READY /
    NEEDS_DIAL / PENDING.

    For READY: call take_conn() to consume the ClientConn.
    For PENDING: call take_pending() to consume the PendingCheckout
    handle; then await_conn on it.
    For NEEDS_DIAL: no payload.
    """

    var _state: UInt8
    var _conn: Optional[OwnedPointer[ClientConn[Self.S]]]
    var _pending: Optional[PendingCheckout[Self.S]]

    @staticmethod
    def ready(
        var conn: OwnedPointer[ClientConn[Self.S]],
    ) -> CheckoutOrPendingOutcome[Self.S]:
        return CheckoutOrPendingOutcome[Self.S](
            _state=COP_READY,
            _conn=Optional[OwnedPointer[ClientConn[Self.S]]](conn^),
            _pending=Optional[PendingCheckout[Self.S]](),
        )

    @staticmethod
    def needs_dial() -> CheckoutOrPendingOutcome[Self.S]:
        return CheckoutOrPendingOutcome[Self.S](
            _state=COP_NEEDS_DIAL,
            _conn=Optional[OwnedPointer[ClientConn[Self.S]]](),
            _pending=Optional[PendingCheckout[Self.S]](),
        )

    @staticmethod
    def pending(
        var handle: PendingCheckout[Self.S],
    ) -> CheckoutOrPendingOutcome[Self.S]:
        return CheckoutOrPendingOutcome[Self.S](
            _state=COP_PENDING,
            _conn=Optional[OwnedPointer[ClientConn[Self.S]]](),
            _pending=Optional[PendingCheckout[Self.S]](handle^),
        )

    def __init__(
        out self,
        _state: UInt8,
        var _conn: Optional[OwnedPointer[ClientConn[Self.S]]],
        var _pending: Optional[PendingCheckout[Self.S]],
    ):
        self._state = _state
        self._conn = _conn^
        self._pending = _pending^

    def is_ready(self) -> Bool:
        return self._state == COP_READY

    def is_needs_dial(self) -> Bool:
        return self._state == COP_NEEDS_DIAL

    def is_pending(self) -> Bool:
        return self._state == COP_PENDING

    def state(self) -> UInt8:
        return self._state

    def take_conn(mut self) raises -> OwnedPointer[ClientConn[Self.S]]:
        """Take the conn from READY state. Raises otherwise."""
        if self._state != COP_READY:
            raise Error(
                "CheckoutOrPendingOutcome.take_conn: not in READY"
            )
        if not self._conn.__bool__():
            raise Error(
                "CheckoutOrPendingOutcome.take_conn: payload already taken"
            )
        var c = self._conn.take()
        return c^

    def take_pending(mut self) raises -> PendingCheckout[Self.S]:
        """Take the PendingCheckout from PENDING state. Raises
        otherwise."""
        if self._state != COP_PENDING:
            raise Error(
                "CheckoutOrPendingOutcome.take_pending: not in PENDING"
            )
        if not self._pending.__bool__():
            raise Error(
                "CheckoutOrPendingOutcome.take_pending: payload already taken"
            )
        var p = self._pending.take()
        return p^
