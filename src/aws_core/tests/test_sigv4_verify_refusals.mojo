# =============================================================================
# aws_core/tests/test_sigv4_verify_refusals.mojo
# =============================================================================
#
# What the SigV4 verifier refuses, each refusal by its code and its whole
# message: an expired presigned URL (and the last second it is good), a
# request whose X-Amz-Date is too far from the clock (and the edges that are
# not), X-Amz-Expires out of range, an unsigned request and one signed in
# both forms, every way a claim cannot be read, a scope of another region or
# service, the headers that must be signed, a date that is not one, a signed
# header the request does not carry, and a signature that is not the
# secret's. And what it accepts: requests this package's signer signs, S3's
# form (verbatim path, x-amz-content-sha256) and the generic one, in both
# forms, with what a verified request gives for its chunk chain.
#
# The clock is fixed: requests are signed at 2026-09-01T00:00:00Z (_T0) with
# the documentation's example key.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from aws_core import (
    MAX_PRESIGN_EXPIRES_SECONDS,
    SIGV4_MAX_SKEW_SECONDS,
    UNSIGNED_PAYLOAD,
    AwsCredential,
    AwsRefusal,
    Header,
    SigV4SigningContext,
    SigV4VerifyContext,
    sigv4_claim,
    sigv4_presign,
    sigv4_sign_payload_hash,
    sigv4_verify,
)

comptime _KEY = "AKIDEXAMPLE"
comptime _SECRET = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"
comptime _DATE = "20260901T000000Z"
comptime _T0 = 1788220800
comptime _HOST = "examplebucket.s3.us-east-1.amazonaws.com"
comptime _PAYLOAD = "44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072"

comptime _MALFORMED_HEADER = (
    "AuthorizationHeaderMalformed: The Authorization header, or the scope of"
    " its credential, is malformed."
)
comptime _MALFORMED_QUERY = (
    "AuthorizationQueryParametersError: The X-Amz-* query parameters of a"
    " presigned URL, or the scope of its credential, are malformed."
)
comptime _MISMATCH = (
    "SignatureDoesNotMatch: The request signature does not match the one"
    " calculated from the request."
)
comptime _SKEWED = (
    "RequestTimeTooSkewed: The time of the request is too far from the time"
    " of the server."
)
comptime _EXPIRED = "AccessDenied: Request has expired."
comptime _EXPIRES_RANGE = (
    "AuthorizationQueryParametersError: X-Amz-Expires is zero, or longer"
    " than this server accepts."
)


def _sign_ctx(s3: Bool, service: String = "s3") -> SigV4SigningContext:
    return SigV4SigningContext(
        AwsCredential(String(_KEY), String(_SECRET), String("")),
        String("us-east-1"),
        service,
        String(_DATE),
        sign_payload_header=s3,
        normalize_path=not s3,
        uri_encode_path=not s3,
    )


def _verify_ctx(
    now: Int,
    s3: Bool = True,
    region: String = "us-east-1",
    service: String = "s3",
    max_expires: Int = MAX_PRESIGN_EXPIRES_SECONDS,
) -> SigV4VerifyContext:
    return SigV4VerifyContext(
        region,
        service,
        now,
        normalize_path=not s3,
        uri_encode_path=not s3,
        max_presign_expires_seconds=max_expires,
    )


def _host() -> List[Header]:
    var h = List[Header]()
    h.append(Header(String("Host"), String(_HOST)))
    return h^


def _header_signed(target: String = "/photos/a%20b.jpg") raises -> List[Header]:
    """An S3 PUT's headers, signed in the Authorization header at _T0."""
    var headers = _host()
    var r = sigv4_sign_payload_hash(
        String("PUT"), target, headers, String(_PAYLOAD), _sign_ctx(True)
    )
    for i in range(len(r.headers_to_add)):
        headers.append(r.headers_to_add[i])
    return headers^


def _presigned(expires: Int = 600) raises -> String:
    """An S3 GET's target, presigned at _T0."""
    var r = sigv4_presign(
        String("GET"),
        String("/photos/a%20b.jpg"),
        _host(),
        String(UNSIGNED_PAYLOAD),
        _sign_ctx(True),
        expires,
    )
    return r.signed_target


def _check(
    method: String,
    target: String,
    headers: List[Header],
    payload: String,
    ctx: SigV4VerifyContext,
    secret: String = _SECRET,
) -> String:
    """"" when the request verifies, else the refusal as it writes."""
    try:
        var claim = sigv4_claim(target, headers)
        _ = sigv4_verify(claim, method, target, headers, payload, secret, ctx)
        return String("")
    except e:
        return String(e)


def _put(headers: List[Header], ctx: SigV4VerifyContext, target: String = "/photos/a%20b.jpg") -> String:
    return _check(String("PUT"), target, headers, String(_PAYLOAD), ctx)


def _get_with(target: String, ctx: SigV4VerifyContext, headers: List[Header]) -> String:
    return _check(String("GET"), target, headers, String(UNSIGNED_PAYLOAD), ctx)


def _get(target: String, ctx: SigV4VerifyContext) -> String:
    return _get_with(target, ctx, _host())


def _with_auth(var headers: List[Header], value: String) -> List[Header]:
    """`headers` with the Authorization header's value replaced."""
    for i in range(len(headers)):
        if headers[i].name == "Authorization":
            headers[i].value = value
    return headers^


def _auth(headers: List[Header]) -> String:
    for i in range(len(headers)):
        if headers[i].name == "Authorization":
            return headers[i].value
    return String("")


def _signature_of(headers: List[Header]) -> String:
    var a = _auth(headers)
    return String(a[byte = a.find("Signature=").or_else(-1) + 10 :])


# -----------------------------------------------------------------------------
# Accepted
# -----------------------------------------------------------------------------


def test_s3_header_form_verifies() raises:
    var headers = _header_signed()
    assert_equal(_put(headers, _verify_ctx(_T0)), "")
    var claim = sigv4_claim(String("/photos/a%20b.jpg"), headers)
    assert_false(claim.presigned)
    assert_equal(claim.access_key_id, _KEY)
    assert_equal(claim.scope(), "20260901/us-east-1/s3/aws4_request")
    var v = sigv4_verify(
        claim,
        String("PUT"),
        String("/photos/a%20b.jpg"),
        headers,
        String(_PAYLOAD),
        String(_SECRET),
        _verify_ctx(_T0),
    )
    assert_equal(v.access_key_id, _KEY)
    assert_false(v.presigned)
    assert_equal(v.amz_date, _DATE)
    assert_equal(v.scope, "20260901/us-east-1/s3/aws4_request")
    assert_equal(v.signature, _signature_of(headers))


def test_s3_presigned_form_verifies() raises:
    var target = _presigned()
    assert_equal(_get(target, _verify_ctx(_T0)), "")
    var claim = sigv4_claim(target, _host())
    assert_true(claim.presigned)
    assert_equal(claim.expires_seconds, 600)
    assert_equal(len(claim.signed_headers), 1)
    assert_equal(claim.signed_headers[0], "host")


def test_generic_service_verifies() raises:
    # A service other than S3: the path is normalized and encoded, the body
    # hashed, no x-amz-content-sha256.
    var headers = _host()
    var r = sigv4_sign_payload_hash(
        String("POST"),
        String("/a/./b/../c d"),
        headers,
        String(_PAYLOAD),
        _sign_ctx(False, String("logs")),
    )
    for i in range(len(r.headers_to_add)):
        headers.append(r.headers_to_add[i])
    var ctx = _verify_ctx(_T0, s3=False, service=String("logs"))
    assert_equal(_check(String("POST"), String("/a/./b/../c d"), headers, String(_PAYLOAD), ctx), "")
    # The same path, written another way, names the same resource.
    assert_equal(_check(String("POST"), String("/a//c d"), headers, String(_PAYLOAD), ctx), "")
    assert_equal(_check(String("POST"), String("/a/c e"), headers, String(_PAYLOAD), ctx), _MISMATCH)


def test_upper_case_signature_verifies() raises:
    var headers = _header_signed()
    var a = _auth(headers)
    var sig = _signature_of(headers)
    var upper = a.replace(sig, sig.upper())
    assert_equal(_put(_with_auth(headers.copy(), upper), _verify_ctx(_T0)), "")


# -----------------------------------------------------------------------------
# Time
# -----------------------------------------------------------------------------


def test_expired_presign_is_refused() raises:
    var target = _presigned(600)
    assert_equal(_get(target, _verify_ctx(_T0 + 599)), "")
    assert_equal(_get(target, _verify_ctx(_T0 + 600)), _EXPIRED)
    assert_equal(_get(target, _verify_ctx(_T0 + 86400)), _EXPIRED)


def test_presign_date_ahead_of_clock() raises:
    var target = _presigned(600)
    assert_equal(_get(target, _verify_ctx(_T0 - SIGV4_MAX_SKEW_SECONDS)), "")
    assert_equal(_get(target, _verify_ctx(_T0 - SIGV4_MAX_SKEW_SECONDS - 1)), _SKEWED)


def test_header_skew_both_ways() raises:
    var headers = _header_signed()
    assert_equal(_put(headers, _verify_ctx(_T0 + SIGV4_MAX_SKEW_SECONDS)), "")
    assert_equal(_put(headers, _verify_ctx(_T0 - SIGV4_MAX_SKEW_SECONDS)), "")
    assert_equal(_put(headers, _verify_ctx(_T0 + SIGV4_MAX_SKEW_SECONDS + 1)), _SKEWED)
    assert_equal(_put(headers, _verify_ctx(_T0 - SIGV4_MAX_SKEW_SECONDS - 1)), _SKEWED)


def test_expires_out_of_range() raises:
    var target = _presigned(600)
    # The server's ceiling: 600 is good under a ceiling of 600, not of 599.
    assert_equal(_get(target, _verify_ctx(_T0, max_expires=600)), "")
    assert_equal(_get(target, _verify_ctx(_T0, max_expires=599)), _EXPIRES_RANGE)
    # A ceiling over seven days is held to seven days.
    var week = _presigned(MAX_PRESIGN_EXPIRES_SECONDS)
    assert_equal(_get(week, _verify_ctx(_T0, max_expires=MAX_PRESIGN_EXPIRES_SECONDS + 1)), "")
    var zero = target.replace("X-Amz-Expires=600", "X-Amz-Expires=0")
    assert_equal(_get(zero, _verify_ctx(_T0)), _EXPIRES_RANGE)
    var long = target.replace("X-Amz-Expires=600", "X-Amz-Expires=604801")
    assert_equal(_get(long, _verify_ctx(_T0)), _EXPIRES_RANGE)


def test_date_that_is_not_one() raises:
    var target = _presigned()
    # 31 September does not exist; the scope's day still matches.
    var bad = target.replace("X-Amz-Date=20260901T000000Z", "X-Amz-Date=20260931T000000Z")
    bad = bad.replace("%2F20260901%2F", "%2F20260931%2F")
    assert_equal(_get(bad, _verify_ctx(_T0)), _MALFORMED_QUERY)
    # A real time on another day than the scope's.
    var other = target.replace("X-Amz-Date=20260901T000000Z", "X-Amz-Date=20260902T000000Z")
    assert_equal(_get(other, _verify_ctx(_T0 + 86400)), _MALFORMED_QUERY)
    var headers = _header_signed()
    for i in range(len(headers)):
        if headers[i].name == "X-Amz-Date":
            headers[i].value = String("20260901T240000Z")
    assert_equal(_put(headers, _verify_ctx(_T0)), _MALFORMED_HEADER)


# -----------------------------------------------------------------------------
# Unsigned, or signed twice
# -----------------------------------------------------------------------------


def test_unsigned_request_is_refused() raises:
    assert_equal(
        _get(String("/photos/a.jpg"), _verify_ctx(_T0)),
        "AccessDenied: Access Denied: requests must be signed with AWS"
        " Signature Version 4.",
    )


def test_both_forms_are_refused() raises:
    var headers = _header_signed()
    var target = String("/photos/a%20b.jpg?X-Amz-Algorithm=AWS4-HMAC-SHA256")
    assert_equal(
        _put(headers, _verify_ctx(_T0), target),
        "InvalidArgument: Only one auth mechanism allowed: the"
        " X-Amz-Algorithm query parameter or the Authorization header.",
    )


# -----------------------------------------------------------------------------
# A claim that cannot be read
# -----------------------------------------------------------------------------


def test_malformed_authorization() raises:
    var headers = _header_signed()
    var a = _auth(headers)
    var sig = _signature_of(headers)
    var cred = "Credential=" + String(_KEY) + "/20260901/us-east-1/s3/aws4_request"
    var signed = String(
        "SignedHeaders=host;x-amz-content-sha256;x-amz-date"
    )
    var bad = List[String]()
    bad.append(a.replace("AWS4-HMAC-SHA256 ", "AWS4-HMAC-SHA512 "))
    bad.append(a.replace("AWS4-HMAC-SHA256 ", "AWS4-HMAC-SHA256"))
    bad.append("AWS4-HMAC-SHA256 " + cred + ", " + signed)
    bad.append("AWS4-HMAC-SHA256 " + cred + ", " + signed + ", Signature=" + sig + ", " + cred)
    bad.append("AWS4-HMAC-SHA256 " + cred + ", " + signed + ", Signature=" + sig + ", " + signed)
    bad.append("AWS4-HMAC-SHA256 " + cred + ", " + signed + ", Signature=" + sig + ", Signature=" + sig)
    bad.append("AWS4-HMAC-SHA256 " + cred + ", " + signed + ", =" + sig)
    bad.append("AWS4-HMAC-SHA256 " + cred + ", " + signed + ", Signature" + sig)
    bad.append(a.replace("/aws4_request", "/aws4_request/x"))
    bad.append(a.replace("/aws4_request", "/aws5_request"))
    bad.append(a.replace("/us-east-1/", "//"))
    bad.append(a.replace("Credential=" + String(_KEY), "Credential="))
    bad.append(a.replace("SignedHeaders=host;", "SignedHeaders=Host;"))
    bad.append(a.replace("SignedHeaders=host;", "SignedHeaders=host;;"))
    for i in range(len(bad)):
        assert_equal(_put(_with_auth(headers.copy(), bad[i]), _verify_ctx(_T0)), _MALFORMED_HEADER, msg=bad[i])


def test_header_form_needs_one_date_and_one_authorization() raises:
    var headers = _header_signed()
    var no_date = List[Header]()
    for i in range(len(headers)):
        if headers[i].name != "X-Amz-Date":
            no_date.append(headers[i])
    assert_equal(_put(no_date, _verify_ctx(_T0)), _MALFORMED_HEADER)
    var two_dates = headers.copy()
    two_dates.append(Header(String("x-amz-date"), String(_DATE)))
    assert_equal(_put(two_dates, _verify_ctx(_T0)), _MALFORMED_HEADER)
    var two_auths = headers.copy()
    two_auths.append(Header(String("authorization"), _auth(headers)))
    assert_equal(_put(two_auths, _verify_ctx(_T0)), _MALFORMED_HEADER)


def test_malformed_query() raises:
    var target = _presigned()
    var bad = List[String]()
    bad.append(target.replace("X-Amz-Algorithm=AWS4-HMAC-SHA256", "X-Amz-Algorithm=AWS4-HMAC-SHA512"))
    bad.append(target + "&X-Amz-Date=" + String(_DATE))
    bad.append(target.replace("&X-Amz-SignedHeaders=host", ""))
    bad.append(target.replace("X-Amz-Expires=600", "X-Amz-Expires=6O0"))
    bad.append(target.replace("X-Amz-Expires=600", "X-Amz-Expires="))
    bad.append(target.replace("X-Amz-Expires=600", "X-Amz-Expires=1000000000"))
    bad.append(target.replace("%2Faws4_request", "%2Faws4_reques"))
    bad.append(target.replace("X-Amz-SignedHeaders=host", "X-Amz-SignedHeaders=HOST"))
    for i in range(len(bad)):
        assert_equal(_get(bad[i], _verify_ctx(_T0)), _MALFORMED_QUERY, msg=bad[i])
    var cut = String(target[byte = 0 : target.find("&X-Amz-Signature=").or_else(-1)])
    assert_equal(_get(cut, _verify_ctx(_T0)), _MALFORMED_QUERY)


# -----------------------------------------------------------------------------
# Scope, and what must be signed
# -----------------------------------------------------------------------------


def test_scope_of_another_region_or_service() raises:
    var headers = _header_signed()
    assert_equal(_put(headers, _verify_ctx(_T0, region=String("eu-west-1"))), _MALFORMED_HEADER)
    assert_equal(_put(headers, _verify_ctx(_T0, service=String("s3express"))), _MALFORMED_HEADER)
    var target = _presigned()
    assert_equal(_get(target, _verify_ctx(_T0, region=String("eu-west-1"))), _MALFORMED_QUERY)
    assert_equal(_get(target, _verify_ctx(_T0, service=String("s3express"))), _MALFORMED_QUERY)


def test_headers_that_must_be_signed() raises:
    var headers = _header_signed()
    var a = _auth(headers)
    var from_signed = "SignedHeaders=host;x-amz-content-sha256;x-amz-date"
    assert_equal(
        _put(_with_auth(headers.copy(), a.replace(from_signed, "SignedHeaders=x-amz-content-sha256;x-amz-date")), _verify_ctx(_T0)),
        "AccessDenied: The host header must be signed.",
    )
    assert_equal(
        _put(_with_auth(headers.copy(), a.replace(from_signed, "SignedHeaders=host;x-amz-content-sha256")), _verify_ctx(_T0)),
        "AccessDenied: The x-amz-date header must be signed.",
    )
    assert_equal(
        _put(_with_auth(headers.copy(), a.replace(from_signed, "SignedHeaders=host;x-amz-date")), _verify_ctx(_T0)),
        "AccessDenied: The x-amz-content-sha256 header must be signed.",
    )
    var target = _presigned().replace("X-Amz-SignedHeaders=host", "X-Amz-SignedHeaders=range")
    var with_range = _host()
    with_range.append(Header(String("Range"), String("bytes=0-1")))
    assert_equal(
        _get_with(target, _verify_ctx(_T0), with_range),
        "AccessDenied: The host header must be signed.",
    )


def test_signed_header_the_request_lacks() raises:
    var headers = _header_signed()
    var a = _auth(headers)
    var more = a.replace("SignedHeaders=host;", "SignedHeaders=content-md5;host;")
    assert_equal(_put(_with_auth(headers.copy(), more), _verify_ctx(_T0)), _MALFORMED_HEADER)
    var target = _presigned().replace("X-Amz-SignedHeaders=host", "X-Amz-SignedHeaders=host%3Brange")
    assert_equal(_get(target, _verify_ctx(_T0)), _MALFORMED_QUERY)


# -----------------------------------------------------------------------------
# The signature
# -----------------------------------------------------------------------------


def test_signature_that_is_not_the_secrets() raises:
    var headers = _header_signed()
    assert_equal(
        _check(String("PUT"), String("/photos/a%20b.jpg"), headers, String(_PAYLOAD), _verify_ctx(_T0), String("another secret")),
        _MISMATCH,
    )
    var a = _auth(headers)
    var sig = _signature_of(headers)
    var texts = List[String]()
    texts.append(String(sig[byte = 0:63]))
    texts.append(sig + "0")
    texts.append(String("g") + String(sig[byte = 1:]))
    texts.append(String(""))
    for i in range(len(texts)):
        assert_equal(_put(_with_auth(headers.copy(), a.replace(sig, texts[i])), _verify_ctx(_T0)), _MISMATCH, msg=texts[i])
    # The body hash the request claims is signed.
    assert_equal(
        _check(String("PUT"), String("/photos/a%20b.jpg"), headers, String(UNSIGNED_PAYLOAD), _verify_ctx(_T0)),
        _MISMATCH,
    )
    var target = _presigned()
    var psig = String(target[byte = target.find("X-Amz-Signature=").or_else(-1) + 16 :])
    var other = target.replace(psig, String(psig[byte = 0:63]) + ("0" if psig.endswith("1") else "1"))
    assert_equal(_get(other, _verify_ctx(_T0)), _MISMATCH)


def test_refusal_holds_no_secret() raises:
    var headers = _header_signed()
    var text = _check(String("PUT"), String("/x"), headers, String(_PAYLOAD), _verify_ctx(_T0))
    assert_equal(text, _MISMATCH)
    assert_true(text.find(_SECRET).or_else(-1) < 0)
    assert_true(text.find(_signature_of(headers)).or_else(-1) < 0)


def test_omitted_session_token_in_query() raises:
    var ctx = SigV4SigningContext(
        AwsCredential(String(_KEY), String(_SECRET), String("TOKEN-EXAMPLE")),
        String("us-east-1"),
        String("s3"),
        String(_DATE),
        normalize_path=False,
        uri_encode_path=False,
        omit_session_token=True,
    )
    var r = sigv4_presign(String("GET"), String("/k"), _host(), String(UNSIGNED_PAYLOAD), ctx, 600)
    var omit = SigV4VerifyContext(
        String("us-east-1"),
        String("s3"),
        _T0,
        normalize_path=False,
        uri_encode_path=False,
        omit_session_token=True,
    )
    assert_equal(_get(r.signed_target, omit), "")
    assert_equal(_get(r.signed_target, _verify_ctx(_T0)), _MISMATCH)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
