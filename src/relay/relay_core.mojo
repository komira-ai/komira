# =============================================================================
# src/relay/relay_core.mojo
#   The relay's connection table and its routing by share id.
# =============================================================================
#
# An in-memory table of the relay's live connections. Each connection is one of:
#   * a host, which publishes under an opaque share id and receives joiner input;
#   * a joiner, which subscribes to a share id, receives the host's frames and
#     sends input.
# Routing is by share id alone: the relay reads the share id (from the
# handshake) and each frame's opcode (data or control), and never reads a data
# frame's payload. Every payload is an opaque List[UInt8] copied byte for byte.
#
# The routing rule:
#   * a host's data frame goes to every joiner of the same share id;
#   * a joiner's data frame goes to the host of that share id, never to the other
#     joiners.
# Deciding who may host or join a share is not done here.
#
# The table has one owner and the relay steps it from one thread. It is a
# `Slab[RelayConnection]` of records that hold only owned values (integers, an
# owned String share id and owned byte lists); no pointer type appears in the
# public surface.
# =============================================================================

from containers.slab import Slab

from .ws_handshake import ROLE_HOST, ROLE_JOINER
from .ws_frame import encode_frame, WsFrame


# Per-connection handshake / lifecycle phase.
comptime CONN_PHASE_HANDSHAKE: UInt8 = 0  # reading the HTTP upgrade request.
comptime CONN_PHASE_OPEN: UInt8 = 1  # upgraded; relaying opaque frames.
comptime CONN_PHASE_CLOSING: UInt8 = 2  # draining the final write, then close.


struct RelayConnection(Movable, Deinitable):
    """One live relay connection. Owns its raw fd, its routing identity (conn_id +
    share_id + role), its read-accumulation buffer (raw bytes off the socket,
    pre-handshake the HTTP head, post-handshake partial WS frames), and its
    pending OUTBOUND byte queue (encoded frames awaiting write to this fd).

    Every field is an owned value (Int, UInt8, String, List[UInt8]); the Slab
    stores the records by value."""

    var conn_id: Int
    var fd: Int32
    var phase: UInt8
    var role: UInt8
    var share_id: String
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
        self.share_id = String("")
        self.rx = List[UInt8]()
        self.tx = List[UInt8]()
        self.frames_in = 0


@fieldwise_init
struct SessionStats(Copyable, Movable, Deinitable):
    """A point-in-time count of the open connections of one share id: whether
    it has a host, and how many joiners. It carries no payload."""

    var share_id: String
    var has_host: Bool
    var joiner_count: Int


struct RelayRegistry(Movable, Deinitable):
    """The relay's connection table and share-id routing; the single owner of
    every live RelayConnection. Routing is by share-id match; payloads are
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
    # default (False, -1, CLOSING, ROLE_JOINER, "" or 0) for an id that is gone.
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
        var idx = self._index_of(conn_id)
        if idx < 0:
            return String("")
        return self._conns[idx].share_id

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
    # Promote a connection to OPEN after a successful handshake (records its
    # routing identity). The handshake metadata was parsed by the caller.
    # -------------------------------------------------------------------------
    def open_connection(
        mut self, conn_id: Int, share_id: String, role: UInt8
    ):
        var idx = self._index_of(conn_id)
        if idx < 0:
            return
        self._conns[idx].phase = CONN_PHASE_OPEN
        self._conns[idx].share_id = share_id
        self._conns[idx].role = role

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
    # (unmasked) and appends it to the tx queue of every open target on the same
    # share id; it copies the payload and never reads it. The targets:
    #   * source is a host:   every joiner on the same share id.
    #   * source is a joiner: the host (or hosts) on the same share id.
    # Returns the number of connections the frame was queued on. An unknown
    # source id queues nothing and returns 0.
    # -------------------------------------------------------------------------
    def route_data_frame(
        mut self, src_conn_id: Int, opcode: UInt8, payload: Span[UInt8, _]
    ) -> Int:
        var src_idx = self._index_of(src_conn_id)
        if src_idx < 0:
            return 0
        var share = self._conns[src_idx].share_id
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
            if self._conns[i].share_id != share:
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
            if (
                self._conns[i].phase == CONN_PHASE_OPEN
                and self._conns[i].share_id == share_id
            ):
                if self._conns[i].role == ROLE_HOST:
                    has_host = True
                else:
                    joiners += 1
            i += 1
        return SessionStats(share_id, has_host, joiners)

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
