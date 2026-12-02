# =============================================================================
# test_wire.mojo: the bytes of every request the SDK writes and how it reads
# every reply, without a socket.
#
#   * test_request_bytes: each request body byte for byte, a member left out
#     when its value is (no cursor, no bridge limits), JSON escaping, the
#     list query (filters, limit, page token, percent-encoding of `/`, `&`,
#     `=`, `%` and `+`), and the grant form of section 4.2 with and without
#     a subject token and with no shares.
#   * test_count_reply: 200 with the count, 0 included; an unknown member
#     ignored; the relay's error code raised for a 4xx and a 5xx; a code
#     that breaks `[a-z0-9_]{1,64}`, a body that is not JSON, an error body
#     without a code and a 3xx are `bad_reply`; so are a missing or string
#     count, a negative one and a fraction.
#   * test_bridge_reply: 201 with the id, 200 and a bad id refused,
#     409 `bridge_conflict` and 503 `relay_full` raised.
#   * test_page_reply: rows with and without a bridge read whole, unknown
#     members ignored, an empty page; every broken row, a broken page token
#     and a missing member are `bad_reply`.
#   * test_grant_reply: a ticket read for its jti, exp and subprotocols, an
#     extra member of the reply and an extra claim ignored; the issuer's
#     OAuth errors raised by name; an unknown code and a body with none
#     `bad_reply`; every malformed ticket `ticket_malformed`.
#   * test_error_text_never_holds_the_reply: an error body that holds a
#     token-like string raises only the code.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from encoding import base64_url_encode_nopad
from relay_sdk import (
    RELAY_TICKET_TOKEN_TYPE,
    BridgeId,
    BridgeOptions,
    CloseTarget,
    ConnFilter,
    ConnId,
    ShareId,
    Signal,
    TicketId,
    bridge_body,
    close_body,
    grant_form,
    list_query,
    publish_body,
    read_bridge_reply,
    read_count_reply,
    read_grant_reply,
    read_page_reply,
    relay_error_code,
    send_body,
)


def _count_error(status: Int, body: String) -> String:
    try:
        return String("ok ") + String(read_count_reply(status, body, "delivered"))
    except e:
        return String(e)


def _bridge_error(status: Int, body: String) -> String:
    try:
        return String("ok ") + read_bridge_reply(status, body).value()
    except e:
        return String(e)


def _page_error(body: String) -> String:
    try:
        var page = read_page_reply(200, body)
        return String("ok ") + String(len(page.conns))
    except e:
        return String(e)


def _grant_error(status: Int, body: String) -> String:
    try:
        return String("ok ") + read_grant_reply(status, body, "wss://relay.example.test/v1/connect").ticket_id().value()
    except e:
        return String(e)


def _b64(s: String) -> String:
    return base64_url_encode_nopad(s.as_bytes())


def _jws(payload: String) -> String:
    return _b64('{"alg":"ES256","typ":"komira-relay-ticket+jwt","kid":"k1"}') + "." + _b64(payload) + ".c2ln"


def _reply(ticket: String, token_type: String = RELAY_TICKET_TOKEN_TYPE) -> String:
    return (
        String('{"access_token":"') + ticket + '","issued_token_type":"' + token_type
        + '","token_type":"N_A","expires_in":60,"x_later":{"a":[1]}}'
    )


comptime _JTI = "q3Jt0kq1Vb8m2l9TQm7cXw"


def test_request_bytes() raises:
    var share = ShareId("demo/inbox/u-1")
    assert_equal(
        publish_body(share, Signal("inbox", Optional[String]("c-1"))),
        '{"share":"demo/inbox/u-1","ref":"inbox","cursor":"c-1"}',
    )
    assert_equal(publish_body(share, Signal("inbox")), '{"share":"demo/inbox/u-1","ref":"inbox"}')
    assert_equal(
        send_body(ConnId("c_000000000000000a"), Signal("a:b/c")),
        '{"conn":"c_000000000000000a","ref":"a:b/c"}',
    )
    var a = TicketId(_JTI)
    var b = TicketId("AAAAAAAAAAAAAAAA")
    assert_equal(bridge_body(a, b, BridgeOptions()), String('{"a":"') + _JTI + '","b":"AAAAAAAAAAAAAAAA"}')
    assert_equal(
        bridge_body(a, b, BridgeOptions(idle_timeout_s=Optional[Int](60), max_age_s=Optional[Int](86400))),
        String('{"a":"') + _JTI + '","b":"AAAAAAAAAAAAAAAA","idle_timeout_s":60,"max_age_s":86400}',
    )
    assert_equal(
        bridge_body(a, b, BridgeOptions(max_age_s=Optional[Int](120))),
        String('{"a":"') + _JTI + '","b":"AAAAAAAAAAAAAAAA","max_age_s":120}',
    )
    assert_equal(close_body(CloseTarget.conn(ConnId("c_0000000000000001"))), '{"conn":"c_0000000000000001"}')
    assert_equal(close_body(CloseTarget.bridge(BridgeId("b_0000000000000001"))), '{"bridge":"b_0000000000000001"}')
    assert_equal(close_body(CloseTarget.share(share)), '{"share":"demo/inbox/u-1"}')
    # A sub may hold any printable byte; JSON escapes the quote and backslash.
    assert_equal(close_body(CloseTarget.sub('u"\\1')), '{"sub":"u\\"\\\\1"}')

    assert_equal(list_query(ConnFilter(), "", 100), "limit=100")
    assert_equal(
        list_query(
            ConnFilter(share=Optional[ShareId](share.copy()), sub=Optional[String]("a&b=c%d+e")),
            "c_0000000000000002",
            7,
        ),
        "share=demo%2Finbox%2Fu-1&sub=a%26b%3Dc%25d%2Be&limit=7&page_token=c_0000000000000002",
    )
    assert_equal(list_query(ConnFilter(sub=Optional[String]("u~1")), "", 0), "sub=u~1&limit=0")

    var shares: List[ShareId] = [ShareId("demo/a"), ShareId("demo/b")]
    assert_equal(
        grant_form(
            audience="https://relay.example.test",
            shares=shares,
            max_age_s=7200,
            subject_token=Optional[String]("p.q.r"),
            client_assertion="x.y.z",
        ),
        "grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Atoken-exchange"
        "&requested_token_type=urn%3Akomira%3Aparams%3Aoauth%3Atoken-type%3Arelay-ticket"
        "&audience=https%3A%2F%2Frelay.example.test"
        "&relay_shares=demo%2Fa%20demo%2Fb"
        "&relay_max_age=7200"
        "&subject_token=p.q.r"
        "&subject_token_type=urn%3Aietf%3Aparams%3Aoauth%3Atoken-type%3Aaccess_token"
        "&client_assertion_type=urn%3Aietf%3Aparams%3Aoauth%3Aclient-assertion-type%3Ajwt-bearer"
        "&client_assertion=x.y.z",
    )
    assert_equal(
        grant_form(
            audience="https://relay.example.test",
            shares=List[ShareId](),
            max_age_s=60,
            subject_token=Optional[String](),
            client_assertion="x.y.z",
        ),
        "grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Atoken-exchange"
        "&requested_token_type=urn%3Akomira%3Aparams%3Aoauth%3Atoken-type%3Arelay-ticket"
        "&audience=https%3A%2F%2Frelay.example.test"
        "&relay_shares="
        "&relay_max_age=60"
        "&client_assertion_type=urn%3Aietf%3Aparams%3Aoauth%3Aclient-assertion-type%3Ajwt-bearer"
        "&client_assertion=x.y.z",
    )


def test_count_reply() raises:
    assert_equal(_count_error(200, '{"delivered":3}'), "ok 3")
    assert_equal(_count_error(200, '{"delivered":0}'), "ok 0")
    assert_equal(_count_error(200, '{"x_later":"y","delivered":1}'), "ok 1")
    assert_equal(read_count_reply(200, '{"closed":2}', "closed"), 2)
    assert_equal(
        _count_error(403, '{"code":"share_forbidden","message":"the token does not permit this request"}'),
        "relay: share_forbidden",
    )
    assert_equal(_count_error(503, '{"code":"keys_unavailable","message":"m"}'), "relay: keys_unavailable")
    assert_equal(_count_error(400, '{"code":"Bad","message":"m"}'), "relay: bad_reply", "upper case")
    assert_equal(_count_error(400, '{"code":"","message":"m"}'), "relay: bad_reply", "empty")
    var long = String("")
    for _ in range(65):
        long += "a"
    assert_equal(_count_error(400, String('{"code":"') + long + '"}'), "relay: bad_reply", "65 bytes")
    var max = String(long[byte=0:64])
    assert_equal(_count_error(400, String('{"code":"') + max + '"}'), String("relay: ") + max, "64 bytes")
    assert_equal(_count_error(400, '{"code":7}'), "relay: bad_reply", "a number")
    assert_equal(_count_error(404, '{"message":"m"}'), "relay: bad_reply", "no code")
    assert_equal(_count_error(502, "<html>bad gateway</html>"), "relay: bad_reply", "not JSON")
    assert_equal(_count_error(400, '["code"]'), "relay: bad_reply", "not an object")
    assert_equal(_count_error(400, '{"code":"a","code":"b"}'), "relay: bad_reply", "a member twice")
    assert_equal(_count_error(302, '{"delivered":1}'), "relay: bad_reply", "a redirect")
    assert_equal(_count_error(201, '{"delivered":1}'), "relay: bad_reply", "another success")
    assert_equal(_count_error(200, "not json"), "relay: bad_reply")
    assert_equal(_count_error(200, '{"closed":1}'), "relay: bad_reply", "the other count")
    assert_equal(_count_error(200, '{"delivered":"1"}'), "relay: bad_reply", "a string")
    assert_equal(_count_error(200, '{"delivered":-1}'), "relay: bad_reply", "negative")
    assert_equal(_count_error(200, '{"delivered":1.5}'), "relay: bad_reply", "a fraction")
    assert_equal(relay_error_code('{"code":"no_route","message":"no such route"}'), "no_route")
    # The largest reply read is 4 MiB: a body of exactly that is read, one
    # byte more is `bad_reply`.
    var head = String('{"delivered":5,"pad":"')
    var pad = String("")
    for _ in range(4 * 1024 * 1024 - head.byte_length() - 2):
        pad += "p"
    var at_cap = head + pad + '"}'
    assert_equal(at_cap.byte_length(), 4 * 1024 * 1024)
    assert_equal(_count_error(200, at_cap), "ok 5")
    assert_equal(_count_error(200, head + pad + 'p"}'), "relay: bad_reply", "over 4 MiB")


def test_bridge_reply() raises:
    assert_equal(_bridge_error(201, '{"bridge":"b_00000000000000a1"}'), "ok b_00000000000000a1")
    assert_equal(_bridge_error(201, '{"x":1,"bridge":"b_00000000000000a1"}'), "ok b_00000000000000a1")
    assert_equal(_bridge_error(200, '{"bridge":"b_00000000000000a1"}'), "relay: bad_reply")
    assert_equal(_bridge_error(201, '{"bridge":"b_1"}'), "relay: bad_reply")
    assert_equal(_bridge_error(201, '{"bridge":1}'), "relay: bad_reply")
    assert_equal(_bridge_error(201, "{}"), "relay: bad_reply")
    assert_equal(_bridge_error(409, '{"code":"bridge_conflict","message":"m"}'), "relay: bridge_conflict")
    assert_equal(_bridge_error(503, '{"code":"relay_full","message":"m"}'), "relay: relay_full")


def _row(conn: String, extra: String = "") -> String:
    return (
        String('{"conn":"') + conn + '","sub":"u-1","ticket":"' + _JTI
        + '","shares":["demo/a","demo/b"],"opened_at":1800000005' + extra + "}"
    )


def _page_of(row: String) -> String:
    return String('{"conns":[') + row + '],"next_page_token":""}'


def test_page_reply() raises:
    var page = read_page_reply(
        200,
        String('{"conns":[') + _row("c_0000000000000001") + ","
        + _row("c_0000000000000002", ',"bridge":"b_0000000000000009","x_later":true')
        + '],"next_page_token":"c_0000000000000002","x_later":[]}',
    )
    assert_equal(len(page.conns), 2)
    ref first = page.conns[0]
    assert_equal(first.conn.value(), "c_0000000000000001")
    assert_equal(first.sub, "u-1")
    assert_equal(first.ticket.value(), _JTI)
    assert_equal(len(first.shares), 2)
    assert_equal(first.shares[1].value(), "demo/b")
    assert_equal(first.opened_at, 1800000005)
    assert_false(Bool(first.bridge))
    assert_equal(page.conns[1].bridge.value().value(), "b_0000000000000009")
    assert_equal(page.next_page_token, "c_0000000000000002")

    var empty = read_page_reply(200, '{"conns":[],"next_page_token":""}')
    assert_equal(len(empty.conns), 0)
    assert_equal(empty.next_page_token, "")
    var shareless = read_page_reply(
        200,
        String('{"conns":[{"conn":"c_0000000000000003","sub":"demo","ticket":"') + _JTI
        + '","shares":[],"opened_at":0}],"next_page_token":""}',
    )
    assert_equal(len(shareless.conns[0].shares), 0)

    assert_equal(_page_error(_page_of(_row("c_1"))), "relay: bad_reply", "a bad conn")
    assert_equal(
        _page_error(_page_of(String('{"conn":"c_0000000000000001","sub":"","ticket":"') + _JTI + '","shares":[],"opened_at":1}')),
        "relay: bad_reply",
        "an empty sub",
    )
    assert_equal(
        _page_error(_page_of(String('{"conn":"c_0000000000000001","sub":"u","ticket":"short","shares":[],"opened_at":1}'))),
        "relay: bad_reply",
        "a bad ticket id",
    )
    assert_equal(
        _page_error(_page_of(String('{"conn":"c_0000000000000001","sub":"u","ticket":"') + _JTI + '","shares":"demo/a","opened_at":1}')),
        "relay: bad_reply",
        "shares not an array",
    )
    assert_equal(
        _page_error(_page_of(String('{"conn":"c_0000000000000001","sub":"u","ticket":"') + _JTI + '","shares":[1],"opened_at":1}')),
        "relay: bad_reply",
        "a share not a string",
    )
    assert_equal(
        _page_error(_page_of(String('{"conn":"c_0000000000000001","sub":"u","ticket":"') + _JTI + '","shares":["demo"],"opened_at":1}')),
        "relay: bad_reply",
        "a bad share",
    )
    assert_equal(
        _page_error(_page_of(String('{"conn":"c_0000000000000001","sub":"u","ticket":"') + _JTI + '","shares":[]}')),
        "relay: bad_reply",
        "no opened_at",
    )
    assert_equal(
        _page_error(_page_of(String('{"conn":"c_0000000000000001","sub":"u","ticket":"') + _JTI + '","shares":[],"opened_at":"1"}')),
        "relay: bad_reply",
        "opened_at a string",
    )
    assert_equal(
        _page_error(_page_of(String('{"conn":"c_0000000000000001","sub":"u","ticket":"') + _JTI + '","shares":[],"opened_at":1.5}')),
        "relay: bad_reply",
        "opened_at a fraction",
    )
    assert_equal(_page_error(_page_of(_row("c_0000000000000001", ',"bridge":"b_9"'))), "relay: bad_reply", "a bad bridge")
    assert_equal(_page_error(_page_of("[]")), "relay: bad_reply", "a row not an object")
    assert_equal(_page_error('{"conns":[],"next_page_token":"x"}'), "relay: bad_reply", "a bad page token")
    assert_equal(_page_error('{"conns":[],"next_page_token":1}'), "relay: bad_reply", "a page token not a string")
    assert_equal(_page_error('{"conns":[]}'), "relay: bad_reply", "no page token")
    assert_equal(_page_error('{"conns":{},"next_page_token":""}'), "relay: bad_reply", "conns not an array")
    assert_equal(_page_error('{"next_page_token":""}'), "relay: bad_reply", "no conns")
    try:
        _ = read_page_reply(400, '{"code":"bad_limit","message":"m"}')
        assert_true(False, "a refusal raises")
    except e:
        assert_equal(String(e), "relay: bad_limit")


def test_grant_reply() raises:
    var ticket = _jws(String('{"iss":"i","jti":"') + _JTI + '","exp":1800000090,"x_later":{"deep":[1,2]}}')
    var g = read_grant_reply(200, _reply(ticket), "wss://relay.example.test/v1/connect")
    assert_equal(g.ticket_id().value(), _JTI)
    assert_equal(g.expires_at(), 1800000090)
    assert_equal(g.url(), "wss://relay.example.test/v1/connect")
    var protocols = g.subprotocols()
    assert_equal(len(protocols), 2)
    assert_equal(protocols[0], "komira-relay.v1")
    assert_equal(protocols[1], String("ticket.") + ticket)

    # The issuer's refusals, by their OAuth error.
    assert_equal(_grant_error(400, '{"error":"invalid_target"}'), "relay: invalid_target")
    assert_equal(_grant_error(400, '{"error":"invalid_request"}'), "relay: invalid_request")
    assert_equal(_grant_error(400, '{"error":"invalid_grant","error_description":"d"}'), "relay: invalid_grant")
    assert_equal(_grant_error(401, '{"error":"invalid_client"}'), "relay: invalid_client")
    assert_equal(_grant_error(400, '{"error":"made_up"}'), "relay: bad_reply", "an unknown code")
    assert_equal(_grant_error(500, "<html>down</html>"), "relay: bad_reply", "no code")
    assert_equal(_grant_error(201, _reply(ticket)), "relay: bad_reply", "another success")

    # A 200 that holds no readable ticket.
    var good = _JTI
    assert_equal(_grant_error(200, "not json"), "relay: ticket_malformed")
    assert_equal(_grant_error(200, "[]"), "relay: ticket_malformed", "not an object")
    assert_equal(_grant_error(200, _reply(ticket, "urn:ietf:params:oauth:token-type:jwt")), "relay: ticket_malformed")
    assert_equal(_grant_error(200, '{"access_token":"a.b.c"}'), "relay: ticket_malformed", "no token type")
    assert_equal(
        _grant_error(200, String('{"issued_token_type":"') + RELAY_TICKET_TOKEN_TYPE + '"}'),
        "relay: ticket_malformed",
        "no ticket",
    )
    assert_equal(
        _grant_error(200, String('{"access_token":1,"issued_token_type":"') + RELAY_TICKET_TOKEN_TYPE + '"}'),
        "relay: ticket_malformed",
        "a ticket not a string",
    )
    var payload = _b64(String('{"jti":"') + good + '","exp":1}')
    assert_equal(_grant_error(200, _reply(String("h.") + payload + ".s")), String("ok ") + good, "the three parts")
    assert_equal(_grant_error(200, _reply(String("h.") + payload)), "relay: ticket_malformed", "two parts")
    assert_equal(_grant_error(200, _reply(String("h.") + payload + ".s.t")), "relay: ticket_malformed", "four parts")
    assert_equal(_grant_error(200, _reply(String(".") + payload + ".s")), "relay: ticket_malformed", "an empty header")
    assert_equal(_grant_error(200, _reply("h..s")), "relay: ticket_malformed", "an empty payload")
    assert_equal(_grant_error(200, _reply(String("h.") + payload + ".")), "relay: ticket_malformed", "an empty signature")
    assert_equal(_grant_error(200, _reply("")), "relay: ticket_malformed", "empty")
    var pad = String("")
    for _ in range(4096 - 2 - payload.byte_length() - 1):
        pad += "s"
    assert_equal(pad.byte_length() + payload.byte_length() + 3, 4096)
    assert_equal(_grant_error(200, _reply(String("h.") + payload + "." + pad)), String("ok ") + good, "4096 bytes")
    assert_equal(
        _grant_error(200, _reply(String("h.") + payload + "." + pad + "s")),
        "relay: ticket_malformed",
        "4097 bytes",
    )
    assert_equal(_grant_error(200, _reply("h.***.s")), "relay: ticket_malformed", "not base64url")
    assert_equal(_grant_error(200, _reply(String("h.") + _b64("[1]") + ".s")), "relay: ticket_malformed", "an array")
    assert_equal(_grant_error(200, _reply(String("h.") + _b64("{") + ".s")), "relay: ticket_malformed", "not JSON")
    assert_equal(
        _grant_error(200, _reply(String("h.") + _b64('{"jti":"short","exp":1}') + ".s")),
        "relay: ticket_malformed",
        "a bad jti",
    )
    assert_equal(
        _grant_error(200, _reply(String("h.") + _b64('{"exp":1}') + ".s")),
        "relay: ticket_malformed",
        "no jti",
    )
    assert_equal(
        _grant_error(200, _reply(String("h.") + _b64(String('{"jti":"') + good + '"}') + ".s")),
        "relay: ticket_malformed",
        "no exp",
    )
    assert_equal(
        _grant_error(200, _reply(String("h.") + _b64(String('{"jti":"') + good + '","exp":"1"}') + ".s")),
        "relay: ticket_malformed",
        "exp a string",
    )
    assert_equal(
        _grant_error(200, _reply(String("h.") + _b64(String('{"jti":"') + good + '","exp":1.5}') + ".s")),
        "relay: ticket_malformed",
        "exp a fraction",
    )
    assert_equal(
        _grant_error(200, _reply(String("h.") + _b64(String('{"jti":"') + good + '","jti":"' + good + '","exp":1}') + ".s")),
        "relay: ticket_malformed",
        "a claim twice",
    )
    var huge = String('{"pad":"')
    for _ in range(16 * 1024):
        huge += "p"
    assert_equal(_grant_error(200, huge + '"}'), "relay: ticket_malformed", "a reply over 16 KiB")


def test_error_text_never_holds_the_reply() raises:
    # A proxy that echoes the request: the bearer token never reaches the
    # error text, only a code does.
    var echoed = '{"code":"Bearer eyJhbGciOiJFUzI1NiJ9.e30.c2ln","message":"Authorization: Bearer secret"}'
    assert_equal(_count_error(401, echoed), "relay: bad_reply")
    assert_equal(_grant_error(400, '{"error":"invalid_client","error_description":"assertion x.y.z"}'), "relay: invalid_client")


def main() raises:
    test_request_bytes()
    test_count_reply()
    test_bridge_reply()
    test_page_reply()
    test_grant_reply()
    test_error_text_never_holds_the_reply()
    print("PASS relay_sdk test_wire")
