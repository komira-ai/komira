# =============================================================================
# src/http_client/pool_key.mojo — Connection-pool identity and sizing
# =============================================================================
#
# The value types of the connection pool (pool.mojo), which import nothing
# of it:
#   * the scheme, verify_mode and negotiated-ALPN sentinels;
#   * `PoolKey` — the bucket identity (scheme + host + port + verify_mode +
#     negotiated_alpn);
#   * `PoolSizingKnobs` — POD config (max_conns_per_host / max_idle_per_host /
#     idle_threshold_us / recv_ring_size).
#
# pool.mojo imports every name here, so each is importable from
# `http_client.pool` too.
# =============================================================================


# =============================================================================
# §1 — Scheme + verify_mode sentinels
# =============================================================================
#
# UInt8 namespaces; comptime values. No comptime enums in Mojo 1.0.0b1
# (same pattern as TRANSPORT_KIND_* and RUNTIME_MODEL_*).

comptime SCHEME_HTTP: UInt8 = 0
"""Plaintext HTTP. Default for `http://...` URLs."""

comptime SCHEME_HTTPS: UInt8 = 1
"""TLS-secured HTTP. Default for `https://...` URLs. wires the
HTTPS-scheme dispatch."""

comptime VERIFY_PEER: UInt8 = 0
"""Standard cert-chain + hostname verification. The default. Connections
opened with VERIFY_PEER live in their own PoolKey bucket — never shared
with VERIFY_SKIP."""

comptime VERIFY_SKIP: UInt8 = 1
"""Skip verification entirely (the dev-MinIO / self-signed-cert path,
). MUST NEVER be returned to a checkout expecting VERIFY_PEER —
that is a silent security downgrade."""

# -----------------------------------------------------------------------------
# §1a — Negotiated-ALPN discriminator.
# -----------------------------------------------------------------------------
#
# PoolKey carries a `negotiated_alpn` discriminator so h1 and h2 connections
# pool into DISJOINT buckets even on the same (scheme, host, port,
# verify_mode) tuple. This is the cleanest way to keep the sibling pool
# architecture (PerCorePool for h1, H2ClientPool for h2) safe from
# accidental cross-protocol bucket-key collisions.
#
# Values are UInt8 (compact, struct-packed):
#   * ALPN_UNKNOWN (0) — used by the h1 path which does not consult ALPN
#     and by direct `PoolKey.http()` / `PoolKey.https()` factories.
#   * ALPN_H1 (1)      — reserved for explicit h1-on-https keys (used by
#     a caller that wants to force-segment).
#   * ALPN_H2 (2)      — h2 multiplex bucket. The H2ClientPool's lookups
#     pass this value so h1 conns are NEVER mistakenly found.

comptime ALPN_UNKNOWN: UInt8 = 0
"""Default; used by h1-path and existing callers. h2 keys MUST
override to ALPN_H2."""

comptime ALPN_H1: UInt8 = 1
"""Explicit "this connection is h1 over TLS" (rare;+ reserved
for cases where the caller wants to force-segment h1+h2 even on the
same origin tuple)."""

comptime ALPN_H2: UInt8 = 2
"""Explicit "this connection is h2 over TLS". H2ClientPool's keys
always carry this value. Disjoint from ALPN_UNKNOWN at hash + eq
time → guarantees h1 and h2 buckets never collide."""


# =============================================================================
# §2 — PoolKey — 5-field bucket identity
# =============================================================================
#
# Connections are poolable iff ALL fields match. Never pool across
# origins (host:port mismatch), and never pool across incompatible TLS
# verification contexts.
#
# Copyable + Movable: PoolKey is a value type the bucket-map / checkout
# / checkin all copy freely. The `host` field is a String (heap), so
# the actual copy cost is one allocation per PoolKey-by-value pass; for
# the hot path the pool maintains a Slab indexed by a hash + scans for
# equality (NOT a Dict — Mojo 1.0.0b1 Dict-value Copyable requirement
# would force OwnedPointer-vs-Movable arithmetic;).


struct PoolKey(
    Copyable, ImplicitlyCopyable, Movable, Deinitable,
):
    """Identity of a connection-pool bucket. Connections are poolable
    iff ALL FIVE fields match.

    Fields:
      scheme           — SCHEME_HTTP / SCHEME_HTTPS.
      host             — string-form host (IP-literal in; DNS-resolved
                         name). Copyable, so the bucket map can store
                         by value.
      port             — UInt16 (TCP port). Zero is invalid.
      verify_mode      — VERIFY_PEER / VERIFY_SKIP. Separates pools so a
                         verify=true checkout never receives a verify=false
                         connection.
      negotiated_alpn  — ALPN_UNKNOWN / ALPN_H1 / ALPN_H2.
                         discriminator: keeps h1 + h2 buckets disjoint
                         even when the same (scheme, host, port,
                         verify_mode) tuple holds connections for both
                         protocols. Existing callers via
                         `.http()` / `.https()` factories default this to
                         ALPN_UNKNOWN; the h2-dispatch path passes
                         ALPN_H2 via `.https_h2()`.
    """

    var scheme: UInt8
    var host: String
    var port: UInt16
    var verify_mode: UInt8
    var negotiated_alpn: UInt8

    def __init__(
        out self,
        scheme: UInt8,
        var host: String,
        port: UInt16,
        verify_mode: UInt8,
        negotiated_alpn: UInt8 = ALPN_UNKNOWN,
    ):
        self.scheme = scheme
        self.host = host^
        self.port = port
        self.verify_mode = verify_mode
        self.negotiated_alpn = negotiated_alpn

    @staticmethod
    def http(var host: String, port: UInt16) -> PoolKey:
        """Construct an HTTP PoolKey with VERIFY_PEER (irrelevant for
        plaintext, but consistent — keeps the default-bucket invariant).
        negotiated_alpn=ALPN_UNKNOWN (h1-by-default)."""
        return PoolKey(
            scheme=SCHEME_HTTP, host=host^, port=port,
            verify_mode=VERIFY_PEER,
            negotiated_alpn=ALPN_UNKNOWN,
        )

    @staticmethod
    def https(var host: String, port: UInt16, verify_mode: UInt8) -> PoolKey:
        """Construct an HTTPS PoolKey with explicit verify_mode.
        negotiated_alpn=ALPN_UNKNOWN (h1-by-default; callers wanting
        h2-multiplex buckets must use `.https_h2()`)."""
        return PoolKey(
            scheme=SCHEME_HTTPS, host=host^, port=port,
            verify_mode=verify_mode,
            negotiated_alpn=ALPN_UNKNOWN,
        )

    @staticmethod
    def https_h2(
        var host: String, port: UInt16, verify_mode: UInt8,
    ) -> PoolKey:
        """Construct an HTTPS PoolKey tagged for the h2 multiplex
        bucket. H2ClientPool.try_checkout calls this; the discriminator
        ensures h1 conns are never matched against an h2 lookup."""
        return PoolKey(
            scheme=SCHEME_HTTPS, host=host^, port=port,
            verify_mode=verify_mode,
            negotiated_alpn=ALPN_H2,
        )

    @staticmethod
    def http_h2(var host: String, port: UInt16) -> PoolKey:
        """Construct a PLAINTEXT (cleartext) PoolKey
        tagged for the h2 multiplex bucket — i.e. h2c PRIOR KNOWLEDGE (no ALPN,
        no HTTP/1.1 Upgrade; the client speaks HTTP/2 from the first byte). Used
        ONLY by the gRPC-to-a-plaintext-emulator path (`send_grpc_pooled`'s
        http:// branch); production GCP gRPC is always https_h2.

        scheme=SCHEME_HTTP keeps these conns in a DISTINCT bucket from any
        https_h2 bucket (so a plaintext h2c conn is never matched against a
        TLS h2 lookup, and vice-versa); negotiated_alpn=ALPN_H2 is the same
        h2-multiplex discriminator https_h2 uses. verify_mode=VERIFY_PEER is a
        don't-care for plaintext (kept consistent with `.http()`)."""
        return PoolKey(
            scheme=SCHEME_HTTP, host=host^, port=port,
            verify_mode=VERIFY_PEER,
            negotiated_alpn=ALPN_H2,
        )

    def __eq__(self, other: PoolKey) -> Bool:
        """Equality: all 5 fields match."""
        if self.scheme != other.scheme:
            return False
        if self.port != other.port:
            return False
        if self.verify_mode != other.verify_mode:
            return False
        if self.negotiated_alpn != other.negotiated_alpn:
            return False
        # String equality.
        if self.host.byte_length() != other.host.byte_length():
            return False
        var n = self.host.byte_length()
        var a = self.host.as_bytes()
        var b = other.host.as_bytes()
        var i = 0
        while i < n:
            if a[i] != b[i]:
                return False
            i = i + 1
        return True

    def __ne__(self, other: PoolKey) -> Bool:
        return not (self == other)

    def hash_u64(self) -> UInt64:
        """FNV-1a-style hash of the 5 fields. Used by the bucket map's
        linear-probe lookup (Mojo 1.0.0b1 Dict has Copyable-value
        constraints incompatible with OwnedPointer storage — see RFC
        §6.1; the in-tree pool uses a Slab + linear scan for;
        the hash is a fast-path discriminator).

        extends the fold to include `negotiated_alpn` so h1 and
        h2 keys hash to disjoint values even at the same host:port.
        """
        var h: UInt64 = UInt64(0xCBF29CE484222325)  # FNV offset basis
        var prime: UInt64 = UInt64(0x100000001B3)
        h = (h ^ UInt64(self.scheme)) * prime
        # 16-bit port -> 2 byte mixes.
        h = (h ^ UInt64(self.port & UInt16(0xFF))) * prime
        h = (h ^ UInt64((self.port >> UInt16(8)) & UInt16(0xFF))) * prime
        h = (h ^ UInt64(self.verify_mode)) * prime
        # ALPN discriminator (one extra byte mix).
        h = (h ^ UInt64(self.negotiated_alpn)) * prime
        var n = self.host.byte_length()
        var bytes = self.host.as_bytes()
        var i = 0
        while i < n:
            h = (h ^ UInt64(bytes[i])) * prime
            i = i + 1
        return h


# =============================================================================
# §3 — Pool-sizing knobs
# =============================================================================
#
# All knobs live in one POD struct so HttpClientConfig can carry one
# `pool_sizing: PoolSizingKnobs` field rather than 4+ scalars.
#
# Defaults match except where's "test-level (a) gate"
# carve-out narrows them (the production max_conns_per_host=256 is
# replaced by a smaller default of 32 here; the higher value is's
# concern once HTTPS + real TCP are wired).


@fieldwise_init
struct PoolSizingKnobs(
    Copyable, ImplicitlyCopyable, Movable, Deinitable,
):
    """Pool sizing tunables.

    Fields:
      max_conns_per_host    — hard cap on total in-use+idle+dialing
                              conns per PoolKey (a place NEEDS_DIAL
                              hands out counts). Default 32. Beyond this, checkouts
                              queue via PendingCheckout. (Production
                              loads may want 256.)
      max_idle_per_host     — cap on idle (reusable) conns kept in the
                              bucket. Default 16. Excess idle conns past
                              checkin are closed instead of pooled.
      recv_ring_size        — per-connection recv-ring size in bytes.
                              Default 65536 (64 KiB). NOT load-bearing in
                              (no recv-ring consumer here yet);
                              shipped for forward-compat with.
      idle_threshold_us     — eviction threshold; conns idle longer than
                              this are closed on the next evict_idle
                              sweep. Default 60_000_000 us (60s).
    """

    var max_conns_per_host: Int
    var max_idle_per_host: Int
    var recv_ring_size: Int
    var idle_threshold_us: Int

    @staticmethod
    def defaults() -> PoolSizingKnobs:
        return PoolSizingKnobs(
            max_conns_per_host=32,
            max_idle_per_host=16,
            recv_ring_size=64 * 1024,
            idle_threshold_us=60_000_000,
        )
