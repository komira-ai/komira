# Every row of the admin error table of docs/design/environment_relay.md
# section 5 answers with its status and code, and the body is exactly
# `{"code":<code>,"message":<the status's fixed text>}`, echoing nothing of
# the request:
#   * the route (404 no_route) before the token;
#   * the service token: none, another scheme (401 token_missing); a
#     malformed token, a ticket offered as the bearer token, another
#     audience's token, another issuer's (401 token_invalid); an expired one
#     (401 token_expired); a person's token, one without a string client_id,
#     one whose name is not an app name (403 not_an_app);
#   * the body: over 16 KiB (413 body_too_large, with 16 KiB exactly
#     accepted); not a JSON object, a duplicate member, an unknown member, a
#     missing member, a member that is not a string (400 bad_body);
#   * each field's grammar (400 bad_share, bad_ref, bad_cursor, bad_conn,
#     bad_bridge, bad_limit, bad_close_target), the query's percent escapes;
#   * a share outside the caller's prefix (403 share_forbidden) for publish,
#     close and list.

from std.testing import assert_equal, assert_true

from http_auth import FixedAuthClock
from http_core.codec import HttpMethod, HttpRequest, HttpResponse
from jose import JwsVerifier
from jwks import parse_jwk_set
from komira_test_issuer import TestIssuer
from relay import ADMIN_MAX_BODY_BYTES, TICKET_TYP, Relay, TicketPolicy


comptime ISS = "https://id.example.test"
comptime AUD = "https://relay.example.test"
comptime ENV = "example"
comptime START: Int64 = 1800000000


def _issuer(seed: String = "relay-admin-errors") raises -> TestIssuer:
    return TestIssuer(
        issuer=ISS,
        alg="ES256",
        typ="at+jwt",
        max_ttl_s=3600,
        leeway_s=0,
        publish_lead_s=0,
        seed=seed,
        now=START,
    )


struct _Fixture(Movable):
    var iss: TestIssuer
    var clock: FixedAuthClock
    var relay: Relay[FixedAuthClock]
    var token: String

    def __init__(out self) raises:
        var iss = _issuer()
        var clock = FixedAuthClock(START)
        var relay = Relay[FixedAuthClock](
            TicketPolicy(issuer=ISS, audience=AUD, environment_id=ENV),
            JwsVerifier("ES256", parse_jwk_set(iss.jwks())),
            clock.share(),
        )
        var token = iss.mint_user_token(
            subject="notifications",
            audience=AUD,
            client_id="notifications",
            scope="",
        )
        self.iss = iss^
        self.clock = clock^
        self.relay = relay^
        self.token = token^


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(s.as_bytes())
    return out^


def _text(r: HttpResponse) -> String:
    var out = String("")
    for i in range(len(r.body)):
        out += chr(Int(r.body[i]))
    return out^


def _request(
    method: HttpMethod,
    path: String,
    authorization: String,
    body: String,
    query: String = "",
) -> HttpRequest:
    var req = HttpRequest(method, path)
    req.query_string = query
    if authorization.byte_length() > 0:
        req.headers[String("authorization")] = authorization
    req.body = _bytes(body)
    return req^


def _message(status: Int) -> String:
    if status == 401:
        return "the service token was not accepted"
    if status == 403:
        return "the token does not permit this request"
    if status == 404:
        return "no such route"
    if status == 413:
        return "the request body is over 16 KiB"
    return "the request is malformed"


def _refused(r: HttpResponse, status: Int, code: String) raises:
    assert_equal(Int(r.status), status, code + ": " + _text(r))
    assert_equal(
        _text(r),
        String('{"code":"') + code + '","message":"' + _message(status) + '"}',
    )
    assert_equal(r.headers["content-type"], "application/json")
    assert_equal(r.headers["content-length"], String(len(r.body)))
    if status == 401:
        assert_equal(r.headers["www-authenticate"], "Bearer")


def _post(
    mut f: _Fixture, path: String, body: String
) -> HttpResponse:
    return f.relay.handle_admin(
        _request(HttpMethod.post(), path, "Bearer " + f.token, body)
    )


def _list(mut f: _Fixture, query: String) -> HttpResponse:
    return f.relay.handle_admin(
        _request(HttpMethod.get(), "/v1/conns", "Bearer " + f.token, "", query)
    )


def test_unknown_routes_are_no_route_before_any_token_check() raises:
    var f = _Fixture()
    _refused(f.relay.handle_admin(_request(HttpMethod.get(), "/v1/publish", "", "")), 404, "no_route")
    _refused(f.relay.handle_admin(_request(HttpMethod.post(), "/v1/conns", "", "")), 404, "no_route")
    _refused(f.relay.handle_admin(_request(HttpMethod.post(), "/v1/bridges", "", "")), 404, "no_route")
    _refused(f.relay.handle_admin(_request(HttpMethod.delete(), "/v1/close", "", "")), 404, "no_route")


def test_a_missing_or_other_scheme_token_is_token_missing() raises:
    var f = _Fixture()
    _refused(
        f.relay.handle_admin(_request(HttpMethod.post(), "/v1/publish", "", "{}")),
        401, "token_missing",
    )
    _refused(
        f.relay.handle_admin(
            _request(HttpMethod.post(), "/v1/publish", "Basic dTpw", "{}")
        ),
        401, "token_missing",
    )


def test_a_token_that_fails_verification_is_token_invalid() raises:
    var f = _Fixture()
    var claims = (
        String('{"iss":"') + ISS + '","aud":"' + AUD + '","env":"' + ENV
        + '","sub":"notifications","app":"notifications","shares":[],'
        + '"max_age":7200,"iat":' + String(START) + ',"exp":'
        + String(START + 60) + ',"jti":"q3Jt0kq1Vb8m2l9TQm7cXw",'
        + '"client_id":"notifications"}'
    )
    var ticket = f.iss.sign_claims(claims, Optional[String](TICKET_TYP))
    var other_aud = f.iss.mint_user_token(
        subject="notifications", audience="https://relay.other.test",
        client_id="notifications", scope="",
    )
    var other = _issuer("relay-admin-errors-other")
    var other_iss = other.mint_user_token(
        subject="notifications", audience=AUD, client_id="notifications", scope=""
    )
    var tokens: List[String] = ["not.a.token", ticket, other_aud, other_iss]
    for i in range(len(tokens)):
        _refused(
            f.relay.handle_admin(
                _request(HttpMethod.get(), "/v1/conns", "Bearer " + tokens[i], "")
            ),
            401, "token_invalid",
        )


def test_an_expired_token_is_token_expired() raises:
    var f = _Fixture()
    # The token lives 3600 s; the relay's leeway is 30 s.
    f.clock.advance(3600 + 30)
    _refused(_list(f, ""), 401, "token_expired")


def test_a_token_that_is_not_an_apps_own_is_not_an_app() raises:
    var f = _Fixture()
    var person = f.iss.mint_user_token(
        subject="u-7f3a", audience=AUD, client_id="notifications", scope=""
    )
    var base = (
        String('{"iss":"') + ISS + '","aud":"' + AUD + '","iat":'
        + String(START) + ',"exp":' + String(START + 60)
    )
    var no_client = f.iss.sign_claims(
        base + ',"sub":"notifications"}', Optional[String]("at+jwt")
    )
    var number_client = f.iss.sign_claims(
        base + ',"sub":"notifications","client_id":7}', Optional[String]("at+jwt")
    )
    var not_a_name = f.iss.sign_claims(
        base + ',"sub":"Hub","client_id":"Hub"}', Optional[String]("at+jwt")
    )
    var tokens: List[String] = [person, no_client, number_client, not_a_name]
    for i in range(len(tokens)):
        _refused(
            f.relay.handle_admin(
                _request(HttpMethod.get(), "/v1/conns", "Bearer " + tokens[i], "")
            ),
            403, "not_an_app",
        )


def test_a_body_over_16_kib_is_body_too_large() raises:
    var f = _Fixture()
    var body = String('{"share":"notifications/a","ref":"r"}')
    while body.byte_length() < ADMIN_MAX_BODY_BYTES:
        body += " "
    assert_equal(body.byte_length(), ADMIN_MAX_BODY_BYTES)
    assert_equal(_text(_post(f, "/v1/publish", body)), '{"delivered":0}')
    _refused(_post(f, "/v1/publish", body + " "), 413, "body_too_large")


def test_bodies_that_are_not_the_calls_object_are_bad_body() raises:
    var f = _Fixture()
    var publish: List[String] = [
        "",
        "not json",
        "[]",
        '{"share":"notifications/a","share":"notifications/b","ref":"r"}',
        '{"share":"notifications/a","ref":"r","payload":"x"}',
        '{"ref":"r"}',
        '{"share":"notifications/a"}',
    ]
    for i in range(len(publish)):
        _refused(_post(f, "/v1/publish", publish[i]), 400, "bad_body")
    _refused(_post(f, "/v1/send", '{"ref":"r"}'), 400, "bad_body")
    _refused(_post(f, "/v1/send", '{"conn":"c_0000000000000001"}'), 400, "bad_body")
    _refused(_post(f, "/v1/close", "[1]"), 400, "bad_body")
    _refused(_post(f, "/v1/close", '{"sub":7}'), 400, "bad_body")
    _refused(_post(f, "/v1/close", '{"conn":"c_0000000000000001","x":1}'), 400, "bad_body")


def test_fields_that_break_their_grammar() raises:
    var f = _Fixture()
    _refused(_post(f, "/v1/publish", '{"share":"notifications","ref":"r"}'), 400, "bad_share")
    _refused(_post(f, "/v1/publish", '{"share":7,"ref":"r"}'), 400, "bad_share")
    _refused(_post(f, "/v1/publish", '{"share":"notifications/a","ref":"a b"}'), 400, "bad_ref")
    _refused(_post(f, "/v1/publish", '{"share":"notifications/a","ref":1}'), 400, "bad_ref")
    var long_ref = String("")
    for _ in range(257):
        long_ref += "r"
    _refused(
        _post(f, "/v1/publish", String('{"share":"notifications/a","ref":"') + long_ref + '"}'),
        400, "bad_ref",
    )
    _assert_ok(_post(f, "/v1/publish", String('{"share":"notifications/a","ref":"') + String(long_ref[byte=0:256]) + '"}'))
    var long_cursor = String("")
    for _ in range(129):
        long_cursor += "c"
    _refused(
        _post(f, "/v1/publish", String('{"share":"notifications/a","ref":"r","cursor":"') + long_cursor + '"}'),
        400, "bad_cursor",
    )
    _assert_ok(
        _post(f, "/v1/publish", String('{"share":"notifications/a","ref":"r","cursor":"') + String(long_cursor[byte=0:128]) + '"}')
    )
    _refused(_post(f, "/v1/publish", '{"share":"notifications/a","ref":"r","cursor":null}'), 400, "bad_cursor")
    _refused(_post(f, "/v1/send", '{"conn":"c_1","ref":"r"}'), 400, "bad_conn")
    _refused(_post(f, "/v1/send", '{"conn":1,"ref":"r"}'), 400, "bad_conn")
    _refused(_post(f, "/v1/send", '{"conn":"c_0000000000000001","ref":""}'), 400, "bad_ref")
    _refused(_post(f, "/v1/close", '{"conn":"x"}'), 400, "bad_conn")
    _refused(_post(f, "/v1/close", '{"bridge":"b_00000000000000A1"}'), 400, "bad_bridge")
    _refused(_post(f, "/v1/close", '{"bridge":"c_00000000000000a1"}'), 400, "bad_bridge")
    _refused(_post(f, "/v1/close", '{"bridge":"b_0"}'), 400, "bad_bridge")
    _refused(_post(f, "/v1/close", '{"share":"notifications"}'), 400, "bad_share")
    _refused(_post(f, "/v1/close", "{}"), 400, "bad_close_target")
    _refused(_post(f, "/v1/close", '{"sub":"u-1","share":"notifications/a"}'), 400, "bad_close_target")
    # A sub that is not a sub matches nothing.
    assert_equal(_text(_post(f, "/v1/close", '{"sub":""}')), '{"closed":0}')


def _assert_ok(r: HttpResponse) raises:
    assert_equal(Int(r.status), 200, _text(r))


def test_list_query_refusals() raises:
    var f = _Fixture()
    _refused(_list(f, "share=notifications"), 400, "bad_share")
    # A broken escape, one past ASCII, and one that is not hex.
    _refused(_list(f, "share=notifications%2"), 400, "bad_share")
    _refused(_list(f, "share=notifications%2Fa%80"), 400, "bad_share")
    _refused(_list(f, "share=notifications%G1a"), 400, "bad_share")
    _refused(_list(f, "sub=a%20b"), 400, "bad_body")
    var limits: List[String] = ["0", "-1", "abc", "", "1000000000", "1.5"]
    for i in range(len(limits)):
        _refused(_list(f, "limit=" + limits[i]), 400, "bad_limit")
    _refused(_list(f, "limit"), 400, "bad_limit")
    _assert_ok(_list(f, "limit=500&page_token="))
    _assert_ok(_list(f, "share=notifications%2fa"))
    _refused(_list(f, "page_token=c_1"), 400, "bad_cursor")
    _refused(_list(f, "page_token=c_0000000000000000"), 400, "bad_cursor")


def test_a_share_outside_the_callers_prefix_is_share_forbidden() raises:
    var f = _Fixture()
    _refused(_post(f, "/v1/publish", '{"share":"hub/registry","ref":"r"}'), 403, "share_forbidden")
    _refused(_post(f, "/v1/close", '{"share":"hub/registry"}'), 403, "share_forbidden")
    _refused(_list(f, "share=hub/registry"), 403, "share_forbidden")
    # A prefix that only starts with the app's name is another app's.
    _refused(
        _post(f, "/v1/publish", '{"share":"notifications2/a","ref":"r"}'),
        403, "share_forbidden",
    )


def main() raises:
    test_unknown_routes_are_no_route_before_any_token_check()
    test_a_missing_or_other_scheme_token_is_token_missing()
    test_a_token_that_fails_verification_is_token_invalid()
    test_an_expired_token_is_token_expired()
    test_a_token_that_is_not_an_apps_own_is_not_an_app()
    test_a_body_over_16_kib_is_body_too_large()
    test_bodies_that_are_not_the_calls_object_are_bad_body()
    test_fields_that_break_their_grammar()
    test_list_query_refusals()
    test_a_share_outside_the_callers_prefix_is_share_forbidden()
    print("PASS relay test_admin_errors")
