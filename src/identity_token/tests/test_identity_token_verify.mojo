# =============================================================================
# test_identity_token_verify.mojo: `mint_identity_token` and
#   `IdentityTokenVerifier`: what a minted token is byte for byte, and each
#   refusal of the verifier with its exact text.
# =============================================================================
#
# Keys are P-256 scalars of 31 zero bytes and one last byte (0x40, 0x41),
# signing through `identity_signer` (the EC key id as `kid`). A keyring is
# set up so its key signs from NOW: staged and published at NOW - 300,
# promoted at NOW. The verifier is built from the key set the keyring
# renders, parsed by jwks, as a relying party would.
#
# The refusal cases sign their token by hand (`sign_es256_compact`, the
# header and payload texts verbatim) with a valid signature under the
# published key, so the one check under test is the only one that can
# refuse it; each case's control verifies first.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from encoding import base64_url_decode_nopad, base64_url_encode_nopad
from http_auth.testing import sign_es256_compact
from identity_token import (
    IdentityClaim,
    IdentityTokenVerifier,
    SubjectKind,
    identity_keyring,
    identity_signer,
    mint_identity_token,
)
from jose import JwsSigner, Keyring
from jwks import Jwk, JwkSet, parse_jwk_set, render_jwk_set
from secret_store import SecretValue
from uuid import Uuid
from uuid.uuid import from_hyphenated


comptime ISS = "https://login.example.com"
comptime SUB = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60a1"
comptime ORG = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2"
comptime AUD = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60c3"
comptime OTHER = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60d4"
# `sub` as a JSON value, and the `sub_kind` and `org` members, as the
# minted payload holds them.
comptime SUB_JSON = '"0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60a1"'
comptime KIND_USER = '"sub_kind":"user",'
comptime ORG_MEMBER = '"org":"0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2",'
comptime NOW: Int64 = 1800000000
comptime KEY_A = 0x40
comptime KEY_B = 0x41
comptime KIND_AGENT = '"sub_kind":"agent",'
comptime KIND_REFUSED = (
    "IdentityTokenError: claim sub_kind is not user, service or agent"
)
comptime NOT_VERIFIED = "JoseError: the signature does not verify"
comptime NOT_PINNED = "JoseError: alg is not the pinned algorithm"


def _id(s: String) raises -> Uuid:
    return from_hyphenated(s)


def _scalar(last: Int) -> List[UInt8]:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(last)
    return d^


def _signer(last: Int) raises -> JwsSigner:
    return identity_signer(SecretValue(Span(_scalar(last))))


def _set_of(keys: List[Jwk]) raises -> JwkSet:
    return parse_jwk_set(render_jwk_set(keys))


def _set(last: Int) raises -> JwkSet:
    var keys = List[Jwk]()
    keys.append(_signer(last).public_jwk())
    return _set_of(keys)


def _ring(last: Int) raises -> Keyring:
    """A keyring whose key `last` signs from NOW."""
    var ring = identity_keyring(publish_lead_s=300, now=NOW - 300)
    ring.rotate(_signer(last), NOW - 300)
    _ = ring.render_jwks(NOW - 300)
    ring.promote(_signer(last).kid(), NOW)
    return ring^


def _verifier(keys: JwkSet, aud: String = AUD) raises -> IdentityTokenVerifier:
    return IdentityTokenVerifier(keys, issuer=ISS, audience=_id(aud))


def _user(iat: Int64 = NOW) raises -> IdentityClaim:
    return IdentityClaim.for_user(
        issuer=ISS, subject=_id(SUB), org=_id(ORG), audience=_id(AUD), iat=iat
    )


def _agent(iat: Int64 = NOW) raises -> IdentityClaim:
    return IdentityClaim.for_agent(
        issuer=ISS, subject=_id(SUB), org=_id(ORG), audience=_id(AUD), iat=iat
    )


def _err(v: IdentityTokenVerifier, token: String, now: Int64 = NOW) -> String:
    try:
        _ = v.verify(token, now)
    except e:
        return String(e)
    return String("")


def _header(
    kid: String, alg: String = '"ES256"', typ: String = '"JWT"'
) -> String:
    """A header in the member order the spec writes (alg, typ, kid); an
    empty `alg` or `typ` leaves that member out."""
    var h = String("{")
    if alg != "":
        h += String('"alg":') + alg + ","
    if typ != "":
        h += String('"typ":') + typ + ","
    return h + '"kid":"' + kid + '"}'


def _payload(
    sub_kind: String = KIND_USER,
    sub: String = SUB_JSON,
    org: String = ORG_MEMBER,
    iat: Int64 = NOW,
    exp: Int64 = NOW + 300,
    extra: String = "",
) -> String:
    """The seven claims, with `sub_kind` and `org` given as whole members
    (empty to leave one out) and `sub` as a JSON value."""
    return (
        String('{"iss":"')
        + ISS
        + '","sub":'
        + sub
        + ","
        + sub_kind
        + '"aud":"'
        + AUD
        + '",'
        + org
        + '"iat":'
        + String(iat)
        + ',"exp":'
        + String(exp)
        + extra
        + "}"
    )


def _hand(header: String, payload: String, last: Int = KEY_A) raises -> String:
    return sign_es256_compact(header, payload, _scalar(last))


def _segment(token: String, i: Int) raises -> String:
    var parts = token.split(".")
    return String(parts[i])


def _decoded(token: String, i: Int) raises -> String:
    var b = base64_url_decode_nopad(_segment(token, i))
    return String(unsafe_from_utf8=Span(b))


def test_a_minted_token_is_the_jose_header_the_claim_and_r_s() raises:
    # Header {"alg":"ES256","kid":..,"typ":"JWT"} (jose's member order), the
    # claim's payload byte for byte, and a 64-byte signature.
    var ring = _ring(KEY_A)
    var token = mint_identity_token(ring, _user(), NOW)
    var kid = _signer(KEY_A).kid()
    assert_equal(
        _decoded(token, 0),
        String('{"alg":"ES256","kid":"') + kid + '","typ":"JWT"}',
    )
    assert_equal(_decoded(token, 1), _user().payload_json())
    assert_equal(len(base64_url_decode_nopad(_segment(token, 2))), 64)


def test_a_minted_token_verifies_to_the_claim_it_was_minted_from() raises:
    var ring = _ring(KEY_A)
    var v = _verifier(parse_jwk_set(ring.render_jwks(NOW)))
    assert_equal(v.issuer(), String(ISS))
    assert_true(v.audience() == _id(AUD))
    var c = v.verify(mint_identity_token(ring, _user(), NOW), NOW)
    assert_equal(c.issuer(), String(ISS))
    assert_true(c.subject() == _id(SUB))
    assert_true(c.subject_kind() == SubjectKind.user())
    assert_true(c.audience() == _id(AUD))
    assert_true(c.org() == _id(ORG))
    assert_equal(c.iat(), NOW)
    assert_equal(c.exp(), NOW + 300)
    var svc = IdentityClaim.for_service(
        issuer=ISS, subject=_id(OTHER), org=_id(ORG), audience=_id(AUD), iat=NOW
    )
    var s = v.verify(mint_identity_token(ring, svc, NOW), NOW + 1)
    assert_true(s.subject_kind() == SubjectKind.service())
    assert_true(s.subject() == _id(OTHER))


def test_a_token_is_refused_at_exp_with_no_leeway() raises:
    # Valid through exp - 1, refused at exp and after: no second of skew is
    # forgiven.
    var ring = _ring(KEY_A)
    var v = _verifier(parse_jwk_set(ring.render_jwks(NOW)))
    var token = mint_identity_token(ring, _user(), NOW)
    assert_equal(_err(v, token, NOW + 299), "")
    for now in [NOW + 300, NOW + 301, NOW + 86400]:
        assert_equal(_err(v, token, now), "JoseError: the token has expired")


def test_an_iat_after_now_and_a_longer_lifetime_are_refused() raises:
    var v = _verifier(_set(KEY_A))
    var kid = _signer(KEY_A).kid()
    # Control: the hand-built header and payload verify.
    assert_equal(_err(v, _hand(_header(kid), _payload())), "")
    assert_equal(
        _err(v, _hand(_header(kid), _payload(iat=NOW + 1, exp=NOW + 301))),
        "JoseError: claim iat is in the future",
    )
    # 300 s is accepted, 301 s refused, and so is an exp in microseconds.
    assert_equal(
        _err(v, _hand(_header(kid), _payload(exp=NOW + 300))), ""
    )
    for exp in [NOW + 301, NOW * 1_000_000]:
        assert_equal(
            _err(v, _hand(_header(kid), _payload(exp=exp))),
            "JoseError: the token lives longer than the max TTL",
        )


def test_algorithm_confusion_is_refused_before_any_key_work() raises:
    # Each header carries a valid ES256 signature over itself, so only the
    # header gate can refuse it.
    var v = _verifier(_set(KEY_A))
    var kid = _signer(KEY_A).kid()
    var p = _payload()
    assert_equal(_err(v, _hand(_header(kid), p)), "")
    assert_equal(
        _err(v, _hand(_header(kid, alg='"none"'), p)),
        "JoseError: alg none is refused",
    )
    assert_equal(
        _err(v, _hand(_header(kid, alg='"HS256"'), p)),
        "JoseError: an HMAC alg (HS*) is refused",
    )
    for alg in ['"RS256"', '"EdDSA"', '"ES384"', '"es256"']:
        assert_equal(_err(v, _hand(_header(kid, alg=alg), p)), NOT_PINNED)
    assert_equal(
        _err(v, _hand(_header(kid, alg=""), p)),
        "JoseError: header alg is missing or not a string",
    )
    for typ in ['"at+jwt"', '"jwt"', '"JOSE"']:
        assert_equal(
            _err(v, _hand(_header(kid, typ=typ), p)),
            "JoseError: header typ is not the pinned type",
        )
    assert_equal(
        _err(v, _hand(_header(kid, typ=""), p)),
        "JoseError: header typ is missing or not a string",
    )
    assert_equal(
        _err(v, _hand('{"alg":"ES256","typ":"JWT"}', p)),
        "JoseError: header kid is missing",
    )
    assert_equal(
        _err(v, _hand(_header(""), p)),
        "JoseError: header kid is not a non-empty printable ASCII string",
    )


def test_an_eddsa_token_of_the_same_claims_is_refused() raises:
    # A real EdDSA signature over the same payload, typ JWT: refused for its
    # alg, never verified under some other key.
    var seed = List[UInt8](length=32, fill=UInt8(7))
    var ed = JwsSigner.eddsa(SecretValue(Span(seed)))
    var token = ed.sign(_payload().as_bytes(), Optional[String](String("JWT")))
    assert_equal(_err(_verifier(_set(KEY_A)), token), NOT_PINNED)


def test_a_tampered_token_is_refused() raises:
    var ring = _ring(KEY_A)
    var v = _verifier(_set(KEY_A))
    var token = mint_identity_token(ring, _user(), NOW)
    var h = _segment(token, 0)
    var p = _segment(token, 1)
    var s = _segment(token, 2)
    # Another principal's payload under the original signature.
    var forged = base64_url_encode_nopad(
        Span(_payload(sub=String('"') + OTHER + '"').as_bytes())
    )
    assert_equal(_err(v, h + "." + forged + "." + s), NOT_VERIFIED)
    # The same claims in the other header order, under the original
    # signature: the signature covers the header bytes.
    var other_header = base64_url_encode_nopad(
        Span(_header(_signer(KEY_A).kid()).as_bytes())
    )
    assert_equal(_err(v, other_header + "." + p + "." + s), NOT_VERIFIED)
    # One signature character changed (the first: all six of its bits are
    # signature bits).
    var first = s.as_bytes()[0]
    var swapped = String("B") if first == UInt8(ord("A")) else String("A")
    var sig = swapped + String(s[byte = 1 : s.byte_length()])
    assert_equal(_err(v, h + "." + p + "." + sig), NOT_VERIFIED)


def test_a_wrong_key_under_the_kid_is_refused() raises:
    # Key B's public key published under key A's kid: the kid selects it,
    # and A's signature does not verify under it.
    var ring = _ring(KEY_A)
    var token = mint_identity_token(ring, _user(), NOW)
    var b = _signer(KEY_B).public_jwk()
    var bx = b.x()
    var by = b.y()
    var keys = List[Jwk]()
    keys.append(
        Jwk.ec_p256(
            Span(bx),
            Span(by),
            kid=_signer(KEY_A).kid(),
            alg=String("ES256"),
            key_use=String("sig"),
        )
    )
    assert_equal(_err(_verifier(_set_of(keys)), token), NOT_VERIFIED)


def test_an_unknown_kid_is_refused_and_never_tries_the_other_keys() raises:
    var ring = _ring(KEY_A)
    var token = mint_identity_token(ring, _user(), NOW)
    assert_equal(
        _err(_verifier(_set(KEY_B)), token),
        "JoseError: kid names no key in the set",
    )
    # Control: with both keys published, the kid picks A's and it verifies.
    var both = List[Jwk]()
    both.append(_signer(KEY_B).public_jwk())
    both.append(_signer(KEY_A).public_jwk())
    assert_equal(_err(_verifier(_set_of(both)), token), "")


def test_the_issuer_and_the_audience_must_match_exactly() raises:
    var ring = _ring(KEY_A)
    var token = mint_identity_token(ring, _user(), NOW)
    assert_equal(
        _err(_verifier(_set(KEY_A), aud=OTHER), token),
        "JoseError: claim aud does not name the audience",
    )
    var slash = IdentityTokenVerifier(
        _set(KEY_A), issuer=String(ISS) + "/", audience=_id(AUD)
    )
    assert_equal(_err(slash, token), "JoseError: claim iss is not the issuer")


def test_a_sub_kind_other_than_user_service_or_agent_is_refused() raises:
    var v = _verifier(_set(KEY_A))
    var kid = _signer(KEY_A).kid()
    assert_equal(
        _err(v, _hand(_header(kid), _payload('"sub_kind":"service",'))), ""
    )
    assert_equal(_err(v, _hand(_header(kid), _payload(KIND_AGENT))), "")
    # Left out, empty, another word, another case, a digit, not a string,
    # and the near spellings of agent.
    var members = List[String]()
    for m in [
        "",
        '"sub_kind":"",',
        '"sub_kind":"admin",',
        '"sub_kind":"Service",',
        '"sub_kind":"USER",',
        '"sub_kind":"0",',
        '"sub_kind":1,',
        '"sub_kind":null,',
        '"sub_kind":["user"],',
        '"sub_kind":"Agent",',
        '"sub_kind":"AGENT",',
        '"sub_kind":"agents",',
        '"sub_kind":"agent ",',
        '"sub_kind":["agent"],',
    ]:
        members.append(String(m))
    for i in range(len(members)):
        assert_equal(
            _err(v, _hand(_header(kid), _payload(members[i]))), KIND_REFUSED
        )


def test_an_agent_token_verifies_to_the_claim_it_was_minted_from() raises:
    # Minted by the keyring like a person's token, verified by the same
    # verifier: every member reads back and the kind is agent.
    var ring = _ring(KEY_A)
    var v = _verifier(parse_jwk_set(ring.render_jwks(NOW)))
    var token = mint_identity_token(ring, _agent(), NOW)
    assert_equal(_decoded(token, 1), _agent().payload_json())
    var c = v.verify(token, NOW)
    assert_equal(c.issuer(), String(ISS))
    assert_true(c.subject() == _id(SUB))
    assert_true(c.subject_kind() == SubjectKind.agent())
    assert_true(c.audience() == _id(AUD))
    assert_true(c.org() == _id(ORG))
    assert_equal(c.iat(), NOW)
    assert_equal(c.exp(), NOW + 300)
    assert_equal(c.payload_json(), _agent().payload_json())
    # A hand-signed agent payload verifies too: the verifier reads the wire
    # value, not only what this package mints.
    var hand = v.verify(
        _hand(_header(_signer(KEY_A).kid()), _payload(KIND_AGENT)), NOW
    )
    assert_true(hand.subject_kind() == SubjectKind.agent())


def test_an_app_tells_an_agent_from_a_person_by_the_verified_kind() raises:
    # Three tokens with the same sub, aud and org, differing only in
    # sub_kind: an app that reserves an operation for people (kind == user)
    # lets the person through and refuses the agent and the app, from the
    # verified claim alone, before any live check.
    var v = _verifier(_set(KEY_A))
    var kid = _signer(KEY_A).kid()
    var person = v.verify(_hand(_header(kid), _payload(KIND_USER)), NOW)
    var app = v.verify(
        _hand(_header(kid), _payload('"sub_kind":"service",')), NOW
    )
    var agent = v.verify(_hand(_header(kid), _payload(KIND_AGENT)), NOW)
    assert_true(person.subject() == agent.subject())
    assert_true(person.subject_kind() == SubjectKind.user())
    assert_false(agent.subject_kind() == SubjectKind.user())
    assert_false(app.subject_kind() == SubjectKind.user())
    assert_true(agent.subject_kind() != app.subject_kind())
    assert_true(agent.subject_kind() == SubjectKind.agent())


def test_an_agent_token_is_refused_at_exp_with_no_leeway() raises:
    var ring = _ring(KEY_A)
    var v = _verifier(parse_jwk_set(ring.render_jwks(NOW)))
    var token = mint_identity_token(ring, _agent(), NOW)
    assert_equal(_err(v, token, NOW + 299), "")
    for now in [NOW + 300, NOW + 301]:
        assert_equal(_err(v, token, now), "JoseError: the token has expired")


def test_an_agent_token_for_another_audience_or_issuer_is_refused() raises:
    var ring = _ring(KEY_A)
    var token = mint_identity_token(ring, _agent(), NOW)
    assert_equal(_err(_verifier(_set(KEY_A)), token), "")
    assert_equal(
        _err(_verifier(_set(KEY_A), aud=OTHER), token),
        "JoseError: claim aud does not name the audience",
    )
    var slash = IdentityTokenVerifier(
        _set(KEY_A), issuer=String(ISS) + "/", audience=_id(AUD)
    )
    assert_equal(_err(slash, token), "JoseError: claim iss is not the issuer")


def test_an_agent_token_with_a_bad_signature_is_refused() raises:
    var ring = _ring(KEY_A)
    var v = _verifier(_set(KEY_A))
    var token = mint_identity_token(ring, _agent(), NOW)
    assert_equal(_err(v, token), "")
    var h = _segment(token, 0)
    var s = _segment(token, 2)
    # A person's payload under the agent token's signature: an agent cannot
    # relabel its token as a person's.
    var as_person = base64_url_encode_nopad(Span(_payload().as_bytes()))
    assert_equal(_err(v, h + "." + as_person + "." + s), NOT_VERIFIED)
    # Signed by key B under key A's kid.
    var kid = _signer(KEY_A).kid()
    assert_equal(
        _err(v, _hand(_header(kid), _payload(KIND_AGENT), last=KEY_B)),
        NOT_VERIFIED,
    )
    # A kid the set does not hold.
    assert_equal(
        _err(_verifier(_set(KEY_B)), token),
        "JoseError: kid names no key in the set",
    )


def test_an_agent_token_issued_ahead_or_living_past_300_s_is_refused() raises:
    var v = _verifier(_set(KEY_A))
    var kid = _signer(KEY_A).kid()
    assert_equal(
        _err(v, _hand(_header(kid), _payload(KIND_AGENT, exp=NOW + 300))), ""
    )
    assert_equal(
        _err(
            v,
            _hand(
                _header(kid),
                _payload(KIND_AGENT, iat=NOW + 1, exp=NOW + 301),
            ),
        ),
        "JoseError: claim iat is in the future",
    )
    assert_equal(
        _err(v, _hand(_header(kid), _payload(KIND_AGENT, exp=NOW + 301))),
        "JoseError: the token lives longer than the max TTL",
    )


def test_sub_and_org_must_be_lower_case_hyphenated_uuids() raises:
    var v = _verifier(_set(KEY_A))
    var kid = _signer(KEY_A).kid()
    # Not hex, upper case (from_hyphenated would take it), too short.
    var subs = List[String]()
    subs.append(String('"not-a-uuid"'))
    subs.append(String('"') + String(SUB).upper() + '"')
    subs.append(String('"0190ab1c"'))
    for i in range(len(subs)):
        assert_equal(
            _err(v, _hand(_header(kid), _payload(sub=subs[i]))),
            "IdentityTokenError: claim sub is not a UUID",
        )
    # An empty or non-string sub is jose's refusal, before the UUID check.
    assert_equal(
        _err(v, _hand(_header(kid), _payload(sub='""'))),
        "JoseError: claim sub is missing, empty or not a string",
    )
    for org in ["", '"org":7,', '"org":null,']:
        assert_equal(
            _err(v, _hand(_header(kid), _payload(org=String(org)))),
            "IdentityTokenError: claim org is missing or not a string",
        )
    var orgs = List[String]()
    orgs.append(String('"org":"",'))
    orgs.append(String('"org":"') + String(ORG).upper() + '",')
    for i in range(len(orgs)):
        assert_equal(
            _err(v, _hand(_header(kid), _payload(org=orgs[i]))),
            "IdentityTokenError: claim org is not a UUID",
        )


def test_other_members_are_ignored_and_not_returned() raises:
    # A member outside the seven (here a scope) is not read: the token
    # verifies and the claim has no place to carry it.
    var v = _verifier(_set(KEY_A))
    var kid = _signer(KEY_A).kid()
    var c = v.verify(
        _hand(_header(kid), _payload(extra=',"scope":"admin"')), NOW
    )
    assert_equal(c.payload_json(), _user().payload_json())


def test_the_verifier_refuses_a_bad_issuer_or_a_set_with_no_es256_key() raises:
    var empty = String("")
    try:
        _ = IdentityTokenVerifier(_set(KEY_A), issuer="", audience=_id(AUD))
    except e:
        empty = String(e)
    assert_equal(empty, "IdentityTokenError: the issuer is empty")
    var seed = List[UInt8](length=32, fill=UInt8(7))
    var keys = List[Jwk]()
    keys.append(JwsSigner.eddsa(SecretValue(Span(seed))).public_jwk())
    var none = String("")
    try:
        _ = _verifier(_set_of(keys))
    except e:
        none = String(e)
    assert_equal(none, "JoseError: the key set holds no key for ES256")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
