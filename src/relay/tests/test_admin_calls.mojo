# The admin calls without sockets: each request goes through
# `Relay.handle_admin` with a service token from the test issuer, against
# connections opened on the table with checked tickets (the fds are
# placeholders the table never uses). It holds:
#   * publish reaches every subscriber of its share, byte for byte as the
#     golden signal frame, and no socket of any other share or app;
#     `delivered` is that count;
#   * at most once: a socket that opens after a publish never receives it;
#     signals to one socket keep the order of the calls;
#   * send reaches one connection of the caller's, and none of another app's;
#   * close by conn, sub, share and bridge closes exactly the caller's
#     matching sockets with 4002 and returns the count; a closed socket gets
#     no later signal and is not listed;
#   * list: rows in conn order, the filters, the page token, the clamp to
#     500, and the exact row bytes, escaping included;
#   * a relay that restarted has nothing to list: its state is the
#     connections clients open again.

from std.testing import assert_equal, assert_false, assert_true

from http_auth import FixedAuthClock
from http_core.codec import HttpMethod, HttpRequest, HttpResponse
from jose import JwsVerifier
from jwks import parse_jwk_set
from komira_test_issuer import TestIssuer
from relay import (
    CONN_PHASE_CLOSING,
    CONN_PHASE_OPEN,
    Relay,
    Ticket,
    TicketPolicy,
    conn_id_of_name,
    conn_name,
    signal_frame,
)
from websocket import encode_close_code


comptime ISS = "https://id.example.test"
comptime AUD = "https://relay.example.test"
comptime ENV = "example"
comptime START: Int64 = 1800000000


def _issuer() raises -> TestIssuer:
    return TestIssuer(
        issuer=ISS,
        alg="ES256",
        typ="at+jwt",
        max_ttl_s=3600,
        leeway_s=0,
        publish_lead_s=0,
        seed="relay-admin-calls",
        now=START,
    )


def _relay(mut iss: TestIssuer) raises -> Relay[FixedAuthClock]:
    return Relay[FixedAuthClock](
        TicketPolicy(issuer=ISS, audience=AUD, environment_id=ENV),
        JwsVerifier("ES256", parse_jwk_set(iss.jwks())),
        FixedAuthClock(START),
    )


def _app_token(mut iss: TestIssuer, app: String) raises -> String:
    return iss.mint_user_token(
        subject=app, audience=AUD, client_id=app, scope=""
    )


def _open(
    mut relay: Relay[FixedAuthClock],
    app: String,
    sub: String,
    shares: List[String],
    jti: String,
) -> Int:
    var id = relay.registry().register(Int32(100 + relay.registry().conn_count()))
    relay.registry().open_ticketed(
        id, Ticket(sub, app, shares.copy(), 7200, START, START + 60, jti), START + 5
    )
    return id


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(s.as_bytes())
    return out^


def _call(
    mut relay: Relay[FixedAuthClock],
    token: String,
    method: HttpMethod,
    path: String,
    body: String,
    query: String = "",
) -> HttpResponse:
    var req = HttpRequest(method, path)
    req.query_string = query
    req.headers[String("authorization")] = String("Bearer ") + token
    req.body = _bytes(body)
    return relay.handle_admin(req)


def _text(r: HttpResponse) -> String:
    var out = String("")
    for i in range(len(r.body)):
        out += chr(Int(r.body[i]))
    return out^


def _ok(r: HttpResponse, body: String) raises:
    assert_equal(Int(r.status), 200, _text(r))
    assert_equal(_text(r), body)
    assert_equal(r.headers["content-type"], "application/json")
    assert_equal(r.headers["content-length"], String(len(r.body)))


def test_publish_reaches_only_share_subscribers() raises:
    var iss = _issuer()
    var relay = _relay(iss)
    var token = _app_token(iss, "notifications")
    var a1 = _open(relay, "notifications", "u-1", ["notifications/inbox/u-1"], "jti-a1-000000000001")
    var a2 = _open(
        relay, "notifications", "u-1",
        ["notifications/badge/u-1", "notifications/inbox/u-1"], "jti-a2-000000000001",
    )
    var a3 = _open(relay, "notifications", "u-2", ["notifications/inbox/u-2"], "jti-a3-000000000001")
    var b1 = _open(relay, "hub", "u-1", ["hub/registry"], "jti-b1-000000000001")
    # A connection opened on the table with no ticket belongs to no app.
    var bare = relay.registry().register(Int32(99))
    relay.registry().open_connection(bare, "notifications/inbox/u-1", 1)

    var r = _call(
        relay, token, HttpMethod.post(), "/v1/publish",
        '{"share":"notifications/inbox/u-1","ref":"inbox","cursor":"c-000193"}',
    )
    _ok(r, '{"delivered":2}')
    # The golden frame: FIN and TEXT, the length, then the fixed JSON.
    var text = String(
        '{"type":"stale","share":"notifications/inbox/u-1","ref":"inbox",'
        '"cursor":"c-000193"}'
    )
    var golden: List[UInt8] = [0x81, UInt8(text.byte_length())]
    golden.extend(text.as_bytes())
    assert_true(relay.registry().tx_snapshot(a1) == golden)
    assert_true(relay.registry().tx_snapshot(a2) == golden)
    assert_equal(relay.registry().tx_len(a3), 0)
    assert_equal(relay.registry().tx_len(b1), 0)
    assert_equal(relay.registry().tx_len(bare), 0)


def test_no_replay_for_a_late_subscriber_and_order_is_kept() raises:
    var iss = _issuer()
    var relay = _relay(iss)
    var token = _app_token(iss, "notifications")
    var publish = String('{"share":"notifications/inbox/u-1","ref":"inbox"}')
    _ok(_call(relay, token, HttpMethod.post(), "/v1/publish", publish), '{"delivered":0}')
    var late = _open(relay, "notifications", "u-1", ["notifications/inbox/u-1"], "jti-late-0000000001")
    assert_equal(relay.registry().tx_len(late), 0)
    _ok(
        _call(relay, token, HttpMethod.post(), "/v1/publish",
              '{"share":"notifications/inbox/u-1","ref":"first"}'),
        '{"delivered":1}',
    )
    _ok(
        _call(relay, token, HttpMethod.post(), "/v1/publish",
              '{"share":"notifications/inbox/u-1","ref":"second"}'),
        '{"delivered":1}',
    )
    var want = signal_frame(
        Optional[String](String("notifications/inbox/u-1")), "first", Optional[String]()
    )
    want.extend(
        Span[UInt8](
            signal_frame(
                Optional[String](String("notifications/inbox/u-1")), "second",
                Optional[String](),
            )
        )
    )
    assert_true(relay.registry().tx_snapshot(late) == want)


def test_send_reaches_one_connection_of_the_caller() raises:
    var iss = _issuer()
    var relay = _relay(iss)
    var token = _app_token(iss, "notifications")
    var mine = _open(relay, "notifications", "u-1", ["notifications/inbox/u-1"], "jti-send-0000000001")
    var theirs = _open(relay, "hub", "u-1", ["hub/registry"], "jti-send-0000000002")
    _ok(
        _call(relay, token, HttpMethod.post(), "/v1/send",
              String('{"conn":"') + conn_name(mine) + '","ref":"thread/42","cursor":"7"}'),
        '{"delivered":1}',
    )
    var golden = _bytes('{"type":"stale","ref":"thread/42","cursor":"7"}')
    var frame: List[UInt8] = [0x81, UInt8(len(golden))]
    frame.extend(Span[UInt8](golden))
    assert_true(relay.registry().tx_snapshot(mine) == frame)
    # Another app's connection, and one that does not exist, read as absent.
    _ok(
        _call(relay, token, HttpMethod.post(), "/v1/send",
              String('{"conn":"') + conn_name(theirs) + '","ref":"x"}'),
        '{"delivered":0}',
    )
    _ok(
        _call(relay, token, HttpMethod.post(), "/v1/send",
              '{"conn":"c_00000000000000ff","ref":"x"}'),
        '{"delivered":0}',
    )
    assert_equal(relay.registry().tx_len(theirs), 0)


def test_close_targets_close_exactly_the_callers_matching_sockets() raises:
    var iss = _issuer()
    var relay = _relay(iss)
    var token = _app_token(iss, "notifications")
    var c1 = _open(relay, "notifications", "u-1", ["notifications/inbox/u-1"], "jti-close-000000001")
    var c2 = _open(relay, "notifications", "u-2", ["notifications/inbox/u-2"], "jti-close-000000002")
    var c3 = _open(relay, "notifications", "u-2", ["notifications/badge/u-2"], "jti-close-000000003")
    var c4 = _open(relay, "notifications", "u-3", ["notifications/inbox/u-3"], "jti-close-000000004")
    var other = _open(relay, "hub", "u-2", ["hub/registry"], "jti-close-000000005")
    var close_4002: List[UInt8] = [0x88, 0x02, 0x0F, 0xA2]
    assert_true(encode_close_code(4002) == close_4002)

    _ok(
        _call(relay, token, HttpMethod.post(), "/v1/close",
              String('{"conn":"') + conn_name(c1) + '"}'),
        '{"closed":1}',
    )
    assert_true(relay.registry().tx_snapshot(c1) == close_4002)
    assert_equal(relay.registry().phase_of(c1), CONN_PHASE_CLOSING)
    # A closing socket is closed once.
    _ok(
        _call(relay, token, HttpMethod.post(), "/v1/close",
              String('{"conn":"') + conn_name(c1) + '"}'),
        '{"closed":0}',
    )
    _ok(_call(relay, token, HttpMethod.post(), "/v1/close", '{"sub":"u-2"}'), '{"closed":2}')
    assert_true(relay.registry().tx_snapshot(c2) == close_4002)
    assert_true(relay.registry().tx_snapshot(c3) == close_4002)
    assert_equal(relay.registry().phase_of(other), CONN_PHASE_OPEN)
    assert_equal(relay.registry().tx_len(other), 0)
    _ok(
        _call(relay, token, HttpMethod.post(), "/v1/close", '{"share":"notifications/inbox/u-3"}'),
        '{"closed":1}',
    )
    assert_true(relay.registry().tx_snapshot(c4) == close_4002)
    # No bridge exists, so a well-formed bridge id closes none.
    _ok(
        _call(relay, token, HttpMethod.post(), "/v1/close", '{"bridge":"b_00000000000000a1"}'),
        '{"closed":0}',
    )
    # Closed sockets get no signal and are not listed.
    _ok(
        _call(relay, token, HttpMethod.post(), "/v1/publish",
              '{"share":"notifications/inbox/u-2","ref":"x"}'),
        '{"delivered":0}',
    )
    _ok(
        _call(relay, token, HttpMethod.get(), "/v1/conns", ""),
        '{"conns":[],"next_page_token":""}',
    )


def test_list_rows_filters_and_pages() raises:
    var iss = _issuer()
    var relay = _relay(iss)
    var token = _app_token(iss, "notifications")
    var ids = List[Int]()
    for i in range(5):
        var shares: List[String] = ["notifications/inbox/u-" + String(i % 2)]
        ids.append(
            _open(relay, "notifications", "u-" + String(i % 2), shares,
                  "jti-list-00000000" + String(i) + "0")
        )
    # A sub holding a quote and a backslash is escaped in the reply.
    var odd = _open(relay, "notifications", 'q"\\', ["notifications/x/y"], "jti-list-0000000099")
    _ = _open(relay, "hub", "u-0", ["hub/registry"], "jti-list-0000000098")
    assert_equal(conn_id_of_name(conn_name(odd)), odd)

    var row = (
        String('{"conn":"') + conn_name(odd)
        + '","sub":"q\\"\\\\","ticket":"jti-list-0000000099",'
        + '"shares":["notifications/x/y"],"opened_at":1800000005}'
    )
    _ok(
        _call(relay, token, HttpMethod.get(), "/v1/conns", "", "sub=q%22%5C"),
        String('{"conns":[') + row + '],"next_page_token":""}',
    )
    # Page through u-0's three connections two at a time.
    var first = _call(
        relay, token, HttpMethod.get(), "/v1/conns", "",
        "share=notifications%2Finbox%2Fu-0&limit=2",
    )
    var t = _text(first)
    assert_equal(Int(first.status), 200)
    assert_true(t.find(conn_name(ids[0])).or_else(-1) >= 0)
    assert_true(t.find(conn_name(ids[2])).or_else(-1) >= 0)
    assert_true(t.find(conn_name(ids[4])).or_else(-1) < 0)
    assert_true(
        t.find(String('"next_page_token":"') + conn_name(ids[2]) + '"').or_else(-1) >= 0
    )
    var second = _call(
        relay, token, HttpMethod.get(), "/v1/conns", "",
        String("limit=2&share=notifications/inbox/u-0&page_token=")
        + conn_name(ids[2]),
    )
    var t2 = _text(second)
    assert_true(t2.find(conn_name(ids[4])).or_else(-1) >= 0)
    assert_true(t2.find(conn_name(ids[0])).or_else(-1) < 0)
    assert_true(t2.find('"next_page_token":""').or_else(-1) >= 0)
    # Rows are in conn order: ids[1] before ids[3].
    var all = _text(_call(relay, token, HttpMethod.get(), "/v1/conns", "", "sub=u-1&unknown=1"))
    var p1 = all.find(conn_name(ids[1])).or_else(-1)
    var p3 = all.find(conn_name(ids[3])).or_else(-1)
    assert_true(p1 >= 0 and p3 > p1)
    assert_true(all.find("hub/registry").or_else(-1) < 0)


def test_list_clamps_the_limit_to_500() raises:
    var iss = _issuer()
    var relay = _relay(iss)
    var token = _app_token(iss, "notifications")
    for i in range(501):
        var shares: List[String] = ["notifications/s/" + String(i)]
        _ = _open(relay, "notifications", "u-1", shares, "jti-clamp-" + String(100000000 + i))
    var r = _call(relay, token, HttpMethod.get(), "/v1/conns", "", "limit=100000")
    var t = _text(r)
    var rows = 0
    var at = t.find('"conn":').or_else(-1)
    while at >= 0:
        rows += 1
        at = t.find('"conn":', at + 1).or_else(-1)
    assert_equal(rows, 500)
    assert_true(t.find('"next_page_token":"c_').or_else(-1) >= 0)
    # The default page is 100 rows.
    var d = _text(_call(relay, token, HttpMethod.get(), "/v1/conns", ""))
    rows = 0
    at = d.find('"conn":').or_else(-1)
    while at >= 0:
        rows += 1
        at = d.find('"conn":', at + 1).or_else(-1)
    assert_equal(rows, 100)


def test_a_restarted_relay_has_nothing_to_list() raises:
    var iss = _issuer()
    var relay = _relay(iss)
    var token = _app_token(iss, "notifications")
    _ = _open(relay, "notifications", "u-1", ["notifications/inbox/u-1"], "jti-restart-0000001")
    var restarted = _relay(iss)
    _ok(
        _call(restarted, token, HttpMethod.get(), "/v1/conns", ""),
        '{"conns":[],"next_page_token":""}',
    )
    _ok(
        _call(restarted, token, HttpMethod.post(), "/v1/publish",
              '{"share":"notifications/inbox/u-1","ref":"inbox"}'),
        '{"delivered":0}',
    )
    assert_equal(restarted.spent_ticket_count(), 0)


def test_conn_names() raises:
    assert_equal(conn_name(1), "c_0000000000000001")
    assert_equal(conn_name(0xABCDEF), "c_0000000000abcdef")
    assert_equal(conn_id_of_name("c_0000000000abcdef"), 0xABCDEF)
    var bad: List[String] = [
        "c_0000000000000000",
        "c_000000000000000",
        "c_00000000000000001",
        "d_0000000000000001",
        "cx0000000000000001",
        "c_000000000000000G",
        "c_000000000000000A",
        "",
    ]
    for i in range(len(bad)):
        assert_equal(conn_id_of_name(bad[i]), -1, bad[i])


def main() raises:
    test_publish_reaches_only_share_subscribers()
    test_no_replay_for_a_late_subscriber_and_order_is_kept()
    test_send_reaches_one_connection_of_the_caller()
    test_close_targets_close_exactly_the_callers_matching_sockets()
    test_list_rows_filters_and_pages()
    test_list_clamps_the_limit_to_500()
    test_a_restarted_relay_has_nothing_to_list()
    test_conn_names()
    print("PASS relay test_admin_calls")
