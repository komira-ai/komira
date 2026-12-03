# Connect admission without sockets: `Relay.admit` answers each row of
# docs/design/environment_relay.md section 4.3 with its status, code and
# extra header, in the table's order: the start window (503
# relay_starting), the request (400 bad_upgrade, 426, 401 ticket_missing),
# the ticket (401 with its code: no ticket, a ticket in the query only, an
# access token offered as a ticket, another issuer's ticket, an expired one),
# the ledger (401 ticket_reused, 503 relay_full). A restart is a new `Relay`
# with a later start and an empty ledger: a ticket spent before it is refused
# as issued_before_start, and one minted after its start window is admitted.
# The relay's clock is a `FixedAuthClock` the test moves; nothing reads the
# wall clock.

from std.testing import assert_equal, assert_false, assert_true

from http_auth import FixedAuthClock
from jose import JwsVerifier
from jwks import parse_jwk_set
from komira_test_issuer import TestIssuer
from relay import TICKET_TYP, Relay, TicketPolicy


comptime ISS = "https://id.example.test"
comptime AUD = "https://relay.example.test"
comptime ENV = "example"
comptime START: Int64 = 1800000000
comptime LEEWAY: Int64 = 30
comptime OPEN: Int64 = START + LEEWAY
comptime KEY = "dGhlIHNhbXBsZSBub25jZQ=="


def _issuer(seed: String = "relay-admit") raises -> TestIssuer:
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


def _relay(
    mut iss: TestIssuer, clock: FixedAuthClock, max_ids: Int = 100000
) raises -> Relay[FixedAuthClock]:
    return Relay[FixedAuthClock](
        TicketPolicy(issuer=ISS, audience=AUD, environment_id=ENV),
        JwsVerifier("ES256", parse_jwk_set(iss.jwks())),
        clock.share(),
        max_ids,
    )


def _ticket(
    mut iss: TestIssuer, jti: String, exp_in: Int64 = 60
) raises -> String:
    var now = iss.now()
    var claims = (
        String('{"iss":"') + ISS + '","aud":"' + AUD + '","env":"' + ENV
        + '","sub":"u-7f3a","app":"notifications",'
        + '"shares":["notifications/inbox/u-7f3a"],"max_age":7200,'
        + '"iat":' + String(now) + ',"exp":' + String(now + exp_in)
        + ',"jti":"' + jti + '"}'
    )
    return iss.sign_claims(claims, Optional[String](TICKET_TYP))


def _past_window(mut clock: FixedAuthClock, mut iss: TestIssuer) raises:
    """Move the relay's clock and the issuer's past the start window."""
    clock.advance(LEEWAY)
    iss.advance(LEEWAY)


def _head(protocols: String, target: String = "/v1/connect") -> String:
    var h = String("GET ") + target + " HTTP/1.1\r\nHost: relay.example.test\r\n"
    h += "Upgrade: websocket\r\nConnection: Upgrade\r\n"
    h += String("Sec-WebSocket-Key: ") + KEY + "\r\nSec-WebSocket-Version: 13\r\n"
    if protocols.byte_length() > 0:
        h += String("Sec-WebSocket-Protocol: ") + protocols + "\r\n"
    return h + "\r\n"


def _with_ticket(token: String) -> String:
    return _head(String("komira-relay.v1, ticket.") + token)


def _expect(
    mut relay: Relay[FixedAuthClock],
    head: String,
    status: String,
    code: String,
    extra: String = "",
) raises:
    var adm = relay.admit(head)
    assert_false(Bool(adm.ticket), code)
    assert_equal(adm.status_line, status, code)
    assert_equal(adm.code, code)
    assert_equal(adm.extra_header, extra, code)


def test_the_start_window_refuses_every_connect() raises:
    var iss = _issuer()
    var clock = FixedAuthClock(START)
    var relay = _relay(iss, clock)
    assert_equal(relay.started_at(), START)
    var token = _ticket(iss, "start-window-0001")
    _expect(
        relay, _with_ticket(token), "503 Service Unavailable",
        "relay_starting", "Retry-After: 30",
    )
    clock.advance(LEEWAY - 1)
    # Even a request that is not an upgrade gets the start window's answer.
    _expect(
        relay, "GET / HTTP/1.1\r\n\r\n", "503 Service Unavailable",
        "relay_starting", "Retry-After: 1",
    )
    assert_equal(relay.spent_ticket_count(), 0)


def test_a_request_that_is_not_a_connect_is_bad_upgrade() raises:
    var iss = _issuer()
    var clock = FixedAuthClock(START)
    var relay = _relay(iss, clock)
    _past_window(clock, iss)
    var good = _head("komira-relay.v1, ticket.a.b.c")
    var heads: List[String] = [
        "GET /v1/connect HTTP/1.1",
        good.replace("GET /v1/connect", "POST /v1/connect"),
        good.replace("GET /v1/connect HTTP/1.1", "GET /v1/connect"),
        good.replace("/v1/connect", "/relay"),
        good.replace("/v1/connect", "/v1/connect/"),
        good.replace("Upgrade: websocket\r\n", ""),
        good.replace("Upgrade: websocket", "Upgrade: h2c"),
        good.replace("Connection: Upgrade", "Connection: keep-alive"),
        good.replace("Sec-WebSocket-Key: " + KEY + "\r\n", ""),
        # Base64 of 15 bytes, and text that is not base64.
        good.replace(KEY, "AAAAAAAAAAAAAAAAAAAA"),
        good.replace(KEY, "!!!!!!!!!!!!!!!!!!!!!!=="),
    ]
    for i in range(len(heads)):
        _expect(relay, heads[i], "400 Bad Request", "bad_upgrade")


def test_the_version_must_be_13() raises:
    var iss = _issuer()
    var clock = FixedAuthClock(START)
    var relay = _relay(iss, clock)
    _past_window(clock, iss)
    var good = _head("komira-relay.v1, ticket.a.b.c")
    _expect(
        relay, good.replace("Version: 13", "Version: 8"),
        "426 Upgrade Required", "bad_version", "Sec-WebSocket-Version: 13",
    )
    _expect(
        relay, good.replace("Sec-WebSocket-Version: 13\r\n", ""),
        "426 Upgrade Required", "bad_version", "Sec-WebSocket-Version: 13",
    )


def test_a_connect_without_exactly_one_ticket_is_ticket_missing() raises:
    var iss = _issuer()
    var clock = FixedAuthClock(START)
    var relay = _relay(iss, clock)
    _past_window(clock, iss)
    var token = _ticket(iss, "missing-case-0001")
    var long = String("")
    for _ in range(4097):
        long += "a"
    var heads: List[String] = [
        _head(""),
        # The ticket in the query string only: the query is never read.
        _head("komira-relay.v1", String("/v1/connect?ticket=") + token),
        _head(String("ticket.") + token),
        _head(String("komira-relay.v1, ticket.") + token + ", ticket." + token),
        _head("komira-relay.v1, ticket."),
        _head(String("komira-relay.v1, ticket.") + long),
    ]
    for i in range(len(heads)):
        _expect(relay, heads[i], "401 Unauthorized", "ticket_missing")
    assert_equal(relay.spent_ticket_count(), 0)


def test_no_ticket_an_expired_one_and_another_issuers_are_refused() raises:
    var iss = _issuer()
    var other = _issuer("relay-admit-other")
    var clock = FixedAuthClock(START)
    var relay = _relay(iss, clock)
    _past_window(clock, iss)
    other.advance(LEEWAY)
    _expect(relay, _head("komira-relay.v1"), "401 Unauthorized", "ticket_missing")

    var expired = _ticket(iss, "expired-case-0001")
    clock.advance(60 + LEEWAY)
    _expect(relay, _with_ticket(expired), "401 Unauthorized", "expired")
    iss.advance(60 + LEEWAY)
    other.advance(60 + LEEWAY)

    _expect(
        relay, _with_ticket(_ticket(other, "other-issuer-0001")),
        "401 Unauthorized", "unknown_kid",
    )
    # An access token of the right issuer is not a ticket.
    var at = iss.mint_user_token(
        subject="u-7f3a", audience=AUD, client_id="notifications", scope=""
    )
    _expect(relay, _with_ticket(at), "401 Unauthorized", "ticket_header")
    assert_equal(relay.spent_ticket_count(), 0)


def test_a_ticket_is_admitted_once() raises:
    var iss = _issuer()
    var clock = FixedAuthClock(START)
    var relay = _relay(iss, clock)
    _past_window(clock, iss)
    var token = _ticket(iss, "admit-once-000001")
    # The two protocols in separate header fields read as one list.
    var split = _head("komira-relay.v1").replace(
        "\r\n\r\n", String("\r\nSec-WebSocket-Protocol: ticket.") + token + "\r\n\r\n"
    )
    var adm = relay.admit(split)
    assert_true(Bool(adm.ticket))
    assert_equal(adm.code, "ok")
    assert_equal(adm.status_line, "101 Switching Protocols")
    assert_equal(adm.sec_key, KEY)
    assert_equal(adm.ticket.value().jti, "admit-once-000001")
    assert_equal(adm.ticket.value().app, "notifications")
    assert_equal(relay.spent_ticket_count(), 1)
    _expect(relay, _with_ticket(token), "401 Unauthorized", "ticket_reused")
    # It is remembered until it expires (exp + leeway), so it is never
    # admitted twice: reused up to the last second, expired from then on.
    clock.set(OPEN + 60 + LEEWAY - 1)
    _expect(relay, _with_ticket(token), "401 Unauthorized", "ticket_reused")
    clock.set(OPEN + 60 + LEEWAY)
    _expect(relay, _with_ticket(token), "401 Unauthorized", "expired")


def test_a_full_ledger_refuses_with_relay_full() raises:
    var iss = _issuer()
    var clock = FixedAuthClock(START)
    var relay = _relay(iss, clock, 1)
    _past_window(clock, iss)
    assert_true(Bool(relay.admit(_with_ticket(_ticket(iss, "full-ledger-00001"))).ticket))
    _expect(
        relay, _with_ticket(_ticket(iss, "full-ledger-00002")),
        "503 Service Unavailable", "relay_full", "Retry-After: 5",
    )


def test_a_restart_refuses_tickets_issued_before_it() raises:
    var iss = _issuer()
    var clock = FixedAuthClock(START)
    var first = _relay(iss, clock)
    _past_window(clock, iss)
    var used = _ticket(iss, "before-restart-01", 600)
    assert_true(Bool(first.admit(_with_ticket(used)).ticket))

    # The process restarts 10 s later: a new relay, an empty ledger.
    clock.advance(10)
    iss.advance(10)
    var second = _relay(iss, clock)
    assert_equal(second.started_at(), OPEN + 10)
    assert_equal(second.spent_ticket_count(), 0)
    _past_window(clock, iss)
    _expect(second, _with_ticket(used), "401 Unauthorized", "issued_before_start")
    var fresh = _ticket(iss, "after-restart-001")
    assert_true(Bool(second.admit(_with_ticket(fresh)).ticket))


def test_a_clock_before_the_epoch_is_refused_at_construction() raises:
    var iss = _issuer()
    var refused = String("")
    try:
        _ = _relay(iss, FixedAuthClock(-1))
    except e:
        refused = String(e)
    assert_true(refused.byte_length() > 0)


def main() raises:
    test_the_start_window_refuses_every_connect()
    test_a_request_that_is_not_a_connect_is_bad_upgrade()
    test_the_version_must_be_13()
    test_a_connect_without_exactly_one_ticket_is_ticket_missing()
    test_no_ticket_an_expired_one_and_another_issuers_are_refused()
    test_a_ticket_is_admitted_once()
    test_a_full_ledger_refuses_with_relay_full()
    test_a_restart_refuses_tickets_issued_before_it()
    test_a_clock_before_the_epoch_is_refused_at_construction()
    print("PASS relay test_ticket_refused")
