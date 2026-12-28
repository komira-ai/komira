# =============================================================================
# test_ids.mojo: the checked values the six calls take.
#
# Each id is accepted at the edges of its grammar and refused one byte past
# them, with the exact `relay: <code>` text and never the refused value:
#   * ShareId: 1 and 8 segments, a 64-byte segment and 200 bytes in all are
#     accepted; no segment, 9 segments, a 65-byte segment, 201 bytes, an
#     empty segment, a bad byte and an app name outside its grammar are
#     `bad_share`;
#   * ConnId: `c_` and 16 lowercase hex; 15 or 17 digits, upper case and
#     another prefix are `bad_conn`;
#   * TicketId: 16 and 64 base64url characters; 15, 65 and a `.` are
#     `bad_ticket_id`;
#   * BridgeId: `b_` and 16 lowercase hex; one digit short, upper case and
#     another prefix are `bad_bridge`;
#   * Signal: a ref and a cursor at their maximum lengths; an empty ref, a
#     257-byte ref, a 129-byte cursor and a space are `bad_ref` and
#     `bad_cursor`;
#   * a sub of 1 and 256 printable bytes; an empty one, 257 bytes and a
#     space are `bad_body`, for `CloseTarget.sub` and `ConnFilter`;
#   * CloseTarget names one member, the one it was made with;
#     ConnFilter and BridgeOptions default to nothing set.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from relay_sdk import (
    CLOSE_TARGET_BRIDGE,
    CLOSE_TARGET_CONN,
    CLOSE_TARGET_SHARE,
    CLOSE_TARGET_SUB,
    BridgeId,
    BridgeOptions,
    CloseTarget,
    ConnFilter,
    ConnId,
    ShareId,
    Signal,
    TicketId,
    check_subject,
    is_bridge_name,
)


def _repeat(s: String, n: Int) -> String:
    var out = String("")
    for _ in range(n):
        out += s
    return out^


def _share_error(value: String) -> String:
    try:
        _ = ShareId(value)
        return String("accepted")
    except e:
        return String(e)


def _conn_error(value: String) -> String:
    try:
        _ = ConnId(value)
        return String("accepted")
    except e:
        return String(e)


def _ticket_error(value: String) -> String:
    try:
        _ = TicketId(value)
        return String("accepted")
    except e:
        return String(e)


def _bridge_error(value: String) -> String:
    try:
        _ = BridgeId(value)
        return String("accepted")
    except e:
        return String(e)


def _signal_error(ref_: String, cursor: Optional[String]) -> String:
    try:
        _ = Signal(ref_, cursor)
        return String("accepted")
    except e:
        return String(e)


def _sub_error(sub: String) -> String:
    try:
        check_subject(sub)
        return String("accepted")
    except e:
        return String(e)


def test_share_id_grammar() raises:
    assert_equal(ShareId("demo/a").value(), "demo/a")
    assert_equal(_share_error("demo/" + _repeat("x", 64)), "accepted")
    assert_equal(_share_error("demo" + _repeat("/s", 8)), "accepted")
    # 5 + 3 * 65 = 200 bytes; a longer app name makes it 201, every segment
    # still in its grammar.
    var segments = _repeat("/" + _repeat("x", 64), 3)
    var long = String("demox") + segments
    assert_equal(long.byte_length(), 200)
    assert_equal(_share_error(long), "accepted")
    assert_equal(_share_error(String("demoxy") + segments), "relay: bad_share", "201 bytes")
    assert_equal(_share_error("demo"), "relay: bad_share", "no segment")
    assert_equal(_share_error("demo" + _repeat("/s", 9)), "relay: bad_share", "nine segments")
    assert_equal(_share_error("demo/" + _repeat("x", 65)), "relay: bad_share", "a 65-byte segment")
    assert_equal(_share_error("demo//a"), "relay: bad_share", "an empty segment")
    assert_equal(_share_error("demo/a b"), "relay: bad_share", "a space")
    assert_equal(_share_error("Demo/a"), "relay: bad_share", "an app name in upper case")
    assert_equal(_share_error(""), "relay: bad_share")
    assert_true(ShareId("demo/a") == ShareId("demo/a"))
    assert_false(ShareId("demo/a") == ShareId("demo/b"))
    assert_equal(String(ShareId("demo/a")), "demo/a")


def test_conn_id_grammar() raises:
    assert_equal(ConnId("c_00000000000000ff").value(), "c_00000000000000ff")
    assert_equal(_conn_error("c_" + _repeat("0", 15)), "relay: bad_conn")
    assert_equal(_conn_error("c_" + _repeat("0", 17)), "relay: bad_conn")
    assert_equal(_conn_error("c_00000000000000FF"), "relay: bad_conn")
    assert_equal(_conn_error("b_00000000000000ff"), "relay: bad_conn")
    assert_true(ConnId("c_0000000000000001") == ConnId("c_0000000000000001"))
    assert_false(ConnId("c_0000000000000001") == ConnId("c_0000000000000002"))
    assert_equal(String(ConnId("c_0000000000000001")), "c_0000000000000001")


def test_ticket_id_grammar() raises:
    assert_equal(_ticket_error(_repeat("A", 16)), "accepted")
    assert_equal(_ticket_error(_repeat("z", 64)), "accepted")
    assert_equal(_ticket_error("q3Jt0kq1Vb8m2l9TQm7cXw"), "accepted")
    assert_equal(_ticket_error("ab-_" + _repeat("9", 12)), "accepted")
    assert_equal(_ticket_error(_repeat("A", 15)), "relay: bad_ticket_id")
    assert_equal(_ticket_error(_repeat("A", 65)), "relay: bad_ticket_id")
    assert_equal(_ticket_error(_repeat("A", 15) + "."), "relay: bad_ticket_id")
    assert_true(TicketId(_repeat("A", 16)) == TicketId(_repeat("A", 16)))
    assert_false(TicketId(_repeat("A", 16)) == TicketId(_repeat("B", 16)))
    assert_equal(String(TicketId(_repeat("A", 16))), _repeat("A", 16))


def test_bridge_id_grammar() raises:
    assert_equal(BridgeId("b_0123456789abcdef").value(), "b_0123456789abcdef")
    assert_true(is_bridge_name("b_0123456789abcdef"))
    assert_equal(_bridge_error("b_0123456789abcde"), "relay: bad_bridge")
    assert_equal(_bridge_error("b_0123456789abcdeF"), "relay: bad_bridge")
    assert_equal(_bridge_error("b_0123456789abcdeg"), "relay: bad_bridge")
    assert_equal(_bridge_error("c_0123456789abcdef"), "relay: bad_bridge")
    assert_equal(_bridge_error("bx0123456789abcdef"), "relay: bad_bridge")
    assert_equal(_bridge_error(""), "relay: bad_bridge")
    assert_true(BridgeId("b_0000000000000001") == BridgeId("b_0000000000000001"))
    assert_false(BridgeId("b_0000000000000001") == BridgeId("b_0000000000000002"))
    assert_equal(String(BridgeId("b_0000000000000001")), "b_0000000000000001")


def test_signal_grammar() raises:
    var s = Signal("inbox")
    assert_equal(s.ref_, "inbox")
    assert_false(Bool(s.cursor))
    var c = Signal("inbox", Optional[String]("c-000193"))
    assert_equal(c.cursor.value(), "c-000193")
    assert_equal(_signal_error(_repeat("r", 256), Optional[String](_repeat("c", 128))), "accepted")
    assert_equal(_signal_error("", Optional[String]()), "relay: bad_ref")
    assert_equal(_signal_error(_repeat("r", 257), Optional[String]()), "relay: bad_ref")
    assert_equal(_signal_error("a b", Optional[String]()), "relay: bad_ref")
    assert_equal(_signal_error("inbox", Optional[String](_repeat("c", 129))), "relay: bad_cursor")
    assert_equal(_signal_error("inbox", Optional[String]("a b")), "relay: bad_cursor")
    # The ref is checked first.
    assert_equal(_signal_error("", Optional[String]("a b")), "relay: bad_ref")


def test_subject_grammar() raises:
    assert_equal(_sub_error("u"), "accepted")
    assert_equal(_sub_error(_repeat("~", 256)), "accepted")
    assert_equal(_sub_error(""), "relay: bad_body")
    assert_equal(_sub_error(_repeat("u", 257)), "relay: bad_body")
    assert_equal(_sub_error("u 1"), "relay: bad_body")
    try:
        _ = CloseTarget.sub("u 1")
        assert_true(False, "a bad sub is refused")
    except e:
        assert_equal(String(e), "relay: bad_body")
    try:
        _ = ConnFilter(sub=Optional[String]("u 1"))
        assert_true(False, "a bad sub filter is refused")
    except e:
        assert_equal(String(e), "relay: bad_body")


def test_close_target_and_defaults() raises:
    var by_conn = CloseTarget.conn(ConnId("c_0000000000000001"))
    assert_equal(by_conn.kind(), CLOSE_TARGET_CONN)
    assert_equal(by_conn.member(), "conn")
    assert_equal(by_conn.value(), "c_0000000000000001")
    var by_bridge = CloseTarget.bridge(BridgeId("b_0000000000000001"))
    assert_equal(by_bridge.kind(), CLOSE_TARGET_BRIDGE)
    assert_equal(by_bridge.member(), "bridge")
    var by_sub = CloseTarget.sub("u-1")
    assert_equal(by_sub.kind(), CLOSE_TARGET_SUB)
    assert_equal(by_sub.member(), "sub")
    assert_equal(by_sub.value(), "u-1")
    var by_share = CloseTarget.share(ShareId("demo/a"))
    assert_equal(by_share.kind(), CLOSE_TARGET_SHARE)
    assert_equal(by_share.member(), "share")

    var none = ConnFilter()
    assert_false(Bool(none.share))
    assert_false(Bool(none.sub))
    var both = ConnFilter(share=Optional[ShareId](ShareId("demo/a")), sub=Optional[String]("u-1"))
    assert_equal(both.share.value().value(), "demo/a")
    assert_equal(both.sub.value(), "u-1")

    var defaults = BridgeOptions()
    assert_false(Bool(defaults.idle_timeout_s))
    assert_false(Bool(defaults.max_age_s))
    var set = BridgeOptions(idle_timeout_s=Optional[Int](60), max_age_s=Optional[Int](86400))
    assert_equal(set.idle_timeout_s.value(), 60)
    assert_equal(set.max_age_s.value(), 86400)


def main() raises:
    test_share_id_grammar()
    test_conn_id_grammar()
    test_ticket_id_grammar()
    test_bridge_id_grammar()
    test_signal_grammar()
    test_subject_grammar()
    test_close_target_and_defaults()
    print("PASS relay_sdk test_ids")
