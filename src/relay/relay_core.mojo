# =============================================================================
# src/relay/relay_core.mojo
#   The relay's connection table: routing by share, and the app-scoped
#   publish, send, close and list.
# =============================================================================
#
# An in-memory table of the relay's live connections. A connection opened by
# a ticket carries the ticket's app, sub, shares and id, and is one of:
#   * a host: the ticket's `sub` is its app's own name (an endpoint the app
#     runs). It sends data frames to the joiners of its shares and receives
#     their input;
#   * a joiner: any other `sub` (a person). It receives its host's frames and
#     sends input.
# Routing is by share alone: the relay reads the shares (from the ticket) and
# each frame's opcode (data or control), and never reads a data frame's
# payload. Every payload is an opaque List[UInt8] copied byte for byte.
#
# The routing rule:
#   * a host's data frame goes to every joiner that shares a share with it;
#   * a joiner's data frame goes to the hosts that share a share with it, never
#     to the other joiners.
# Who may subscribe to a share is decided by the app when it asks for the
# ticket, never here.
#
# The app-scoped calls (`publish`, `send_signal`, `close_where`, `rows`) see
# only the open connections whose ticket names the calling app. Anything else
# behaves as if it did not exist: it counts 0 and is never listed. A signal is
# queued only on the connections open when the call runs: none is kept for a
# connection that comes later.
#
# The table has one owner and the relay steps it from one thread. It is a
# `Slab[RelayConnection]` of records that hold only owned values (integers, an
# owned String share id and owned byte lists); no pointer type appears in the
# public surface.
# =============================================================================

from containers.slab import Slab

from .relay_ticket import Ticket
from .ws_frame import encode_frame


# A connection's routing role (see the file header).
comptime ROLE_HOST: UInt8 = 0
comptime ROLE_JOINER: UInt8 = 1

# What `close_where` matches on.
comptime CLOSE_BY_CONN: UInt8 = 0
comptime CLOSE_BY_SUB: UInt8 = 1
comptime CLOSE_BY_SHARE: UInt8 = 2

comptime _HEX: String = "0123456789abcdef"


# Per-connection handshake / lifecycle phase.
comptime CONN_PHASE_HANDSHAKE: UInt8 = 0  # reading the HTTP upgrade request.
comptime CONN_PHASE_OPEN: UInt8 = 1  # upgraded; relaying opaque frames.
comptime CONN_PHASE_CLOSING: UInt8 = 2  # draining the final write, then close.


struct RelayConnection(Movable, Deinitable):
    """One live relay connection. Owns its raw fd, its routing identity (conn_id,
    shares and role), the ticket it was opened with (app, sub, ticket id and
    the time it opened), its read-accumulation buffer (raw bytes off the
    socket, pre-handshake the HTTP head, post-handshake partial WS frames),
    and its pending OUTBOUND byte queue (encoded frames awaiting write to
    this fd).

    Every field is an owned value (Int, UInt8, String, List); the Slab stores
    the records by value."""

    var conn_id: Int
    var fd: Int32
    var phase: UInt8
    var role: UInt8
    var shares: List[String]
    var app: String
    var sub: String
    var ticket_id: String
    var opened_at: Int64
    # Raw bytes accumulated off the socket but not yet consumed (the HTTP head
    # during handshake; partial frame tails after upgrade).
    var rx: List[UInt8]
    # Encoded bytes queued to write to this fd (fan-out targets append here; the
    # serve loop drains it to the socket).
    var tx: List[UInt8]
    # The number of data frames this connection has sent to the relay (a host's
    # output, a joiner's input), counted by `route_data_frame`.
    var frames_in: Int

    def __init__(out self, conn_id: Int, fd: Int32):
        self.conn_id = conn_id
        self.fd = fd
        self.phase = CONN_PHASE_HANDSHAKE
        self.role = ROLE_JOINER
        self.shares = List[String]()
        self.app = String("")
        self.sub = String("")
        self.ticket_id = String("")
        self.opened_at = 0
        self.rx = List[UInt8]()
        self.tx = List[UInt8]()
        self.frames_in = 0


@fieldwise_init
struct ConnRow(Copyable, Movable):
    """One open connection as `list` shows it: its id (`c_` and 16 hex
    digits), its ticket's sub, ticket id and shares, and when it opened (Unix
    seconds). It carries no payload."""

    var conn: String
    var sub: String
    var ticket: String
    var shares: List[String]
    var opened_at: Int64


@fieldwise_init
struct ConnPage(Movable):
    """A page of `rows`: the rows, and whether more follow the last one."""

    var rows: List[ConnRow]
    var more: Bool


def conn_name(conn_id: Int) -> String:
    """`c_` and the id as 16 lowercase hex digits."""
    var hex = _HEX.as_bytes()
    var out = String("c_")
    var shift = 60
    while shift >= 0:
        out += chr(Int(hex[(conn_id >> shift) & 0xF]))
        shift -= 4
    return out^


def conn_id_of_name(name: String) -> Int:
    """The id `conn_name` wrote into `name`, or -1 when `name` is not `c_`
    and 16 lowercase hex digits naming a positive id."""
    var b = name.as_bytes()
    if len(b) != 18 or b[0] != UInt8(0x63) or b[1] != UInt8(0x5F):
        return -1
    var v = 0
    for i in range(2, 18):
        var c = b[i]
        var d: Int
        if c >= UInt8(0x30) and c <= UInt8(0x39):
            d = Int(c) - 0x30
        elif c >= UInt8(0x61) and c <= UInt8(0x66):
            d = Int(c) - 0x61 + 10
        else:
            return -1
        v = (v << 4) | d
    if v <= 0:
        return -1
    return v


def _holds(shares: List[String], share: String) -> Bool:
    for i in range(len(shares)):
        if shares[i] == share:
            return True
    return False


def _overlap(a: List[String], b: List[String]) -> Bool:
    for i in range(len(a)):
        if _holds(b, a[i]):
            return True
    return False


@fieldwise_init
struct SessionStats(Copyable, Movable, Deinitable):
    """A point-in-time count of the open connections subscribed to one share:
    whether it has a host, and how many joiners. It carries no payload."""

    var share_id: String
    var has_host: Bool
    var joiner_count: Int


struct RelayRegistry(Movable, Deinitable):
    """The relay's connection table and share routing; the single owner of
    every live RelayConnection. Routing is by shared share; payloads are
    opaque."""

    var _conns: Slab[RelayConnection]
    var _next_conn_id: Int

    def __init__(out self):
        self._conns = Slab[RelayConnection]()
        self._next_conn_id = 1

    def conn_count(self) -> Int:
        return self._conns.len()

    # -------------------------------------------------------------------------
    # Lifecycle: register / drop a connection.
    # -------------------------------------------------------------------------
    def register(mut self, fd: Int32) -> Int:
        """Add a new connection (phase=HANDSHAKE) for `fd`. Returns its conn_id."""
        var cid = self._next_conn_id
        self._next_conn_id += 1
        self._conns.append(RelayConnection(cid, fd))
        return cid

    def _index_of(self, conn_id: Int) -> Int:
        """Linear lookup of the slab index for `conn_id` (-1 if gone). Connection
        counts per relay are small, so a linear scan is enough."""
        var i = 0
        var n = self._conns.len()
        while i < n:
            if self._conns[i].conn_id == conn_id:
                return i
            i += 1
        return -1

    def drop(mut self, conn_id: Int) -> Int32:
        """Remove the connection for `conn_id` and return its fd (so the caller
        can close it). Returns -1 if already gone. Uses swap_remove: the last
        record moves into the freed slot, which changes the order in which a
        serve step visits the connections; routing itself is by share id."""
        var idx = self._index_of(conn_id)
        if idx < 0:
            return Int32(-1)
        var fd = self._conns[idx].fd
        var removed = self._conns.swap_remove(idx)
        _ = removed^
        return fd

    # -------------------------------------------------------------------------
    # Connection-record access by conn_id. Each returns a copied value, and a
    # default (False, -1, CLOSING, ROLE_JOINER, "", an empty list or 0) for an
    # id that is gone.
    # -------------------------------------------------------------------------
    def has(self, conn_id: Int) -> Bool:
        return self._index_of(conn_id) >= 0

    def fd_of(self, conn_id: Int) -> Int32:
        var idx = self._index_of(conn_id)
        if idx < 0:
            return Int32(-1)
        return self._conns[idx].fd

    def phase_of(self, conn_id: Int) -> UInt8:
        var idx = self._index_of(conn_id)
        if idx < 0:
            return CONN_PHASE_CLOSING
        return self._conns[idx].phase

    def role_of(self, conn_id: Int) -> UInt8:
        var idx = self._index_of(conn_id)
        if idx < 0:
            return ROLE_JOINER
        return self._conns[idx].role

    def share_of(self, conn_id: Int) -> String:
        """The connection's first share, or "" when it has none."""
        var idx = self._index_of(conn_id)
        if idx < 0 or len(self._conns[idx].shares) == 0:
            return String("")
        return self._conns[idx].shares[0].copy()

    def shares_of(self, conn_id: Int) -> List[String]:
        var idx = self._index_of(conn_id)
        if idx < 0:
            return List[String]()
        return self._conns[idx].shares.copy()

    def app_of(self, conn_id: Int) -> String:
        var idx = self._index_of(conn_id)
        if idx < 0:
            return String("")
        return self._conns[idx].app.copy()

    def sub_of(self, conn_id: Int) -> String:
        var idx = self._index_of(conn_id)
        if idx < 0:
            return String("")
        return self._conns[idx].sub.copy()

    def frames_in_of(self, conn_id: Int) -> Int:
        var idx = self._index_of(conn_id)
        if idx < 0:
            return 0
        return self._conns[idx].frames_in

    # -------------------------------------------------------------------------
    # rx (read-accumulation) buffer access.
    # -------------------------------------------------------------------------
    def rx_append(mut self, conn_id: Int, bytes: Span[UInt8, _]):
        var idx = self._index_of(conn_id)
        if idx < 0:
            return
        var i = 0
        while i < len(bytes):
            self._conns[idx].rx.append(bytes[i])
            i += 1

    def rx_len(self, conn_id: Int) -> Int:
        var idx = self._index_of(conn_id)
        if idx < 0:
            return 0
        return len(self._conns[idx].rx)

    def rx_snapshot(self, conn_id: Int) -> List[UInt8]:
        """A COPY of the current rx buffer (so the caller can run a non-mutating
        parse attempt without holding a slab ref across registry mutations)."""
        var out = List[UInt8]()
        var idx = self._index_of(conn_id)
        if idx < 0:
            return out^
        ref rx = self._conns[idx].rx
        out.reserve(len(rx))
        var i = 0
        while i < len(rx):
            out.append(rx[i])
            i += 1
        return out^

    def rx_consume(mut self, conn_id: Int, n: Int):
        """Drop the first `n` bytes of the rx buffer (after consuming a head /
        frame). Slides the tail down."""
        var idx = self._index_of(conn_id)
        if idx < 0:
            return
        ref rx = self._conns[idx].rx
        if n <= 0:
            return
        if n >= len(rx):
            rx.clear()
            return
        var tail = List[UInt8]()
        tail.reserve(len(rx) - n)
        var i = n
        while i < len(rx):
            tail.append(rx[i])
            i += 1
        rx.clear()
        var j = 0
        while j < len(tail):
            rx.append(tail[j])
            j += 1

    # -------------------------------------------------------------------------
    # tx (write) queue access.
    # -------------------------------------------------------------------------
    def tx_enqueue(mut self, conn_id: Int, bytes: Span[UInt8, _]):
        var idx = self._index_of(conn_id)
        if idx < 0:
            return
        var i = 0
        while i < len(bytes):
            self._conns[idx].tx.append(bytes[i])
            i += 1

    def tx_len(self, conn_id: Int) -> Int:
        var idx = self._index_of(conn_id)
        if idx < 0:
            return 0
        return len(self._conns[idx].tx)

    def tx_snapshot(self, conn_id: Int) -> List[UInt8]:
        var out = List[UInt8]()
        var idx = self._index_of(conn_id)
        if idx < 0:
            return out^
        ref tx = self._conns[idx].tx
        out.reserve(len(tx))
        var i = 0
        while i < len(tx):
            out.append(tx[i])
            i += 1
        return out^

    def tx_consume(mut self, conn_id: Int, n: Int):
        var idx = self._index_of(conn_id)
        if idx < 0:
            return
        ref tx = self._conns[idx].tx
        if n <= 0:
            return
        if n >= len(tx):
            tx.clear()
            return
        var tail = List[UInt8]()
        tail.reserve(len(tx) - n)
        var i = n
        while i < len(tx):
            tail.append(tx[i])
            i += 1
        tx.clear()
        var j = 0
        while j < len(tail):
            tx.append(tail[j])
            j += 1

    # -------------------------------------------------------------------------
    # Promote a connection to OPEN. `open_ticketed` records what a checked
    # ticket names after a successful handshake; `open_connection` is the
    # table alone: one share and a role, with no ticket and no app, so no
    # app-scoped call ever sees it.
    # -------------------------------------------------------------------------
    def open_connection(
        mut self, conn_id: Int, share_id: String, role: UInt8
    ):
        var idx = self._index_of(conn_id)
        if idx < 0:
            return
        self._conns[idx].phase = CONN_PHASE_OPEN
        self._conns[idx].shares = List[String]()
        self._conns[idx].shares.append(share_id.copy())
        self._conns[idx].role = role

    def open_ticketed(mut self, conn_id: Int, ticket: Ticket, opened_at: Int64):
        """Open `conn_id` for `ticket`: a host when its sub is its app's
        name, else a joiner."""
        var idx = self._index_of(conn_id)
        if idx < 0:
            return
        self._conns[idx].phase = CONN_PHASE_OPEN
        self._conns[idx].shares = ticket.shares.copy()
        self._conns[idx].app = ticket.app.copy()
        self._conns[idx].sub = ticket.sub.copy()
        self._conns[idx].ticket_id = ticket.jti.copy()
        self._conns[idx].opened_at = opened_at
        self._conns[idx].role = (
            ROLE_HOST if ticket.sub == ticket.app else ROLE_JOINER
        )

    def mark_closing(mut self, conn_id: Int):
        var idx = self._index_of(conn_id)
        if idx < 0:
            return
        self._conns[idx].phase = CONN_PHASE_CLOSING

    # -------------------------------------------------------------------------
    # Routing: fan out an opaque frame from `src_conn_id`.
    #
    # `opcode` and `payload` come from the source socket's decoded frame. The
    # relay encodes the same opcode and the same payload as a server frame
    # (unmasked) and appends it to the tx queue of every open target that
    # shares a share with the source; it copies the payload and never reads
    # it, and queues it once per target. The targets:
    #   * source is a host:   every such joiner.
    #   * source is a joiner: every such host.
    # Returns the number of connections the frame was queued on. An unknown
    # source id queues nothing and returns 0.
    # -------------------------------------------------------------------------
    def route_data_frame(
        mut self, src_conn_id: Int, opcode: UInt8, payload: Span[UInt8, _]
    ) -> Int:
        var src_idx = self._index_of(src_conn_id)
        if src_idx < 0:
            return 0
        var shares = self._conns[src_idx].shares.copy()
        var src_role = self._conns[src_idx].role
        self._conns[src_idx].frames_in += 1

        # Encode the outbound frame once (opaque payload, unmasked) and copy the
        # same bytes to every target.
        var encoded = encode_frame(opcode, payload)

        var delivered = 0
        var i = 0
        var n = self._conns.len()
        while i < n:
            if i == src_idx:
                i += 1
                continue
            if self._conns[i].phase != CONN_PHASE_OPEN:
                i += 1
                continue
            if not _overlap(self._conns[i].shares, shares):
                i += 1
                continue
            # Routing predicate: host->joiners, joiner->host.
            var tgt_role = self._conns[i].role
            var deliver = False
            if src_role == ROLE_HOST and tgt_role == ROLE_JOINER:
                deliver = True
            elif src_role == ROLE_JOINER and tgt_role == ROLE_HOST:
                deliver = True
            if deliver:
                var k = 0
                while k < len(encoded):
                    self._conns[i].tx.append(encoded[k])
                    k += 1
                delivered += 1
            i += 1
        return delivered

    # -------------------------------------------------------------------------
    # Counts per share id and the list of live ids (no payload).
    # -------------------------------------------------------------------------
    def stats_for(self, share_id: String) -> SessionStats:
        var has_host = False
        var joiners = 0
        var i = 0
        var n = self._conns.len()
        while i < n:
            if self._conns[i].phase == CONN_PHASE_OPEN and _holds(
                self._conns[i].shares, share_id
            ):
                if self._conns[i].role == ROLE_HOST:
                    has_host = True
                else:
                    joiners += 1
            i += 1
        return SessionStats(share_id, has_host, joiners)

    # -------------------------------------------------------------------------
    # The app-scoped calls (see the file header).
    # -------------------------------------------------------------------------
    def _is_apps(self, i: Int, app: String) -> Bool:
        return (
            self._conns[i].phase == CONN_PHASE_OPEN
            and self._conns[i].app == app
        )

    def publish(mut self, app: String, share: String, frame: List[UInt8]) -> Int:
        """Queue `frame` on every open connection of `app` subscribed to
        `share`; returns how many."""
        var delivered = 0
        for i in range(self._conns.len()):
            if self._is_apps(i, app) and _holds(self._conns[i].shares, share):
                self._conns[i].tx.extend(Span[UInt8](frame))
                delivered += 1
        return delivered

    def send_signal(
        mut self, app: String, conn_id: Int, frame: List[UInt8]
    ) -> Int:
        """Queue `frame` on `conn_id` when it is open and `app`'s; returns 1,
        else 0."""
        var idx = self._index_of(conn_id)
        if idx < 0 or not self._is_apps(idx, app):
            return 0
        self._conns[idx].tx.extend(Span[UInt8](frame))
        return 1

    def close_where(
        mut self, app: String, by: UInt8, value: String, frame: List[UInt8]
    ) -> Int:
        """Queue `frame` (a CLOSE) on every open connection of `app` that
        matches, and mark each closing; returns how many. `by` is
        `CLOSE_BY_CONN` (`value` a conn id name), `CLOSE_BY_SUB` or
        `CLOSE_BY_SHARE`."""
        var target = conn_id_of_name(value) if by == CLOSE_BY_CONN else -1
        var closed = 0
        for i in range(self._conns.len()):
            if not self._is_apps(i, app):
                continue
            var hit: Bool
            if by == CLOSE_BY_CONN:
                hit = self._conns[i].conn_id == target
            elif by == CLOSE_BY_SUB:
                hit = self._conns[i].sub == value
            else:
                hit = _holds(self._conns[i].shares, value)
            if hit:
                self._conns[i].tx.extend(Span[UInt8](frame))
                self._conns[i].phase = CONN_PHASE_CLOSING
                closed += 1
        return closed

    def rows(
        self,
        app: String,
        share: Optional[String],
        sub: Optional[String],
        after: Int,
        limit: Int,
    ) -> ConnPage:
        """The open connections of `app` with an id above `after`, in id
        order, at most `limit`, kept to those subscribed to `share` and of
        `sub` when given."""
        var ids = List[Int]()
        for i in range(self._conns.len()):
            if not self._is_apps(i, app) or self._conns[i].conn_id <= after:
                continue
            if share and not _holds(self._conns[i].shares, share.value()):
                continue
            if sub and self._conns[i].sub != sub.value():
                continue
            ids.append(self._conns[i].conn_id)
        sort(ids)
        var out = List[ConnRow]()
        for k in range(min(limit, len(ids))):
            ref c = self._conns[self._index_of(ids[k])]
            out.append(
                ConnRow(
                    conn_name(c.conn_id),
                    c.sub.copy(),
                    c.ticket_id.copy(),
                    c.shares.copy(),
                    c.opened_at,
                )
            )
        return ConnPage(out^, len(ids) > limit)

    def all_conn_ids(self) -> List[Int]:
        """Snapshot of every live conn_id (so a serve loop can iterate without
        holding a slab ref across mutations)."""
        var out = List[Int]()
        var i = 0
        var n = self._conns.len()
        while i < n:
            out.append(self._conns[i].conn_id)
            i += 1
        return out^
