# =============================================================================
# aws_core/tests/test_sts_session_policy.mojo
# =============================================================================
#
# STS AssumeRole with an inline session policy: the `Policy` form field of
# the signed request, and the answer STS gives to such a call.
#
# The golden tests/fixtures/sts_assume_role_policy.request was signed
# independently of this package (HMAC-SHA256 over the canonical request,
# computed outside komira), so the test is not this package agreeing with
# itself. Keys are AWS's documented example pair; the account, role and
# tokens are fake.
# =============================================================================

from std.testing import assert_equal, assert_true

from aws_core import (
    AwsCredential,
    CredentialHttpRequest,
    CredentialHttpResponse,
    build_assume_role,
    parse_sts_credentials,
)


comptime _FIX = "src/aws_core/tests/fixtures/"
comptime _KEY = "AKIAIOSFODNN7EXAMPLE"
comptime _SECRET = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
comptime _DATE = "20260915T120000Z"
comptime _ROLE = "arn:aws:iam::123456789012:role/example-log-role"
comptime _SESSION = "js-0123456789abcdef"
comptime _POLICY = (
    '{"Statement":[{"Effect":"Allow",'
    '"Action":["s3:PutObject","s3:DeleteObject"],'
    '"Resource":"arn:aws:s3:::example-logs/js-0123456789abcdef/*"}]}'
)


def _read(name: String) raises -> String:
    with open(String(_FIX) + name, "r") as f:
        return f.read()


def _wire(req: CredentialHttpRequest) -> String:
    return String(unsafe_from_utf8=Span(req.to_wire()))


def _source() -> AwsCredential:
    return AwsCredential(String(_KEY), String(_SECRET), String(""))


def _with_policy(policy: String) raises -> CredentialHttpRequest:
    return build_assume_role(
        String(_ROLE),
        String(_SESSION),
        String(""),
        String("3600"),
        String("us-west-2"),
        _source(),
        String(_DATE),
        policy=policy,
    )


def test_policy_signed_form() raises:
    """The signed AssumeRole carries the policy as the form's last field,
    percent-encoded, inside the signed body: byte for byte the golden."""
    var req = _with_policy(String(_POLICY))
    var want = _read("sts_assume_role_policy.request")
    assert_true(want.find("\r\n").or_else(-1) >= 0, "the golden lost its CRLF line ends")
    var got = _wire(req)
    if got != want:
        raise Error(
            "request differs from the golden\n--- got ---\n" + got
            + "\n--- want ---\n" + want
        )
    assert_true(got.find(_SECRET).or_else(-1) < 0, "the secret is on the wire")


def test_policy_value_encoded() raises:
    """Every byte of the policy outside the unreserved set is percent-encoded
    (a space is %20, never '+'), so no character of it can end the field or
    add another one."""
    var req = _with_policy("a b" + chr(10) + "+&=%")
    assert_equal(
        req.body_text(),
        "Action=AssumeRole&Version=2011-06-15"
        "&RoleArn=arn%3Aaws%3Aiam%3A%3A123456789012%3Arole%2Fexample-log-role"
        "&RoleSessionName=js-0123456789abcdef&DurationSeconds=3600"
        "&Policy=a%20b%0A%2B%26%3D%25",
    )


def test_empty_policy_omitted() raises:
    """An empty policy sends no Policy field: the request is byte for byte
    the one built without the argument."""
    var a = build_assume_role(
        String("arn:aws:iam::123456789012:role/example-role"),
        String("komira-test"),
        String("example-external-id"),
        String("1800"),
        String("us-west-2"),
        _source(),
        String(_DATE),
        policy=String(""),
    )
    assert_equal(_wire(a), _read("sts_assume_role.request"))
    assert_true(a.body_text().find("Policy").or_else(-1) < 0, a.body_text())


def test_policy_answer_parses() raises:
    """STS's answer to an AssumeRole with a session policy (it adds
    PackedPolicySize) yields the credential and its expiry."""
    var t = parse_sts_credentials(
        String("AssumeRole"),
        CredentialHttpResponse(200, _read("sts_assume_role_policy.response.xml")),
    )
    assert_equal(t.credential.access_key_id, "ASIASESSIONPOLICYEXA")
    assert_equal(
        t.credential.secret_access_key,
        "FAKEsessionPolicySecretKeyEXAMPLEKEY0000",
    )
    assert_equal(t.credential.session_token, "FAKE-SESSION-POLICY-SESSION-TOKEN")
    assert_equal(t.expiration, "2026-09-15T13:00:00Z")


def test_policy_too_large_refused() raises:
    """STS's refusal of a policy over its packed size limit is an error that
    names the code and message, exactly."""
    try:
        _ = parse_sts_credentials(
            String("AssumeRole"),
            CredentialHttpResponse(
                400, _read("sts_packed_policy_too_large.response.xml")
            ),
        )
    except e:
        assert_equal(
            String(e),
            "STS AssumeRole refused (HTTP 400): PackedPolicyTooLarge: Packed"
            " size of the session policy exceeds the limit",
        )
        return
    raise Error("a PackedPolicyTooLarge answer was accepted")


def main() raises:
    test_policy_signed_form()
    test_policy_value_encoded()
    test_empty_policy_omitted()
    test_policy_answer_parses()
    test_policy_too_large_refused()
    print("OK")
