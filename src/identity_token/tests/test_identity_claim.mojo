# =============================================================================
# test_identity_claim.mojo: the identity claim (`IdentityClaim`,
#   `SubjectKind`): exactly seven members in a fixed order, the lifetime
#   fixed at 300 s inside the three constructors, the units guard on `iat`,
#   and the three `sub_kind` values.
# =============================================================================
#
# The claim is checked as bytes and as the JSON object those bytes parse to
# (json's strict parser), since a member could be added to the struct and
# left out of the payload, or the reverse. Times are seconds; NOW is a fixed
# time in 2027.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from identity_token import (
    IDENTITY_TOKEN_IAT_CEILING_S,
    IDENTITY_TOKEN_LIFETIME_S,
    SUB_KIND_AGENT,
    SUB_KIND_CLAIM,
    SUB_KIND_SERVICE,
    SUB_KIND_USER,
    IdentityClaim,
    SubjectKind,
)
from json import JSON_NUMBER, JSON_OBJECT, JSON_STRING, parse_json_value
from uuid import Uuid
from uuid.uuid import from_hyphenated


comptime ISS = "https://login.example.com"
comptime SUB = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60a1"
comptime ORG = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2"
comptime AUD = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60c3"
comptime NOW: Int64 = 1800000000
comptime UNITS_REFUSED = (
    "IdentityTokenError: iat is not a time in seconds (1 to 99999999999): a"
    " time in microseconds would never expire"
)
comptime KIND_REFUSED = (
    "IdentityTokenError: claim sub_kind is not user, service or agent"
)


def _id(s: String) raises -> Uuid:
    return from_hyphenated(s)


def _user(iat: Int64 = NOW, iss: String = ISS) raises -> IdentityClaim:
    return IdentityClaim.for_user(
        issuer=iss, subject=_id(SUB), org=_id(ORG), audience=_id(AUD), iat=iat
    )


def _service(iat: Int64 = NOW, iss: String = ISS) raises -> IdentityClaim:
    return IdentityClaim.for_service(
        issuer=iss, subject=_id(SUB), org=_id(ORG), audience=_id(AUD), iat=iat
    )


def _agent(iat: Int64 = NOW, iss: String = ISS) raises -> IdentityClaim:
    return IdentityClaim.for_agent(
        issuer=iss, subject=_id(SUB), org=_id(ORG), audience=_id(AUD), iat=iat
    )


def _agent_err(iat: Int64, iss: String = ISS) -> String:
    try:
        _ = _agent(iat, iss)
    except e:
        return String(e)
    return String("")


def _user_err(iat: Int64, iss: String = ISS) -> String:
    try:
        _ = _user(iat, iss)
    except e:
        return String(e)
    return String("")


def _service_err(iat: Int64, iss: String = ISS) -> String:
    try:
        _ = _service(iat, iss)
    except e:
        return String(e)
    return String("")


def _kind_err(wire: String) -> String:
    try:
        _ = SubjectKind.from_wire(wire)
    except e:
        return String(e)
    return String("")


def test_the_payload_is_exactly_the_seven_claims_in_order() raises:
    # The bytes a mint signs: seven members, this order, no whitespace,
    # nothing that could name a permission.
    var c = _user()
    assert_equal(
        c.payload_json(),
        String('{"iss":"https://login.example.com",')
        + '"sub":"0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60a1","sub_kind":"user",'
        + '"aud":"0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60c3",'
        + '"org":"0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2",'
        + '"iat":1800000000,"exp":1800000300}',
    )
    var obj = parse_json_value(c.payload_json())
    assert_equal(obj.kind, JSON_OBJECT)
    var want = List[String]()
    for name in ["iss", "sub", "sub_kind", "aud", "org", "iat", "exp"]:
        want.append(String(name))
    assert_equal(len(obj.obj_keys), 7)
    for i in range(7):
        assert_equal(obj.obj_keys[i], want[i])
    for i in range(5):
        assert_equal(obj.children[i].kind, JSON_STRING)
    assert_equal(obj.children[5].kind, JSON_NUMBER)
    assert_equal(obj.children[6].kind, JSON_NUMBER)


def test_the_two_kinds_differ_only_in_sub_kind() raises:
    # A person's and an app's claim with every other member equal: the
    # payloads differ, and only in the sub_kind member.
    var u = _user()
    var s = _service()
    assert_true(u.subject_kind() == SubjectKind.user())
    assert_true(s.subject_kind() == SubjectKind.service())
    assert_true(u.subject_kind() != s.subject_kind())
    assert_equal(
        u.payload_json().replace('"sub_kind":"user"', '"sub_kind":"service"'),
        s.payload_json(),
    )
    assert_false(u.payload_json() == s.payload_json())
    assert_equal(String(SUB_KIND_CLAIM), String("sub_kind"))
    assert_equal(SubjectKind.user().wire(), String(SUB_KIND_USER))
    assert_equal(SubjectKind.service().wire(), String(SUB_KIND_SERVICE))


def test_the_claim_reads_back_what_it_was_built_from() raises:
    var c = _service()
    assert_equal(c.issuer(), String(ISS))
    assert_true(c.subject() == _id(SUB))
    assert_true(c.org() == _id(ORG))
    assert_true(c.audience() == _id(AUD))
    assert_equal(c.iat(), NOW)
    assert_equal(c.exp(), NOW + 300)


def test_the_lifetime_is_300_seconds_from_both_constructors() raises:
    # exp is iat + 300 whatever iat is; neither constructor takes a
    # lifetime, so there is nothing to widen.
    assert_equal(IDENTITY_TOKEN_LIFETIME_S, Int64(300))
    for iat in [Int64(1), NOW, IDENTITY_TOKEN_IAT_CEILING_S - 1]:
        assert_equal(_user(iat).exp() - _user(iat).iat(), Int64(300))
        assert_equal(_service(iat).exp(), iat + 300)


def test_the_units_guard_refuses_an_iat_that_is_not_seconds() raises:
    # 1 and 99999999999 are the ends of the accepted range; 0, a negative
    # time, 1e11 and a time in microseconds are refused by both
    # constructors.
    assert_equal(IDENTITY_TOKEN_IAT_CEILING_S, Int64(100_000_000_000))
    assert_equal(_user_err(1), "")
    assert_equal(_user_err(IDENTITY_TOKEN_IAT_CEILING_S - 1), "")
    for iat in [
        Int64(0),
        Int64(-1),
        IDENTITY_TOKEN_IAT_CEILING_S,
        NOW * 1_000_000,
    ]:
        assert_equal(_user_err(iat), UNITS_REFUSED)
        assert_equal(_service_err(iat), UNITS_REFUSED)


def test_an_empty_issuer_or_a_control_character_is_refused() raises:
    assert_equal(
        _user_err(NOW, ""), "IdentityTokenError: the issuer is empty"
    )
    # LF, TAB, the last C0 control (0x1F) and DEL.
    var bad = List[String]()
    bad.append(String("https://login.example\n.com"))
    bad.append(String("https://login.example.com\t"))
    bad.append(String("https://login.example.com") + chr(0x1F))
    bad.append(String("https://login.example.com") + chr(0x7F))
    for i in range(len(bad)):
        assert_equal(
            _service_err(NOW, bad[i]),
            "IdentityTokenError: the issuer holds a control character",
        )
    # The neighbours of the refused bytes are taken: space (0x20) and `~`
    # (0x7E).
    assert_equal(_user_err(NOW, "https://login.example.com b"), "")
    assert_equal(_user_err(NOW, "https://login.example.com~"), "")


def test_an_issuer_with_a_quote_is_escaped_not_broken_out_of() raises:
    # A quote or a backslash in the issuer stays inside the iss string: the
    # payload still parses to seven members and iss reads back unchanged.
    var iss = String('https://a.example/"x\\y')
    var obj = parse_json_value(_user(NOW, iss).payload_json())
    assert_equal(len(obj.obj_keys), 7)
    assert_equal(obj.children[0].text, iss)


def test_an_agent_claim_differs_from_a_persons_only_in_sub_kind() raises:
    # The same seven members in the same order, every one but sub_kind equal
    # to a person's claim built from the same values: an agent token carries
    # nothing a person's does not.
    var a = _agent()
    var u = _user()
    assert_true(a.subject_kind() == SubjectKind.agent())
    assert_equal(
        a.payload_json(),
        String('{"iss":"https://login.example.com",')
        + '"sub":"0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60a1","sub_kind":"agent",'
        + '"aud":"0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60c3",'
        + '"org":"0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2",'
        + '"iat":1800000000,"exp":1800000300}',
    )
    assert_equal(
        u.payload_json().replace('"sub_kind":"user"', '"sub_kind":"agent"'),
        a.payload_json(),
    )
    assert_equal(a.issuer(), String(ISS))
    assert_true(a.subject() == _id(SUB))
    assert_true(a.org() == _id(ORG))
    assert_true(a.audience() == _id(AUD))
    assert_equal(SubjectKind.agent().wire(), String(SUB_KIND_AGENT))
    assert_equal(String(SUB_KIND_AGENT), String("agent"))


def test_an_agent_claim_has_the_same_lifetime_units_and_issuer_rules() raises:
    # exp = iat + 300 at both ends of the accepted iat range; the units
    # guard and the issuer checks refuse what they refuse for a person.
    for iat in [Int64(1), NOW, IDENTITY_TOKEN_IAT_CEILING_S - 1]:
        assert_equal(_agent(iat).exp(), iat + IDENTITY_TOKEN_LIFETIME_S)
    for iat in [
        Int64(0),
        Int64(-1),
        IDENTITY_TOKEN_IAT_CEILING_S,
        NOW * 1_000_000,
    ]:
        assert_equal(_agent_err(iat), UNITS_REFUSED)
    assert_equal(
        _agent_err(NOW, ""), "IdentityTokenError: the issuer is empty"
    )
    assert_equal(
        _agent_err(NOW, "https://login.example\n.com"),
        "IdentityTokenError: the issuer holds a control character",
    )


def test_the_three_kinds_are_distinct() raises:
    # A check for a person (== user()) is false for an app and for an
    # agent, and the agent is neither of the other two.
    var kinds = List[SubjectKind]()
    kinds.append(SubjectKind.user())
    kinds.append(SubjectKind.service())
    kinds.append(SubjectKind.agent())
    for i in range(3):
        for j in range(3):
            assert_equal(kinds[i] == kinds[j], i == j)
            assert_equal(kinds[i] != kinds[j], i != j)


def test_sub_kind_is_exactly_user_service_or_agent() raises:
    assert_true(SubjectKind.from_wire("user") == SubjectKind.user())
    assert_true(SubjectKind.from_wire("service") == SubjectKind.service())
    assert_true(SubjectKind.from_wire("agent") == SubjectKind.agent())
    for bad in ["", "admin", "Service", "USER", "0", "1", " user", "users"]:
        assert_equal(_kind_err(bad), KIND_REFUSED)
    # Other spellings of agent, and the word the claim name ends in.
    for bad in ["Agent", "AGENT", "agents", " agent", "agent ", "kind"]:
        assert_equal(_kind_err(bad), KIND_REFUSED)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
