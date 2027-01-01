# =============================================================================
# src/http_client/pool_conn.mojo — A pooled connection and its waiters
# =============================================================================
#
# The per-connection and per-bucket types of the connection pool
# (pool.mojo):
#   * `ClientConn[S: IoStream]` — per-connection state owned by the pool.
#   * `_PendingCheckoutShared[S]` and `PendingCheckout[S]` — the
#     late-binding race handle a checkout at capacity waits on.
#   * `DialCancelledError` — what a waiter's `await_conn` raises when a
#     cancelled dial freed a place instead of a connection.
#   * `_PoolBucket[S]` — the idle conns, the in-use and dialing counts and
#     the waiter queue of one PoolKey.
#   * `CheckoutOutcome[S]` and the CHECKOUT_* states — what `try_checkout`
#     returns.
#
# pool.mojo imports every name here, so each is importable from
# `http_client.pool` too. The pointer discipline of pool.mojo's header
# holds here: ClientConn is stored as Slab[OwnedPointer[ClientConn[S]]],
# and the one ArcPointer is the shared state of a pending checkout.
# =============================================================================

from std.memory import ArcPointer, OwnedPointer

from containers.slab import Slab

from async_rt.sync.select import SelectFirstNotify

from http_client.pool_key import PoolKey
from http_core.transport.io_stream import IoStream


# =============================================================================
# §4 — ClientConn[S: IoStream] — per-connection state
# =============================================================================
#
# "ClientConn is the per-connection object — the IoStream
# (a TcpIoStream or TlsStream), the L2 protocol state (H1 or H2), the
# per-connection recv ring, and the outbound state machine."
#
# ships the IoStream + idle metadata (last_used_us, healthy flag).
# The L2 / recv-ring / state-machine integration is scope.
#
# Parametric on `S: IoStream` so KernelTcpConnector / ScriptedConnector /
# TlsConnector[KernelTcpConnector] all share the pool shape with ZERO
# code duplication. Mojo 1.0.0b1 monomorphizes per S.
#
# Movable, NOT Copyable — owns S (which is non-Copyable; TcpStream /
# ScriptedStream / TlsStream all own fds or scripts that move-only).


struct ClientConn[S: IoStream](Movable, Deinitable):
    """Per-connection state owned by the connection pool.

    Parametric on `S: IoStream` so the same pool shape covers
    KernelTcpConnector.Stream, ScriptedConnector.Stream, and
    TlsConnector[KernelTcpConnector].Stream.

    Fields:
      _stream         — the live IoStream (consumed on close()).
      _key            — back-pointer to the bucket's PoolKey for
                        sanity checks on checkin.
      _last_used_us   — monotonic timestamp set by `mark_used`; the
                        idle-eviction sweep compares against the pool's
                        Clock.
      _is_healthy     — set False by checkin if the response indicated
                        a broken connection (Connection: close, framing
                        error, IO error). Broken conns are dropped, not
                        pooled.

    Construction:
      * `ClientConn.new(stream, key, now_us)` — fresh conn returned
        from a Connector.connect; pool marks it used at construction.
    """

    var _stream: Self.S
    var _key: PoolKey
    var _last_used_us: Int
    var _is_healthy: Bool

    @staticmethod
    def new(
        var stream: Self.S, var key: PoolKey, now_us: Int,
    ) -> ClientConn[Self.S]:
        return ClientConn[Self.S](
            _stream=stream^,
            _key=key^,
            _last_used_us=now_us,
            _is_healthy=True,
        )

    def __init__(
        out self,
        var _stream: Self.S,
        var _key: PoolKey,
        _last_used_us: Int,
        _is_healthy: Bool,
    ):
        self._stream = _stream^
        self._key = _key^
        self._last_used_us = _last_used_us
        self._is_healthy = _is_healthy

    def mark_used(mut self, now_us: Int):
        """Bump last_used to `now_us`. Called by checkin so the next
        eviction sweep starts the idle clock from this point."""
        self._last_used_us = now_us

    def mark_unhealthy(mut self):
        """Mark this connection as broken. The pool will drop it on
        checkin instead of returning it to the idle slab."""
        self._is_healthy = False

    def is_healthy(self) -> Bool:
        return self._is_healthy

    def last_used_us(self) -> Int:
        return self._last_used_us

    def key(self) -> PoolKey:
        return self._key

    def stream_ref(ref self) -> ref [self._stream] Self.S:
        """Borrowed reference to the underlying IoStream — used by
        the consumer to drive a request-response cycle without
        relinquishing pool ownership.

        Per the ref-return reframe / RUNTIME-MENU §4.0 capability
        matrix #5, `ref [self._stream] Self.S` is the spelling that
        compiles on Mojo 1.0.0b1 (a `ref [self]` return is rejected
        because the receiver origin might expand to a register-passable
        type).
        """
        return self._stream

    # NOTE: `into_stream(var self) -> Self.S` would partial-move
    # `self._stream`; Mojo 1.0.0b1's borrow checker rejects that
    # (per the pointer rules — partial-move via take_pointee /
    # field-take is banned outside primitive modules). When a
    # ClientConn is dropped (not pooled), the OwnedPointer wrapper
    # drops it normally, which drops `_stream` via Self.S's __del__.
    # Stream.close() runs through that path.


# =============================================================================
# §4a — _PendingCheckoutShared[S] + PendingCheckout[S]
# =============================================================================
#
# (the late-binding race): "If a checkout has to dial, but
# a pooled connection becomes free before the dial completes, the
# request takes the pooled connection and the in-progress dial either
# backfills the pool or is dropped. This is fundamentally a RACE of two
# events — {a freed pooled conn, a completed dial} — and the checkout
# must await whichever resolves first."
#
# wires the FIRST source — "a freed pooled conn" — via SelectFirstNotify's
# fire_source_0 path. The bucket holds a FIFO queue of pending waiters; on
# checkin (when waiters exist and conn is healthy), the bucket installs the
# conn into the oldest waiter's shared slot + fires source 0.
#
# Source 1 is a place freed with no connection in it: `cancel_dial` on a
# key with waiters fires the oldest one's source 1 with its slot empty, and
# its `await_conn` raises with `DialCancelledError`'s message, so it asks
# again instead of waiting for a checkin that may never come. SharedPool
# has no waiters (a checkout at capacity returns AT_CAPACITY).
#
# Shared state lifecycle:
#   * Constructor allocates _PendingCheckoutShared on the heap via
#     ArcPointer (ArcPointer is the last resort
#     for shared ownership; here the bucket writes + awaiter reads —
#     genuine multi-owner state).
#   * PendingCheckout (the public handle) holds one ArcPointer clone.
#   * The bucket's `_waiters` Slab holds another ArcPointer clone (kept
#     until checkin fulfills + removes).
#   * On checkin: bucket fills the slot, fires source 0, removes from
#     queue. The bucket's clone drops; only the PendingCheckout's clone
#     remains.
#   * On await(): the PendingCheckout calls SelectFirstNotify.await_first;
#     when it returns, takes the conn from the slot.


struct _PendingCheckoutShared[S: IoStream](
    Movable, Deinitable,
):
    """Heap-allocated shared state for a PendingCheckout.

    Fields:
      _race      — SelectFirstNotify handle for the two-source first-fires
                   gate (source 0 = freed-from-checkin; source 1 = a dial
                   of the key was cancelled, no conn). Tracks the
                   wake-by-address protocol.
      _slot      — the resolved ClientConn slot. The bucket writes into
                   this via swap when checkin fires source 0; the awaiter
                   takes it after await_first returns.
      _key       — back-pointer for sanity checks (the bucket only
                   fulfills with a matching-key conn).
    """

    var _race: SelectFirstNotify
    var _slot: Optional[OwnedPointer[ClientConn[Self.S]]]
    var _key: PoolKey

    def __init__(out self, var _key: PoolKey):
        self._race = SelectFirstNotify.new()
        self._slot = Optional[OwnedPointer[ClientConn[Self.S]]]()
        self._key = _key^


struct DialCancelledError(Copyable, Movable, Writable):
    """A pending checkout was woken because a dial of its key failed and
    gave its place back: no connection is handed over, and the caller asks
    again (`try_checkout` or `checkout_or_pending`)."""

    def __init__(out self):
        pass

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            "http_client: a dial of this key failed and freed a place;"
            " check out again"
        )


struct PendingCheckout[S: IoStream](Movable, Deinitable):
    """Late-binding checkout handle.

    Returned by `PerCorePool.checkout_or_pending` when the bucket is at
    capacity. The caller awaits via `await_conn(mut self)`; the bucket
    fulfills via its checkin path (source 0), or wakes it with no
    connection from `cancel_dial` (source 1).

    Construction is pool-internal. Movable; NOT Copyable. The handle
    holds an ArcPointer to shared state; the bucket holds another
    ArcPointer clone in its `_waiters` slab.

    Methods:
      * `await_conn(mut self) raises -> OwnedPointer[ClientConn[Self.S]]`
        — park until source 0 fires, then take the conn from the
        shared slot; raises when source 1 fires (a cancelled dial).
      * `key(self) -> PoolKey` — diagnostic.
    """

    var _shared: ArcPointer[_PendingCheckoutShared[Self.S]]

    @staticmethod
    def _new(var key: PoolKey) -> PendingCheckout[Self.S]:
        return PendingCheckout[Self.S](
            _shared=ArcPointer[_PendingCheckoutShared[Self.S]](
                _PendingCheckoutShared[Self.S](key^),
            ),
        )

    def __init__(
        out self,
        var _shared: ArcPointer[_PendingCheckoutShared[Self.S]],
    ):
        self._shared = _shared^

    def key(self) -> PoolKey:
        return self._shared[]._key

    def await_conn(mut self) raises -> OwnedPointer[ClientConn[Self.S]]:
        """Park until the race fires (source 0 = freed-from-checkin,
        source 1 = a dial of the key was cancelled). On source 0,
        returns the OwnedPointer to the ClientConn that was installed.

        Raises with `DialCancelledError`'s message when source 1 fired:
        a dial of the key failed and freed a place (`cancel_dial`), and no
        connection comes. Raises if the slot is empty after a source-0
        wake (should not happen in correct usage — checkin fills the slot
        BEFORE fire_source_0).
        """
        var winner = self._shared[]._race.await_first()
        if winner == UInt8(1):
            raise Error(String(DialCancelledError()))
        if not self._shared[]._slot.__bool__():
            raise Error(
                "PendingCheckout.await_conn: race fired but slot empty"
            )
        var conn = self._shared[]._slot.take()
        return conn^

    def _clone_handle_for_bucket(self) -> ArcPointer[
        _PendingCheckoutShared[Self.S]
    ]:
        """Pool-internal: clone the inner ArcPointer for the bucket's
        `_waiters` slab. Both handles point at the same heap state."""
        return ArcPointer[_PendingCheckoutShared[Self.S]](
            copy=self._shared,
        )


# =============================================================================
# §5 — _PoolBucket[S] — per-PoolKey storage
# =============================================================================
#
# Holds the idle list + an in-use counter + a FIFO waiter queue for one
# bucket. Movable, NOT Copyable.
#
# Pointer audit: ClientConn[S] owns a heap-owning S field. The
# slab stores OwnedPointer[ClientConn[S]] — OwnedPointer is the stable
# heap handle the slab cannot defeat lifetime-tracking on (
# #3). Stale-pointer-safe.


struct _PoolBucket[S: IoStream](Movable, Deinitable):
    """Idle + in-use connections for one PoolKey. Movable, NOT
    Copyable.

    The idle slab stores OwnedPointer-wrapped ClientConn so the
    parent slab is pointer-safe.

    `_dialing_count` holds the places NEEDS_DIAL handed out whose dial
    is not inserted or cancelled yet; it counts toward max_conns.

    `_in_use_count` is an Int (not Atomic) because PerCorePool is
    SINGLE-THREAD-ACCESS — every operation runs on the owning pthread.
    SharedPool keeps its counts under its one lock.
    """

    var _key: PoolKey
    var _idle: Slab[OwnedPointer[ClientConn[Self.S]]]
    var _in_use_count: Int
    # Places handed out by NEEDS_DIAL whose dial is neither inserted
    # (`insert_dialed`) nor cancelled (`cancel_dial`) yet.
    var _dialing_count: Int
    # FIFO queue of pending checkouts. Each entry is a shared
    # `_PendingCheckoutShared[S]` handle (ArcPointer-backed) that
    # both the bucket (writer of the resolved conn slot + fire_source_0
    # caller) and the awaiting PendingCheckout (reader of the conn
    # slot + await_first caller) hold. Drained by checkin when a
    # conn is freed, and by cancel_dial when a dial fails.
    var _waiters: Slab[ArcPointer[_PendingCheckoutShared[Self.S]]]

    def __init__(out self, var _key: PoolKey):
        self._key = _key^
        self._idle = Slab[OwnedPointer[ClientConn[Self.S]]]()
        self._in_use_count = 0
        self._dialing_count = 0
        self._waiters = Slab[ArcPointer[_PendingCheckoutShared[Self.S]]]()

    def key(self) -> PoolKey:
        return self._key

    def in_use(self) -> Int:
        return self._in_use_count

    def idle_count(self) -> Int:
        return self._idle.len()

    def waiter_count(self) -> Int:
        return self._waiters.len()

    def dialing(self) -> Int:
        return self._dialing_count

    def total_count(self) -> Int:
        return self._in_use_count + self._idle.len() + self._dialing_count


# =============================================================================
# §6 — CheckoutOutcome — discriminated result of a checkout attempt
# =============================================================================
#
# `PerCorePool.try_checkout` returns ONE of:
#   * Ready(conn)    — an idle conn is available; consumer drives it.
#   * NeedsDial      — bucket is below max_conns; a place is reserved for
#                      the caller, who dials via the Connector and calls
#                      `insert_dialed`, or `cancel_dial` if the dial fails.
#   * AtCapacity     — bucket is at max_conns_per_host; caller must
#                      wait via PendingCheckout.
#
# POD discriminated union; the conn payload is owned by the caller
# when state == READY.

comptime CHECKOUT_READY: UInt8 = 0
"""Idle connection available; conn returned by value."""

comptime CHECKOUT_NEEDS_DIAL: UInt8 = 1
"""No idle conn but bucket has capacity; a place is reserved for the
caller, who dials and calls insert_dialed (or cancel_dial on failure)."""

comptime CHECKOUT_AT_CAPACITY: UInt8 = 2
"""Bucket at max_conns_per_host; caller must wait via
PendingCheckout."""


struct CheckoutOutcome[S: IoStream](Movable, Deinitable):
    """Outcome of PerCorePool.try_checkout.

    Use the discriminator (`is_ready` / `is_needs_dial` / `is_at_capacity`)
    to decide the next step.

    For READY: call `take_conn()` to consume the ClientConn (the
    OwnedPointer of which is returned). The outcome must be discarded
    after take.

    For NEEDS_DIAL / AT_CAPACITY: no payload to extract.
    """

    var _state: UInt8
    var _conn: Optional[OwnedPointer[ClientConn[Self.S]]]

    @staticmethod
    def ready(
        var conn: OwnedPointer[ClientConn[Self.S]],
    ) -> CheckoutOutcome[Self.S]:
        return CheckoutOutcome[Self.S](
            _state=CHECKOUT_READY,
            _conn=Optional[OwnedPointer[ClientConn[Self.S]]](conn^),
        )

    @staticmethod
    def needs_dial() -> CheckoutOutcome[Self.S]:
        return CheckoutOutcome[Self.S](
            _state=CHECKOUT_NEEDS_DIAL,
            _conn=Optional[OwnedPointer[ClientConn[Self.S]]](),
        )

    @staticmethod
    def at_capacity() -> CheckoutOutcome[Self.S]:
        return CheckoutOutcome[Self.S](
            _state=CHECKOUT_AT_CAPACITY,
            _conn=Optional[OwnedPointer[ClientConn[Self.S]]](),
        )

    def __init__(
        out self,
        _state: UInt8,
        var _conn: Optional[OwnedPointer[ClientConn[Self.S]]],
    ):
        self._state = _state
        self._conn = _conn^

    def is_ready(self) -> Bool:
        return self._state == CHECKOUT_READY

    def is_needs_dial(self) -> Bool:
        return self._state == CHECKOUT_NEEDS_DIAL

    def is_at_capacity(self) -> Bool:
        return self._state == CHECKOUT_AT_CAPACITY

    def state(self) -> UInt8:
        return self._state

    def take_conn(mut self) raises -> OwnedPointer[ClientConn[Self.S]]:
        """Take the ClientConn from a READY outcome. Raises if not
        READY (programmer error — call is_ready first)."""
        if self._state != CHECKOUT_READY:
            raise Error("CheckoutOutcome.take_conn: not in READY state")
        if not self._conn.__bool__():
            raise Error("CheckoutOutcome.take_conn: payload already taken")
        var c = self._conn.take()
        return c^
