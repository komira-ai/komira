# =============================================================================
# auth.mojo -- every request is signed with SigV4, and the signature checks
# =============================================================================
#
# A request is signed in the Authorization header or as a presigned URL
# (the X-Amz-* query parameters); one with neither is refused AccessDenied,
# as is one with both. aws_core reads the claim (`sigv4_claim`), the key id
# it names is looked up in the configuration (an unknown one is 403
# InvalidAccessKeyId, as S3 answers it), and aws_core checks the signature
# against that key's secret (`sigv4_verify`): the scope's region must be the
# server's and its service `s3`, the signing time within 15 minutes of the
# server's clock, the canonical path the path as it was sent (S3's rule).
# Each of aws_core's refusals is answered with the code it names
# (SignatureDoesNotMatch, RequestTimeTooSkewed, AuthorizationHeaderMalformed,
# ...), with S3's status for that code.
#
# THE PAYLOAD HASH. A header-signed request names it in
# x-amz-content-sha256, and S3 requires the header: without it the request
# is 400 InvalidRequest. A presigned URL signs UNSIGNED-PAYLOAD. What the
# hash claims is checked against the body as it is read (body.mojo).
# =============================================================================

from aws_core import (
    UNSIGNED_PAYLOAD,
    Header,
    SigV4Claim,
    SigV4Verified,
    SigV4VerifyContext,
    sigv4_claim,
    sigv4_verify,
)

from .config import S3ServerConfig
from .s3_error import S3Error

comptime S3_SIGNING_NAME = "s3"


struct S3Signed(Movable):
    """A request whose signature checked: the payload hash it signed (the
    x-amz-content-sha256 value, or UNSIGNED-PAYLOAD for a presigned URL) and
    aws_core's record of the check, whose chunk chain checks an aws-chunked
    body."""

    var payload: String
    var verified: SigV4Verified

    def __init__(out self, var payload: String, var verified: SigV4Verified):
        self.payload = payload^
        self.verified = verified^


def header_value(headers: List[Header], name: String) -> Optional[String]:
    """The value of the header `name` (lower case) in `headers`, whose names
    are lower case, or none."""
    for h in headers:
        if h.name == name:
            return Optional[String](h.value)
    return Optional[String]()


def authenticate(
    method: String,
    target: String,
    headers: List[Header],
    config: S3ServerConfig,
    now_unix_seconds: Int,
) raises S3Error -> S3Signed:
    """Check the signature of a request (module header). `target` is the
    path and query as they were sent; `headers` have lower-case names."""
    var claim = _claim(target, headers)
    var secret = config.secret_of(claim.access_key_id)
    if not secret:
        raise S3Error(
            String("InvalidAccessKeyId"),
            String("The AWS Access Key Id you provided does not exist in our records."),
        )
    var payload = String(UNSIGNED_PAYLOAD)
    if not claim.presigned:
        var named = header_value(headers, String("x-amz-content-sha256"))
        if not named:
            raise S3Error(
                String("InvalidRequest"),
                String("Missing required header for this request: x-amz-content-sha256"),
            )
        payload = named.value()
    var ctx = SigV4VerifyContext(
        config.region,
        String(S3_SIGNING_NAME),
        now_unix_seconds,
        normalize_path=False,
        uri_encode_path=False,
    )
    try:
        var verified = sigv4_verify(claim, method, target, headers, payload, secret.value(), ctx)
        return S3Signed(payload^, verified^)
    except e:
        raise S3Error(e.code, e.message)


def _claim(target: String, headers: List[Header]) raises S3Error -> SigV4Claim:
    try:
        return sigv4_claim(target, headers)
    except e:
        raise S3Error(e.code, e.message)
