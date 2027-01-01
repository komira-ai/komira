# =============================================================================
# async_rt.runtime.dial_deadline — the deadline of every TCP dial
# =============================================================================
# `TcpStream.connect` and `TcpStream.connect_v6` (runtime/tcp_stream.mojo)
# resolve their deadline and park slices here. `tcp_stream` imports every
# name below, so `from async_rt.runtime.tcp_stream import ...` still names
# them.
# =============================================================================

# =============================================================================
# THE DIAL DEADLINE — there is NO input that yields an unbounded dial.
# =============================================================================
#
# ⛔ THE DEFECT CLASS THIS CLOSES, AND IT IS A CLASS — NOT AN INSTANCE.
#
# `TcpStream.connect` is the ONE choke point every outbound TCP connection in
# this tree passes through: `Connector.connect` takes an ALREADY-RESOLVED
# `ip_be: UInt32` and bottoms out here, for `KernelTcpConnector`, for
# `TlsConnector` (which delegates), for `pg_tls`, for every future conformer.
# Until 2026-09-22 its deadline was an OPTIONAL ARGUMENT WHOSE DEFAULT WAS
# `Int32(-1)` = **park forever**, and the only reason production dials were
# bounded at all is that ONE conformer happened to pass a literal
# (`kernel_tcp._CONNECT_TIMEOUT_US`). A bound that has to be re-stated at each
# call site is missing at call site N+1 — and here N+1 had already arrived:
# `db_postgres/wire/pg_tls.mojo` and `komira_pipeline_runtime/socket_black_box_
# service.mojo` both dialled on the default and therefore on the UNBOUNDED arm.
#
# ⛔ AND THE UNBOUNDED ARM WAS ALSO WRONG ON ITS OWN TERMS. It did ONE
# `poll_completions(timeout_us=Int32(-1))` and then read `SO_ERROR` — exactly
# the premature read the bounded arm's own comment forbids by name, because
# `poll_completions` returns on ANY reactor event (a drained wake-eventfd
# contributes an EMPTY list and still ends the syscall; so does a FOREIGN fd's
# completion — invariant (ii), `stream_park.park_on_pending`). On a
# still-in-flight connect `SO_ERROR` reads 0, because EINPROGRESS lives in
# `connect()`'s RETURN and not in the socket-level error. So a wake belonging
# to somebody else made this function hand back a socket that was NOT
# CONNECTED, and the caller's first write then parked in
# `_read_or_write_loop`'s `poll_completions(-1)` — a permanent, zero-egress,
# zero-stdout hang of the calling thread. On a single-threaded serve loop
# (typical for a small service) that is a total outage of every route.
#
# ── THE RULE ─────────────────────────────────────────────────────────────────
#
# FAIL-SAFE BY CONSTRUCTION, the same shape `tls_connector._resolve_handshake_
# deadline_us` already ships one layer up: every rejection path (unset, zero,
# negative, the historical `-1` sentinel) returns the DEFAULT. There is no
# input that yields "no deadline". A caller that knows its own share states it
# and gets it VERBATIM; a caller that states nothing gets a bound anyway.
#
# ⚠ THIS IS NOT A TUNING KNOB AND MUST NOT BE READ AS ONE. `KernelTcpConnector`
# still states 5s and still gets 5s. What changed is what happens when NOBODY
# states anything, which used to be "wait forever" and is now "10s".
#
# ⛔ AND IT IS DELIBERATELY NOT THREADED THROUGH `Connector.connect`. That
# trait has 22 conformers and takes an already-resolved address; a deadline
# parameter there would bound the TCP connect (bounded here) and the TLS
# handshake (already 30s wall) and would change NO worst case, while adding 22
# places for the next one to go missing. The deadline belongs at the ONE place
# every dial reaches.
#
# ⚠ WHAT THIS DOES **NOT** BOUND, STATED SO IT IS NOT MIS-CITED: DNS.
# `getaddrinfo(3)` runs STRICTLY BEFORE any connector is entered
# (`komira_http/client/client.mojo:_ip_be_from_host`), takes no timeout and
# cannot be cancelled. It remains the one structurally unbounded phase of a
# cold dial, and it is INVISIBLE to `container/network/*` on Cloud Run because
# the resolver is link-local. Bounding it needs a resolver this runtime can
# abandon, not a check at a call site. Named, not silently omitted.
# =============================================================================

comptime CONNECT_DEADLINE_DEFAULT_US: Int32 = Int32(10_000_000)
"""The dial deadline for a caller that states none (10s).

⚠ DERIVED, NOT MEASURED, AND SAID SO. The only number in this tree anybody
has ever AUTHORED for a TCP dial is `kernel_tcp._CONNECT_TIMEOUT_US` (5s), and
the only ceiling a dial provably runs inside is a Cloud Run request (300s).
10s is 2x the one authored bound and far under the one real ceiling; it is not
a claim about how long a dial takes, because nothing here measured that. The
number is not the point — the point is that "nobody stated a deadline" and
"wait forever" stop being the same bytes. If a real dial-latency distribution
is ever measured, THIS is the line that should change."""

comptime CONNECT_PARK_SLICE_US: Int64 = 50_000
"""The bounded park slice inside the dial loop (50ms).

⚠ HOW LONG ONE PARK MAY BLOCK, NOT HOW LONG THE DIAL MAY TAKE. Conflating the
two is the bug `tls_connector.mojo`'s banner describes. The slice exists so
a park that is woken by nothing (or by somebody else's completion) RETURNS to
the loop, which re-reads the monotonic clock and can therefore fail the dial;
the DEADLINE is what ends it."""

comptime CONNECT_DEADLINE_EXPIRED: Int64 = Int64(-1)
"""`connect_park_slice_us`'s verdict "the deadline has passed — raise, do not
park". A distinguished NEGATIVE value, because every legal slice is >= 1: a
caller cannot mistake it for a timeout to pass to `poll_completions`, which is
precisely how "remaining budget went negative" becomes "unbounded wait"
elsewhere."""


def resolve_connect_timeout_us(requested: Int32) -> Int32:
    """The dial deadline a connect actually gets, in microseconds. ALWAYS > 0.

    THE TABLE (there is no other outcome):

      requested > 0   -> requested, VERBATIM. A caller that knows its own share
                         keeps it (`KernelTcpConnector`'s 5s).
      requested <= 0  -> CONNECT_DEADLINE_DEFAULT_US. Covers unset (`0`), the
                         historical "unbounded" sentinel (`-1`), and a
                         remaining-budget subtraction that went NEGATIVE —
                         which is the shape that turns a bound into its
                         opposite in the direction that fails OPEN.

    ⛔ THERE IS NO ARM THAT RETURNS A NON-POSITIVE VALUE, AND THAT IS THE WHOLE
    FUNCTION. A `0` returned here would be read downstream as "no timeout" by
    `Reactor.poll_completions` (which maps `0` to a non-blocking poll and any
    NEGATIVE to `epoll_wait(-1)`, i.e. block forever), so the one thing this
    must never do is pass a caller's zero through."""
    if requested <= Int32(0):
        return CONNECT_DEADLINE_DEFAULT_US
    return requested


def connect_park_slice_us(deadline_ns: Int64, now_ns: Int64) -> Int64:
    """The next bounded park slice for the dial loop, or
    `CONNECT_DEADLINE_EXPIRED` when the deadline has passed.

    THE TERMINATION ARGUMENT, in three lines, because this is the recurrence
    the whole wedge class lives in:

      1. The verdict is computed from a FRESHLY READ monotonic `now_ns` every
         iteration, never from a remaining-budget counter carried across them.
         A counter can be decremented by the wrong amount; a clock cannot.
      2. Every slice is CLAMPED to the remaining time, so the loop can never
         park past its own deadline, and
      3. every slice is at least 1 microsecond, so the clock STRICTLY advances
         on every iteration and the loop cannot spin between clock ticks.

    (1) + (2) + (3) ⇒ the loop reaches `CONNECT_DEADLINE_EXPIRED` in at most
    `ceil(budget_us / CONNECT_PARK_SLICE_US) + 1` iterations, for EVERY
    reachable `(deadline_ns, now_ns)` pair. `test_tcp_connect_dial_deadline.mojo`
    drives that to exhaustion rather than asserting the bound exists."""
    var remaining_ns = deadline_ns - now_ns
    if remaining_ns <= Int64(0):
        return CONNECT_DEADLINE_EXPIRED
    var remaining_us = remaining_ns // Int64(1000)
    var slice_us = remaining_us
    if slice_us > CONNECT_PARK_SLICE_US:
        slice_us = CONNECT_PARK_SLICE_US
    if slice_us <= Int64(0):
        # Sub-microsecond remainder. Park for the smallest observable slice
        # rather than 0: `poll_completions(0)` is a NON-BLOCKING poll, so a 0
        # here would pin a core until the clock ticked over.
        slice_us = Int64(1)
    return slice_us
