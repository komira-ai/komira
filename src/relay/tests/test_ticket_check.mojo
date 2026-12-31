# The ticket check without sockets: `check_ticket` answers each refusal of
# docs/design/environment_relay.md section 4.3 rows 4 to 8 with its code, at
# each boundary of section 4.1; the grammars of an app name, a share id, a
# ticket id and a subject; `TicketPolicy`'s refusals; and `TicketLedger`,
# which spends a ticket once and never forgets one early. Tickets are signed by
# the test issuer's key, or by the same key through `derived_key` when the
# payload is one the issuer refuses to sign (not JSON, a duplicate member).

from std.testing import assert_equal, assert_false, assert_true

from jose import JwsVerifier
from jwks import parse_jwk_set
from komira_test_issuer import TestIssuer
from komira_test_issuer.keys import derived_key
from relay import (
    TICKET_TYP,
    TicketLedger,
    TicketPolicy,
    check_ticket,
    is_app_name,
    is_share_id,
    is_subject,
    is_ticket_id,
    share_app,
)


comptime ISS = "https://id.example.test"
comptime AUD = "https://relay.example.test"
comptime ENV = "example"
comptime START: Int64 = 1800000000
comptime LEEWAY: Int64 = 30
# The relay started at START, so the first ticket it takes is issued at OPEN.
comptime OPEN: Int64 = START + LEEWAY
comptime JTI = "q3Jt0kq1Vb8m2l9TQm7cXw"
comptime SEED = "relay-ticket-check"


def _issuer() raises -> TestIssuer:
    return TestIssuer(
        issuer=ISS,
        alg="ES256",
        typ="at+jwt",
        max_ttl_s=3600,
        leeway_s=0,
        publish_lead_s=0,
        seed=SEED,
        now=OPEN,
    )


def _verifier(mut iss: TestIssuer) raises -> JwsVerifier:
    return JwsVerifier("ES256", parse_jwk_set(iss.jwks()))


def _policy() raises -> TicketPolicy:
    return TicketPolicy(issuer=ISS, audience=AUD, environment_id=ENV)


def _rep(s: String, n: Int) -> String:
    var out = String("")
    for _ in range(n):
        out += s
    return out^


def _str(s: String) -> String:
    return String('"') + s + '"'


struct _Claims(Copyable, Movable):
    """A ticket's claims, each written as JSON text ("" leaves it out)."""

    var iss: String
    var aud: String
    var env: String
    var sub: String
    var app: String
    var shares: String
    var max_age: String
    var iat: String
    var exp: String
    var nbf: String
    var jti: String
    var extra: String

    def __init__(out self):
        self.iss = _str(ISS)
        self.aud = _str(AUD)
        self.env = _str(ENV)
        self.sub = _str("u-7f3a")
        self.app = _str("notifications")
        self.shares = '["notifications/inbox/u-7f3a"]'
        self.max_age = "7200"
        self.iat = String(OPEN)
        self.exp = String(OPEN + 60)
        self.nbf = ""
        self.jti = _str(JTI)
        self.extra = ""

    def json(self) -> String:
        var out = String("{")
        var first = True
        var names: List[String] = [
            "iss", "aud", "env", "sub", "app", "shares", "max_age", "iat",
            "exp", "nbf", "jti",
        ]
        var values: List[String] = [
            self.iss.copy(), self.aud.copy(), self.env.copy(), self.sub.copy(),
            self.app.copy(), self.shares.copy(), self.max_age.copy(),
            self.iat.copy(), self.exp.copy(), self.nbf.copy(), self.jti.copy(),
        ]
        for i in range(len(names)):
            if values[i].byte_length() == 0:
                continue
            if not first:
                out += ","
            first = False
            out += _str(names[i]) + ":" + values[i]
        if self.extra.byte_length() > 0:
            out += "," + self.extra
        return out + "}"


def _sign_with(seed: String, c: _Claims) raises -> String:
    """Sign with the first key of the issuer of `seed` directly: its keyring
    signs only a payload with integer `iat` and `exp`, and some cases here
    have neither."""
    var text = c.json()
    return derived_key("ES256", seed, 0).sign(
        text.as_bytes(), Optional[String](TICKET_TYP)
    )


def _sign(mut iss: TestIssuer, c: _Claims) raises -> String:
    _ = iss.issuer()
    return _sign_with(SEED, c)


def _code(mut iss: TestIssuer, c: _Claims, now: Int64 = OPEN) raises -> String:
    var v = _verifier(iss)
    return check_ticket(_sign(iss, c), v, _policy(), now, START).code


def _code_of_token(mut iss: TestIssuer, token: String) raises -> String:
    var v = _verifier(iss)
    return check_ticket(token, v, _policy(), OPEN, START).code


def test_a_valid_ticket_yields_its_claims() raises:
    var iss = _issuer()
    var c = _Claims()
    c.shares = '["notifications/inbox/u-7f3a","notifications/badge/u-7f3a"]'
    var v = _verifier(iss)
    var out = check_ticket(_sign(iss, c), v, _policy(), OPEN, START)
    assert_equal(out.code, "ok")
    assert_true(out.ok())
    ref t = out.ticket.value()
    assert_equal(t.sub, "u-7f3a")
    assert_equal(t.app, "notifications")
    assert_equal(len(t.shares), 2)
    assert_equal(t.shares[0], "notifications/inbox/u-7f3a")
    assert_equal(t.shares[1], "notifications/badge/u-7f3a")
    assert_equal(t.max_age_s, 7200)
    assert_equal(t.iat, OPEN)
    assert_equal(t.exp, OPEN + 60)
    assert_equal(t.jti, JTI)


def test_unknown_claims_are_ignored() raises:
    var iss = _issuer()
    var c = _Claims()
    c.extra = '"later":{"nested":[1,2]},"note":"x"'
    assert_equal(_code(iss, c), "ok")


def test_header_refusals_are_ticket_header() raises:
    var iss = _issuer()
    var c = _Claims()
    # An access token, a plain JWT and a token without typ are never tickets.
    var types: List[String] = ["at+jwt", "JWT"]
    for i in range(len(types)):
        var token = iss.sign_claims(c.json(), Optional[String](types[i]))
        assert_equal(_code_of_token(iss, token), "ticket_header")
    var bare = iss.sign_claims(c.json(), Optional[String]())
    assert_equal(_code_of_token(iss, bare), "ticket_header")
    # Not a compact JWS at all.
    assert_equal(_code_of_token(iss, "a.b"), "ticket_header")


def test_another_issuer_key_is_unknown_kid() raises:
    var ours = _issuer()
    var token = _sign_with("relay-other-issuer", _Claims())
    assert_equal(_code_of_token(ours, token), "unknown_kid")


def test_a_changed_signature_is_signature_invalid() raises:
    var iss = _issuer()
    var token = _sign(iss, _Claims())
    var b = token.as_bytes()
    # Change the signature's first character to another base64url one.
    var dot = token.rfind(".").or_else(-1)
    var swapped = String("A") if b[dot + 1] != UInt8(ord("A")) else String("B")
    var bad = (
        String(token[byte = 0 : dot + 1])
        + swapped
        + String(token[byte = dot + 2 : len(b)])
    )
    assert_equal(_code_of_token(iss, bad), "signature_invalid")


def test_a_payload_that_is_not_a_claims_object_is_claims_invalid() raises:
    var iss = _issuer()
    var signer = derived_key("ES256", SEED, 0)
    var bodies: List[String] = [
        "not json",
        "[1,2]",
        '{"iss":"a","iss":"b"}',
    ]
    for i in range(len(bodies)):
        var token = signer.sign(
            bodies[i].as_bytes(), Optional[String](TICKET_TYP)
        )
        assert_equal(_code_of_token(iss, token), "claims_invalid", bodies[i])


def test_issuer_audience_and_environment_must_match() raises:
    var iss = _issuer()
    var c = _Claims()
    c.iss = _str("https://id.other.test")
    assert_equal(_code(iss, c), "iss_mismatch")
    c.iss = ""
    assert_equal(_code(iss, c), "iss_mismatch")
    c = _Claims()
    c.aud = _str("https://relay.other.test")
    assert_equal(_code(iss, c), "aud_mismatch")
    # The audience is a string, never an array, even one that holds ours.
    c.aud = String("[") + _str(AUD) + "]"
    assert_equal(_code(iss, c), "aud_mismatch")
    c = _Claims()
    c.env = _str("staging")
    assert_equal(_code(iss, c), "env_mismatch")
    c.env = ""
    assert_equal(_code(iss, c), "env_mismatch")


def test_time_claims_must_be_non_negative_integers() raises:
    var iss = _issuer()
    var cases: List[String] = ["", "1.5", '"1800000030"', "-1", "99999999999999999999"]
    for i in range(len(cases)):
        var c = _Claims()
        c.iat = cases[i]
        if i > 0:
            assert_equal(_code(iss, c), "claims_invalid", "iat " + cases[i])
        else:
            assert_equal(_code(iss, c), "claims_invalid", "no iat")
    var c = _Claims()
    c.exp = ""
    assert_equal(_code(iss, c), "claims_invalid", "no exp")
    c = _Claims()
    c.nbf = "1.5"
    assert_equal(_code(iss, c), "claims_invalid")
    c.nbf = String(OPEN)
    assert_equal(_code(iss, c), "ok")


def test_expiry_and_not_before_hold_the_leeway() raises:
    var iss = _issuer()
    var c = _Claims()
    c.iat = String(OPEN - 200)
    c.exp = String(OPEN - LEEWAY)
    assert_equal(_code(iss, c, OPEN), "expired")
    c.exp = String(OPEN - LEEWAY + 1)
    assert_equal(_code(iss, c, OPEN), "issued_before_start")
    # Issued in the future past the leeway, or not valid before it.
    c = _Claims()
    c.iat = String(OPEN + LEEWAY + 1)
    c.exp = String(OPEN + LEEWAY + 61)
    assert_equal(_code(iss, c, OPEN), "not_yet_valid")
    c.iat = String(OPEN + LEEWAY)
    assert_equal(_code(iss, c, OPEN), "ok")
    c = _Claims()
    c.nbf = String(OPEN + LEEWAY + 1)
    assert_equal(_code(iss, c, OPEN), "not_yet_valid")
    c.nbf = String(OPEN + LEEWAY)
    assert_equal(_code(iss, c, OPEN), "ok")


def test_connect_window_is_at_most_600_seconds() raises:
    var iss = _issuer()
    var c = _Claims()
    c.exp = String(OPEN + 600)
    assert_equal(_code(iss, c), "ok")
    c.exp = String(OPEN + 601)
    assert_equal(_code(iss, c), "lifetime_too_long")
    c.iat = String(OPEN + 1)
    c.exp = String(OPEN + 1)
    assert_equal(_code(iss, c), "claims_invalid")


def test_each_identity_claim_must_hold_its_grammar() raises:
    var iss = _issuer()
    var subs: List[String] = ["", _str(""), _str("a b"), "7", _str(_rep("x", 257))]
    for i in range(len(subs)):
        var c = _Claims()
        c.sub = subs[i]
        assert_equal(_code(iss, c), "claims_invalid", "sub " + subs[i])
    var c = _Claims()
    c.sub = _str(_rep("x", 256))
    assert_equal(_code(iss, c), "ok")

    var apps: List[String] = ["", _str("Notifications"), _str("9app")]
    for i in range(len(apps)):
        c = _Claims()
        c.app = apps[i]
        assert_equal(_code(iss, c), "claims_invalid", "app " + apps[i])

    var jtis: List[String] = ["", _str("short-15-chars-"), _str("has a space in it"), _str(_rep("a", 65))]
    for i in range(len(jtis)):
        c = _Claims()
        c.jti = jtis[i]
        assert_equal(_code(iss, c), "claims_invalid", "jti " + jtis[i])
    c = _Claims()
    c.jti = _str(_rep("a", 64))
    assert_equal(_code(iss, c), "ok")

    var ages: List[String] = ["", "59", "28801", _str("7200")]
    for i in range(len(ages)):
        c = _Claims()
        c.max_age = ages[i]
        assert_equal(_code(iss, c), "claims_invalid", "max_age " + ages[i])
    c = _Claims()
    c.max_age = "60"
    assert_equal(_code(iss, c), "ok")
    c.max_age = "28800"
    assert_equal(_code(iss, c), "ok")


def test_shares_are_the_apps_own_at_most_16_and_distinct() raises:
    var iss = _issuer()
    var sixteen = String("[")
    for i in range(16):
        if i > 0:
            sixteen += ","
        sixteen += _str("notifications/s" + String(i))
    var bad: List[String] = [
        "",
        _str("notifications/inbox"),
        "[1]",
        '["hub/registry"]',
        '["notifications/a","notifications/a"]',
        '["notifications"]',
        sixteen + "," + _str("notifications/s16") + "]",
    ]
    for i in range(len(bad)):
        var c = _Claims()
        c.shares = bad[i]
        assert_equal(_code(iss, c), "claims_invalid", "shares " + bad[i])
    var c = _Claims()
    c.shares = sixteen + "]"
    assert_equal(_code(iss, c), "ok")
    # A socket that will be bridged subscribes to nothing.
    c.shares = "[]"
    assert_equal(_code(iss, c), "ok")


def test_a_ticket_issued_before_the_start_window_closed_is_refused() raises:
    var iss = _issuer()
    var c = _Claims()
    c.iat = String(OPEN - 1)
    assert_equal(_code(iss, c), "issued_before_start")
    c.iat = String(OPEN)
    assert_equal(_code(iss, c), "ok")


def test_grammars() raises:
    assert_true(is_app_name("a"))
    assert_true(is_app_name("hub-2"))
    assert_true(is_app_name("a" + _rep("b", 62)))
    assert_false(is_app_name("a" + _rep("b", 63)))
    assert_false(is_app_name(""))
    assert_false(is_app_name("-hub"))
    assert_false(is_app_name("hub_2"))

    assert_true(is_share_id("hub/registry"))
    assert_true(is_share_id("notifications/inbox/u-7f3a.x_y~z"))
    assert_true(is_share_id("a/" + _rep("s", 64)))
    assert_false(is_share_id("a/" + _rep("s", 65)))
    assert_true(is_share_id("a/1/2/3/4/5/6/7/8"))
    assert_false(is_share_id("a/1/2/3/4/5/6/7/8/9"))
    assert_false(is_share_id("hub"))
    assert_false(is_share_id("hub/"))
    assert_false(is_share_id("hub//x"))
    assert_false(is_share_id("hub/a b"))
    assert_false(is_share_id("Hub/registry"))
    # 200 bytes in all and no more.
    var long = String("a")
    for _ in range(3):
        long += "/" + _rep("s", 64)
    long += "/" + _rep("s", 200 - long.byte_length() - 1)
    assert_equal(long.byte_length(), 200)
    assert_true(is_share_id(long))
    assert_false(is_share_id(long + "s"))
    assert_equal(share_app("hub/registry/x"), "hub")
    assert_equal(share_app("hub"), "hub")

    assert_true(is_ticket_id("q3Jt0kq1Vb8m2l9T"))
    assert_true(is_ticket_id("abc-_0123456789AZ"))
    assert_false(is_ticket_id("q3Jt0kq1Vb8m2l9"))
    assert_false(is_ticket_id("q3Jt0kq1Vb8m2l9T="))

    assert_true(is_subject("!"))
    assert_true(is_subject("~"))
    assert_false(is_subject(""))
    assert_false(is_subject("a" + chr(127)))
    assert_false(is_subject("a" + chr(32) + "b"))


def _policy_refusal(
    issuer: String, audience: String, env: String, leeway: Int64
) -> String:
    try:
        _ = TicketPolicy(
            issuer=issuer, audience=audience, environment_id=env, leeway_s=leeway
        )
    except e:
        return String(e)
    return String("")


def test_policy_refusals() raises:
    assert_equal(_policy_refusal("", AUD, ENV, 30), "relay: the issuer is empty")
    assert_equal(_policy_refusal(ISS, "", ENV, 30), "relay: the audience is empty")
    assert_equal(
        _policy_refusal(ISS, AUD, "", 30), "relay: the environment id is empty"
    )
    assert_equal(
        _policy_refusal(ISS, AUD, ENV, -1),
        "relay: the leeway must be 0 to 60 seconds",
    )
    assert_equal(
        _policy_refusal(ISS, AUD, ENV, 61),
        "relay: the leeway must be 0 to 60 seconds",
    )
    assert_equal(_policy_refusal(ISS, AUD, ENV, 0), "")
    assert_equal(_policy_refusal(ISS, AUD, ENV, 60), "")
    assert_equal(_policy().leeway_s, 30)


def test_ledger_spends_once_and_forgets_only_after_its_time() raises:
    var ledger = TicketLedger(2)
    assert_equal(ledger.spend(_rep("a", 16), 100, 10), "ok")
    assert_equal(ledger.spend(_rep("a", 16), 100, 100), "ticket_reused")
    # Past its time the id is forgotten and may be recorded again.
    assert_equal(ledger.spend(_rep("a", 16), 200, 101), "ok")
    assert_equal(len(ledger), 1)
    assert_equal(ledger.spend(_rep("b", 16), 150, 101), "ok")
    # Full, and nothing has passed its time: refuse, never forget early.
    assert_equal(ledger.spend(_rep("c", 16), 300, 150), "relay_full")
    assert_equal(len(ledger), 2)
    # Once "b" passed its time, a full ledger makes room by dropping it.
    assert_equal(ledger.spend(_rep("c", 16), 300, 151), "ok")
    assert_equal(len(ledger), 2)
    assert_equal(ledger.spend(_rep("b", 16), 400, 152), "relay_full")


def main() raises:
    test_a_valid_ticket_yields_its_claims()
    test_unknown_claims_are_ignored()
    test_header_refusals_are_ticket_header()
    test_another_issuer_key_is_unknown_kid()
    test_a_changed_signature_is_signature_invalid()
    test_a_payload_that_is_not_a_claims_object_is_claims_invalid()
    test_issuer_audience_and_environment_must_match()
    test_time_claims_must_be_non_negative_integers()
    test_expiry_and_not_before_hold_the_leeway()
    test_connect_window_is_at_most_600_seconds()
    test_each_identity_claim_must_hold_its_grammar()
    test_shares_are_the_apps_own_at_most_16_and_distinct()
    test_a_ticket_issued_before_the_start_window_closed_is_refused()
    test_grammars()
    test_policy_refusals()
    test_ledger_spends_once_and_forgets_only_after_its_time()
    print("PASS relay test_ticket_check")
