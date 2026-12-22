# =============================================================================
# test_relay_core.mojo: the connection table and its routing, in memory.
#
# The registry never touches its fds, so these tests give it plain numbers.
# They prove: ids are given in order and never reused; every accessor answers
# its default for an id that is gone, and every mutator does nothing for one;
# rx and tx consume nothing, a part, or everything (and more than everything);
# a host's frame is queued, as the exact server frame, on every open joiner of
# its share and on nothing else (not the host, not a host of the same share, not
# a connection still in its handshake or closing, not another share); a
# joiner's frame on the host only; the counts per share; and the live ids after
# a drop. A connection opened by a ticket is a host when the ticket's sub is its
# app's name and a joiner otherwise, carries the ticket's app, sub and shares,
# and routes to every connection sharing any of its shares, once each.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from relay import (
    CONN_PHASE_CLOSING,
    CONN_PHASE_HANDSHAKE,
    CONN_PHASE_OPEN,
    ROLE_HOST,
    ROLE_JOINER,
    RelayRegistry,
    Ticket,
)
from websocket import WS_OP_BINARY, encode_frame


def _bytes(s: String) -> List[UInt8]:
    var b = s.as_bytes()
    var out = List[UInt8]()
    for i in range(len(b)):
        out.append(b[i])
    return out^


def _assert_bytes(got: List[UInt8], want: List[UInt8], what: String) raises:
    assert_equal(len(got), len(want), what + ": length")
    for i in range(len(want)):
        if got[i] != want[i]:
            raise Error(what + ": byte " + String(i) + " differs")


def test_ids_in_order_and_never_reused() raises:
    var reg = RelayRegistry()
    assert_equal(reg.conn_count(), 0)
    var a = reg.register(Int32(10))
    var b = reg.register(Int32(11))
    assert_equal(a, 1)
    assert_equal(b, 2)
    assert_equal(reg.drop(a), Int32(10), "drop returns the fd")
    var c = reg.register(Int32(12))
    assert_equal(c, 3, "a dropped id is not given again")
    assert_equal(reg.conn_count(), 2)
    assert_equal(reg.phase_of(c), CONN_PHASE_HANDSHAKE, "a new connection is in its handshake")
    assert_equal(reg.role_of(c), ROLE_JOINER)
    assert_equal(reg.share_of(c), "")
    assert_equal(reg.fd_of(c), Int32(12))


def test_gone_id_answers_defaults_and_changes_nothing() raises:
    var reg = RelayRegistry()
    var live = reg.register(Int32(5))
    reg.open_connection(live, "s", ROLE_HOST)
    var gone = 99
    assert_false(reg.has(gone))
    assert_equal(reg.fd_of(gone), Int32(-1))
    assert_equal(reg.phase_of(gone), CONN_PHASE_CLOSING)
    assert_equal(reg.role_of(gone), ROLE_JOINER)
    assert_equal(reg.share_of(gone), "")
    assert_equal(reg.frames_in_of(gone), 0)
    assert_equal(reg.rx_len(gone), 0)
    assert_equal(reg.tx_len(gone), 0)
    assert_equal(len(reg.rx_snapshot(gone)), 0)
    assert_equal(len(reg.tx_snapshot(gone)), 0)
    assert_equal(reg.drop(gone), Int32(-1))
    var payload = _bytes("x")
    assert_equal(reg.route_data_frame(gone, WS_OP_BINARY, Span[UInt8](payload)), 0)
    # Mutators on a gone id leave the live connection as it was.
    reg.rx_append(gone, Span[UInt8](payload))
    reg.rx_consume(gone, 1)
    reg.tx_enqueue(gone, Span[UInt8](payload))
    reg.tx_consume(gone, 1)
    reg.open_connection(gone, "other", ROLE_JOINER)
    reg.mark_closing(gone)
    assert_equal(reg.conn_count(), 1)
    assert_equal(reg.phase_of(live), CONN_PHASE_OPEN)
    assert_equal(reg.share_of(live), "s")
    assert_equal(reg.role_of(live), ROLE_HOST)
    assert_equal(reg.rx_len(live), 0)
    assert_equal(reg.tx_len(live), 0)


def test_rx_append_snapshot_and_consume() raises:
    var reg = RelayRegistry()
    var c = reg.register(Int32(3))
    reg.rx_append(c, Span[UInt8](_bytes("abcdef")))
    reg.rx_consume(c, 0)
    _assert_bytes(reg.rx_snapshot(c), _bytes("abcdef"), "consuming 0 keeps all")
    reg.rx_consume(c, -1)
    assert_equal(reg.rx_len(c), 6, "a negative count consumes nothing")
    reg.rx_consume(c, 2)
    _assert_bytes(reg.rx_snapshot(c), _bytes("cdef"), "the tail slides down")
    reg.rx_append(c, Span[UInt8](_bytes("gh")))
    _assert_bytes(reg.rx_snapshot(c), _bytes("cdefgh"), "appends after the tail")
    reg.rx_consume(c, 6)
    assert_equal(reg.rx_len(c), 0, "consuming exactly all empties it")
    reg.rx_append(c, Span[UInt8](_bytes("ij")))
    reg.rx_consume(c, 100)
    assert_equal(reg.rx_len(c), 0, "consuming more than all empties it")


def test_tx_enqueue_snapshot_and_consume() raises:
    var reg = RelayRegistry()
    var c = reg.register(Int32(4))
    reg.tx_enqueue(c, Span[UInt8](_bytes("uvwxyz")))
    reg.tx_consume(c, 0)
    assert_equal(reg.tx_len(c), 6)
    reg.tx_consume(c, -3)
    assert_equal(reg.tx_len(c), 6)
    reg.tx_consume(c, 4)
    _assert_bytes(reg.tx_snapshot(c), _bytes("yz"), "the tail slides down")
    reg.tx_consume(c, 2)
    assert_equal(reg.tx_len(c), 0)
    reg.tx_enqueue(c, Span[UInt8](_bytes("q")))
    reg.tx_consume(c, 50)
    assert_equal(reg.tx_len(c), 0)


def _server_frame(opcode: UInt8, payload: List[UInt8]) -> List[UInt8]:
    var out: List[UInt8] = [UInt8(0x80) | opcode, UInt8(len(payload))]
    for b in payload:
        out.append(b)
    return out^


def test_host_frame_routes_to_open_joiners_of_its_share_only() raises:
    var reg = RelayRegistry()
    var host = reg.register(Int32(20))
    var j1 = reg.register(Int32(21))
    var j2 = reg.register(Int32(22))
    var other_host = reg.register(Int32(23))
    var pending = reg.register(Int32(24))
    var closing = reg.register(Int32(25))
    var elsewhere = reg.register(Int32(26))
    reg.open_connection(host, "s", ROLE_HOST)
    reg.open_connection(j1, "s", ROLE_JOINER)
    reg.open_connection(j2, "s", ROLE_JOINER)
    reg.open_connection(other_host, "s", ROLE_HOST)
    reg.open_connection(closing, "s", ROLE_JOINER)
    reg.mark_closing(closing)
    reg.open_connection(elsewhere, "t", ROLE_JOINER)
    # `pending` stays in its handshake, with no share yet.

    var payload = _bytes("opaque")
    assert_equal(reg.route_data_frame(host, WS_OP_BINARY, Span[UInt8](payload)), 2)
    var want = _server_frame(WS_OP_BINARY, payload)
    _assert_bytes(reg.tx_snapshot(j1), want, "joiner 1's queue")
    _assert_bytes(reg.tx_snapshot(j2), want, "joiner 2's queue")
    for cid in [host, other_host, pending, closing, elsewhere]:
        assert_equal(reg.tx_len(cid), 0, "nothing for id " + String(cid))
    assert_equal(reg.frames_in_of(host), 1)
    assert_equal(reg.frames_in_of(j1), 0)

    var stats = reg.stats_for("s")
    assert_equal(stats.share_id, "s")
    assert_true(stats.has_host)
    assert_equal(stats.joiner_count, 2, "the closing joiner is not counted")
    var empty = reg.stats_for("nobody")
    assert_false(empty.has_host)
    assert_equal(empty.joiner_count, 0)


def test_joiner_frame_routes_to_the_host_only() raises:
    var reg = RelayRegistry()
    var host = reg.register(Int32(30))
    var j1 = reg.register(Int32(31))
    var j2 = reg.register(Int32(32))
    reg.open_connection(host, "s", ROLE_HOST)
    reg.open_connection(j1, "s", ROLE_JOINER)
    reg.open_connection(j2, "s", ROLE_JOINER)
    var payload = _bytes("in")
    assert_equal(reg.route_data_frame(j1, WS_OP_BINARY, Span[UInt8](payload)), 1)
    _assert_bytes(reg.tx_snapshot(host), _server_frame(WS_OP_BINARY, payload), "the host's queue")
    assert_equal(reg.tx_len(j2), 0, "not to the other joiner")
    assert_equal(reg.tx_len(j1), 0, "not back to the sender")
    assert_equal(reg.route_data_frame(j1, WS_OP_BINARY, Span[UInt8](payload)), 1)
    assert_equal(reg.frames_in_of(j1), 2, "each frame is counted")


def test_live_ids_after_a_drop() raises:
    var reg = RelayRegistry()
    var a = reg.register(Int32(40))
    var b = reg.register(Int32(41))
    var c = reg.register(Int32(42))
    _ = reg.drop(a)
    var ids = reg.all_conn_ids()
    assert_equal(len(ids), 2)
    var seen_b = False
    var seen_c = False
    for cid in ids:
        if cid == b:
            seen_b = True
        elif cid == c:
            seen_c = True
    assert_true(seen_b and seen_c, "the two live ids, and not the dropped one")
    assert_equal(reg.fd_of(c), Int32(42), "the moved record keeps its fd")


def _ticket(sub: String, app: String, shares: List[String]) -> Ticket:
    return Ticket(sub, app, shares.copy(), 7200, 100, 160, "t" + sub + "-0000000000000")


def test_ticketed_connections_route_across_shared_shares() raises:
    var reg = RelayRegistry()
    var host = reg.register(Int32(10))
    var both = reg.register(Int32(11))
    var one = reg.register(Int32(12))
    var none = reg.register(Int32(13))
    reg.open_ticketed(host, _ticket("demo", "demo", ["demo/a", "demo/b"]), 105)
    reg.open_ticketed(both, _ticket("u-1", "demo", ["demo/b", "demo/a"]), 106)
    reg.open_ticketed(one, _ticket("u-2", "demo", ["demo/b"]), 107)
    reg.open_ticketed(none, _ticket("u-3", "demo", ["demo/c"]), 108)
    assert_equal(reg.role_of(host), ROLE_HOST)
    assert_equal(reg.role_of(both), ROLE_JOINER)
    assert_equal(reg.app_of(one), "demo")
    assert_equal(reg.sub_of(one), "u-2")
    assert_equal(len(reg.shares_of(both)), 2)
    assert_equal(reg.share_of(both), "demo/b")

    var p = _bytes("opaque")
    assert_equal(reg.route_data_frame(host, WS_OP_BINARY, Span[UInt8](p)), 2)
    var want = encode_frame(WS_OP_BINARY, Span[UInt8](p))
    # Two shares in common, one copy.
    _assert_bytes(reg.tx_snapshot(both), want, "the joiner on both shares")
    _assert_bytes(reg.tx_snapshot(one), want, "the joiner on one share")
    assert_equal(reg.tx_len(none), 0)
    assert_equal(reg.route_data_frame(one, WS_OP_BINARY, Span[UInt8](p)), 1)
    assert_equal(reg.stats_for("demo/b").joiner_count, 2)
    assert_true(reg.stats_for("demo/a").has_host)


def test_gone_id_answers_defaults_for_ticket_fields() raises:
    var reg = RelayRegistry()
    assert_equal(reg.app_of(42), "")
    assert_equal(reg.sub_of(42), "")
    assert_equal(len(reg.shares_of(42)), 0)
    reg.open_ticketed(42, _ticket("u-1", "demo", ["demo/a"]), 1)
    assert_equal(reg.conn_count(), 0)
    # A connection with no share reads "" as its first share.
    var bare = reg.register(Int32(7))
    var empty = List[String]()
    reg.open_ticketed(bare, _ticket("demo", "demo", empty), 1)
    assert_equal(reg.share_of(bare), "")


def main() raises:
    test_ids_in_order_and_never_reused()
    test_gone_id_answers_defaults_and_changes_nothing()
    test_rx_append_snapshot_and_consume()
    test_tx_enqueue_snapshot_and_consume()
    test_host_frame_routes_to_open_joiners_of_its_share_only()
    test_joiner_frame_routes_to_the_host_only()
    test_live_ids_after_a_drop()
    test_ticketed_connections_route_across_shared_shares()
    test_gone_id_answers_defaults_for_ticket_fields()
    print("PASS relay test_relay_core")
