# =============================================================================
# test_identity_token_source.mojo: `RefreshingIdentityTokenSource`: a cached
#   token is served while `now + 60 < exp` and `now >= iat`, a new one is
#   minted otherwise, a failed refresh raises and serves nothing, and every
#   token is a 300 s `service` token for the source's one audience.
# =============================================================================
#
# Time is a parameter: NOW is a fixed time in seconds, and a token minted at
# NOW expires at NOW + 300, so it is served through NOW + 239 and replaced
# from NOW + 240. Two tokens of one claim are the same bytes (RFC 6979
# nonces), so `mint_count()` is what tells reuse from a new mint. Tokens are
# checked by an `IdentityTokenVerifier` built from the source key's
# published key set.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from identity_token import (
    IDENTITY_TOKEN_REFRESH_MARGIN_S,
    IdentityTokenVerifier,
    RefreshingIdentityTokenSource,
    SubjectKind,
    identity_signer,
)
from jwks import Jwk, parse_jwk_set, render_jwk_set
from secret_store import SecretValue
from uuid import Uuid
from uuid.uuid import from_hyphenated


comptime ISS = "https://login.example.com"
comptime SUB = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60a1"
comptime ORG = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2"
comptime AUD = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60c3"
comptime OTHER_AUD = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60d4"
comptime NOW: Int64 = 1800000000
comptime KEY = 0x40
# The last time a token minted at NOW is served, and the first it is not.
comptime LAST_SERVED = NOW + 239
comptime REMINT_AT = NOW + 240
comptime UNITS_REFUSED = (
    "IdentityTokenError: iat is not a time in seconds (1 to 99999999999): a"
    " time in microseconds would never expire"
)


def _id(s: String) raises -> Uuid:
    return from_hyphenated(s)


def _scalar(last: Int) -> List[UInt8]:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(last)
    return d^


def _source(aud: String = AUD) raises -> RefreshingIdentityTokenSource:
    return RefreshingIdentityTokenSource(
        SecretValue(Span(_scalar(KEY))),
        issuer=ISS,
        subject=_id(SUB),
        org=_id(ORG),
        audience=_id(aud),
    )


def _verifier(aud: String = AUD) raises -> IdentityTokenVerifier:
    var keys = List[Jwk]()
    keys.append(identity_signer(SecretValue(Span(_scalar(KEY)))).public_jwk())
    return IdentityTokenVerifier(
        parse_jwk_set(render_jwk_set(keys)), issuer=ISS, audience=_id(aud)
    )


def _err(v: IdentityTokenVerifier, token: String, now: Int64) -> String:
    try:
        _ = v.verify(token, now)
    except e:
        return String(e)
    return String("")


def _token_err(mut s: RefreshingIdentityTokenSource, now: Int64) -> String:
    try:
        _ = s.token_at(now)
    except e:
        return String(e)
    return String("")


def test_a_cached_token_is_served_not_minted_again() raises:
    var s = _source()
    assert_false(Bool(s.cached_expiry()))
    var t0 = s.token_at(NOW)
    assert_equal(s.mint_count(), 1)
    assert_equal(s.token_at(NOW + 1), t0)
    assert_equal(s.token_at(NOW + 100), t0)
    assert_equal(s.mint_count(), 1)
    assert_equal(s.cached_expiry().value(), NOW + 300)


def test_the_same_second_twice_is_served_from_the_cache() raises:
    # now == iat is not a clock that went back.
    var s = _source()
    _ = s.token_at(NOW)
    _ = s.token_at(NOW)
    assert_equal(s.mint_count(), 1)


def test_the_refresh_is_at_60_seconds_before_exp() raises:
    # Served at exp - 61 (now + 60 < exp), replaced at exp - 60 (now + 60 ==
    # exp): the margin is strict.
    assert_equal(IDENTITY_TOKEN_REFRESH_MARGIN_S, Int64(60))
    var s = _source()
    var t0 = s.token_at(NOW)
    assert_equal(s.token_at(LAST_SERVED), t0)
    assert_equal(s.mint_count(), 1)
    var t1 = s.token_at(REMINT_AT)
    assert_equal(s.mint_count(), 2)
    assert_false(t1 == t0)
    # The new token's life is 300 s from its own iat, not an extension.
    assert_equal(s.cached_expiry().value(), REMINT_AT + 300)


def test_the_last_token_served_still_verifies_when_it_is_served() raises:
    # A cache that served a token the verifier refuses would be worse than
    # none: the refusal would land on the callee.
    var s = _source()
    _ = s.token_at(NOW)
    var served = s.token_at(LAST_SERVED)
    assert_equal(s.mint_count(), 1)
    assert_equal(_err(_verifier(), served, LAST_SERVED), "")


def test_an_expired_cache_is_replaced_by_one_mint() raises:
    # Past exp, and after an hour's silence: one mint each, not one per
    # elapsed lifetime.
    var s = _source()
    _ = s.token_at(NOW)
    _ = s.token_at(NOW + 301)
    assert_equal(s.mint_count(), 2)
    assert_equal(s.cached_expiry().value(), NOW + 601)
    _ = s.token_at(NOW + 301 + 3600)
    assert_equal(s.mint_count(), 3)


def test_a_clock_that_steps_back_gets_a_token_issued_under_it() raises:
    # exp is far ahead of the corrected clock, but the cached token's iat is
    # in its future, and a verifier refuses that; the source mints under the
    # corrected clock.
    var s = _source()
    var t0 = s.token_at(NOW)
    var back = s.token_at(NOW - 600)
    assert_equal(s.mint_count(), 2)
    assert_equal(s.cached_expiry().value(), NOW - 600 + 300)
    assert_equal(
        _err(_verifier(), t0, NOW - 600), "JoseError: claim iat is in the future"
    )
    assert_equal(_err(_verifier(), back, NOW - 600), "")


def test_a_failed_refresh_raises_and_serves_nothing() raises:
    # The cached token is still valid at NOW + 1, but a refresh that failed
    # in between dropped it: the next call mints again rather than serving
    # it.
    var s = _source()
    _ = s.token_at(NOW)
    assert_equal(_token_err(s, NOW * 1_000_000), UNITS_REFUSED)
    assert_false(Bool(s.cached_expiry()))
    assert_equal(s.mint_count(), 1)
    _ = s.token_at(NOW + 1)
    assert_equal(s.mint_count(), 2)
    assert_equal(s.cached_expiry().value(), NOW + 301)


def test_a_time_in_microseconds_is_refused_and_caches_nothing() raises:
    var s = _source()
    assert_equal(_token_err(s, NOW * 1_000_000), UNITS_REFUSED)
    assert_equal(_token_err(s, 0), UNITS_REFUSED)
    assert_false(Bool(s.cached_expiry()))
    assert_equal(s.mint_count(), 0)


def test_a_source_mints_for_its_one_audience_only() raises:
    # token_at takes only a time; two callees take two sources, and a
    # token is refused at the other one.
    var a = _source(AUD)
    var b = _source(OTHER_AUD)
    assert_true(a.audience() == _id(AUD))
    assert_true(b.audience() == _id(OTHER_AUD))
    assert_true(a.subject() == _id(SUB))
    var ta = a.token_at(NOW)
    assert_false(ta == b.token_at(NOW))
    assert_equal(_err(_verifier(AUD), ta, NOW + 1), "")
    assert_equal(
        _err(_verifier(OTHER_AUD), ta, NOW + 1),
        "JoseError: claim aud does not name the audience",
    )


def test_every_token_is_a_300_second_service_token() raises:
    var s = _source()
    var token = s.token_at(NOW)
    var c = _verifier().verify(token, NOW + 299)
    assert_true(c.subject_kind() == SubjectKind.service())
    assert_true(c.subject() == _id(SUB))
    assert_true(c.org() == _id(ORG))
    assert_equal(c.exp() - c.iat(), Int64(300))
    assert_equal(
        _err(_verifier(), token, NOW + 300), "JoseError: the token has expired"
    )


def test_the_source_refuses_a_bad_issuer_or_key() raises:
    var empty = String("")
    try:
        _ = RefreshingIdentityTokenSource(
            SecretValue(Span(_scalar(KEY))),
            issuer="",
            subject=_id(SUB),
            org=_id(ORG),
            audience=_id(AUD),
        )
    except e:
        empty = String(e)
    assert_equal(empty, "IdentityTokenError: the issuer is empty")
    var short = List[UInt8](length=16, fill=UInt8(7))
    var bad_key = String("")
    try:
        _ = RefreshingIdentityTokenSource(
            SecretValue(Span(short)),
            issuer=ISS,
            subject=_id(SUB),
            org=_id(ORG),
            audience=_id(AUD),
        )
    except e:
        bad_key = String(e)
    assert_equal(bad_key, "JoseError: an ES256 private key is 32 bytes")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
