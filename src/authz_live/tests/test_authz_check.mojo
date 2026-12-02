# =============================================================================
# test_authz_check.mojo: the check on the wire. The call's method, path,
#   headers and body byte for byte; a value that cannot add a member; and
#   each reply with the outcome it means, where only a 200 saying
#   `"allow":true` allows.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from authz_live import (
    AUTHZ_APP_CREDENTIAL_HEADER,
    AUTHZ_CHECK_METHOD,
    AUTHZ_CHECK_PATH,
    AUTHZ_SCOPE_MEMBER,
    AuthzCheckCall,
    AuthzCheckReply,
    AuthzCheckRequest,
    AuthzOutcome,
    interpret_authz_check_reply,
)
from uuid import Uuid
from uuid.uuid import from_hyphenated


comptime APP = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60c3"
comptime RES = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f6101"
comptime SCOPE = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f6202"


def _id(s: String) raises -> Uuid:
    return from_hyphenated(s)


def _request(
    action: String = "write", scope: Optional[Uuid] = Optional[Uuid]()
) raises -> AuthzCheckRequest:
    return AuthzCheckRequest(
        resource_type=3, resource_id=_id(RES), action=action, scope=scope
    )


def _call(request: AuthzCheckRequest) raises -> AuthzCheckCall:
    return AuthzCheckCall(
        user_token="user.token.bytes",
        app_credential="app.token.bytes",
        audience=_id(APP),
        request=request,
    )


def _reply(status: Int, body: String) -> AuthzOutcome:
    return interpret_authz_check_reply(AuthzCheckReply(status, body))


def test_the_call_is_a_post_with_both_credentials_in_their_own_headers() raises:
    var call = _call(_request())
    assert_equal(call.method(), "POST")
    assert_equal(call.method(), AUTHZ_CHECK_METHOD)
    assert_equal(call.path(), "/v1/authz/check")
    assert_equal(call.path(), AUTHZ_CHECK_PATH)
    assert_equal(call.header_count(), 3)
    assert_equal(call.header_name(0), "authorization")
    assert_equal(call.header_value(0), "Bearer user.token.bytes")
    assert_equal(call.header_name(1), "x-komira-app-credential")
    assert_equal(call.header_name(1), AUTHZ_APP_CREDENTIAL_HEADER)
    assert_equal(call.header_value(1), "app.token.bytes")
    assert_equal(call.header_name(2), "content-type")
    assert_equal(call.header_value(2), "application/json")
    assert_equal(
        call.header("x-komira-app-credential").value(), "app.token.bytes"
    )
    assert_false(Bool(call.header("cookie")))


def test_the_body_names_the_audience_and_the_question_and_no_principal() raises:
    assert_equal(
        _call(_request()).body(),
        String('{"audience":"')
        + APP
        + '","resourceType":3,"resourceId":"'
        + RES
        + '","action":"write"}',
    )


def test_a_scope_goes_on_the_wire_last_as_workspace_id() raises:
    assert_equal(AUTHZ_SCOPE_MEMBER, "workspaceId")
    assert_equal(
        _call(_request("read", Optional[Uuid](_id(SCOPE)))).body(),
        String('{"audience":"')
        + APP
        + '","resourceType":3,"resourceId":"'
        + RES
        + '","action":"read","workspaceId":"'
        + SCOPE
        + '"}',
    )


def test_an_action_holding_a_quote_cannot_add_a_member() raises:
    # Written as one escaped string: the login service sees one unknown
    # action (and answers 422), never a second resourceId.
    var body = _call(_request('read","resourceId":"x')).body()
    assert_equal(
        body,
        String('{"audience":"')
        + APP
        + '","resourceType":3,"resourceId":"'
        + RES
        + '","action":"read\\",\\"resourceId\\":\\"x"}',
    )


def test_same_question_compares_every_part_and_the_scope() raises:
    var base = _request()
    assert_true(base.same_question(_request()))
    assert_false(base.same_question(_request("read")))
    var other_type = AuthzCheckRequest(
        resource_type=4, resource_id=_id(RES), action="write"
    )
    assert_false(base.same_question(other_type))
    var other_id = AuthzCheckRequest(
        resource_type=3, resource_id=_id(SCOPE), action="write"
    )
    assert_false(base.same_question(other_id))
    var scoped = _request("write", Optional[Uuid](_id(SCOPE)))
    assert_false(base.same_question(scoped))
    assert_false(scoped.same_question(base))
    var same_scope = _request("write", Optional[Uuid](_id(SCOPE)))
    assert_true(scoped.same_question(same_scope))
    assert_false(
        scoped.same_question(_request("write", Optional[Uuid](_id(RES))))
    )


def test_a_200_saying_allow_true_is_an_allow() raises:
    var o = _reply(200, '{"allow":true}')
    assert_true(o.is_allowed())
    assert_false(o.is_denied())
    assert_false(o.is_unavailable())
    assert_false(o.from_cache())
    assert_equal(o.status().value(), 200)
    assert_equal(o.reason(), "")
    # Other members do not change it.
    assert_true(_reply(200, '{"allow":true,"reason":"ignored"}').is_allowed())
    assert_true(_reply(200, '{"note":"x","allow":true}').is_allowed())
    assert_true(_reply(200, '{"allow":false,"note":"x"}').is_denied())


def test_a_200_saying_allow_false_is_a_deny_with_its_reason() raises:
    var o = _reply(200, '{"allow":false,"reason":"no_membership"}')
    assert_true(o.is_denied())
    assert_false(o.is_allowed())
    assert_false(o.is_unavailable())
    assert_equal(o.reason(), "no_membership")
    assert_equal(o.status().value(), 200)
    # No reason, or a reason that is not a string, is still a deny.
    var bare = _reply(200, '{"allow":false}')
    assert_true(bare.is_denied())
    assert_equal(bare.reason(), "")
    var odd = _reply(200, '{"reason":7,"allow":false}')
    assert_true(odd.is_denied())
    assert_equal(odd.reason(), "")


def test_every_status_but_200_is_unavailable_whatever_the_body() raises:
    var statuses = List[Int]()
    statuses.append(201)
    statuses.append(204)
    statuses.append(401)
    statuses.append(403)
    statuses.append(405)
    statuses.append(422)
    statuses.append(500)
    statuses.append(503)
    for i in range(len(statuses)):
        var o = _reply(statuses[i], '{"allow":true}')
        assert_true(o.is_unavailable(), String(statuses[i]))
        assert_false(o.is_allowed(), String(statuses[i]))
        assert_equal(o.status().value(), statuses[i])


def test_a_200_that_cannot_be_read_is_unavailable_never_an_allow() raises:
    var bodies = List[String]()
    bodies.append("")
    bodies.append("allow")
    bodies.append('{"allow":true')
    bodies.append('[{"allow":true}]')
    bodies.append('"allow":true')
    bodies.append("{}")
    bodies.append('{"reason":"x"}')
    bodies.append('{"allow":"true"}')
    bodies.append('{"allow":1}')
    bodies.append('{"allow":null}')
    # A member named twice: the earlier text search read the true and
    # allowed.
    bodies.append('{"allow":false,"allow":true}')
    bodies.append('{"allow":true,"allow":true}')
    # Deeper than a reply ever is.
    bodies.append('{"allow":true,"x":[[[[[1]]]]]}')
    for i in range(len(bodies)):
        var o = _reply(200, bodies[i])
        assert_true(o.is_unavailable(), bodies[i])
        assert_false(o.is_allowed(), bodies[i])
        assert_equal(o.status().value(), 200, bodies[i])


def test_the_named_outcomes_say_what_they_are() raises:
    var cached = AuthzOutcome.allow_from_cache()
    assert_true(cached.is_allowed())
    assert_true(cached.from_cache())
    assert_equal(cached.status().value(), 200)
    var down = AuthzOutcome.unavailable(Optional[Int]())
    assert_true(down.is_unavailable())
    assert_false(down.is_allowed())
    assert_false(Bool(down.status()))
    assert_false(down.from_cache())
    var deny = AuthzOutcome.deny("r")
    assert_false(deny.from_cache())
    assert_equal(deny.reason(), "r")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
