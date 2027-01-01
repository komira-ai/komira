# =============================================================================
# aws_core/sigv4_verify.mojo -- AWS Signature Version 4, checked by a server
# =============================================================================
#
# The other side of sigv4.mojo: a server takes a request as it arrived (its
# method, its target, its headers) and checks the signature a client put on
# it, in either form:
#
#   - header form: the Authorization header
#       AWS4-HMAC-SHA256 Credential=<key id>/<date>/<region>/<service>/
#       aws4_request, SignedHeaders=<names>, Signature=<hex>
#     with the X-Amz-Date header, within SIGV4_MAX_SKEW_SECONDS of the
#     server's clock either way;
#   - query form (a presigned URL): X-Amz-Algorithm, X-Amz-Credential,
#     X-Amz-Date, X-Amz-Expires, X-Amz-SignedHeaders and X-Amz-Signature in
#     the query, refused from the second X-Amz-Date + X-Amz-Expires on and
#     when X-Amz-Date is more than SIGV4_MAX_SKEW_SECONDS ahead of the clock.
#
# It is two calls, so that the server finds the secret between them:
# `sigv4_claim` reads which key, scope and form a request claims, and
# `sigv4_verify` checks the request against the secret of that key. The
# canonical request is built with sigv4.mojo's own canonical URI, query and
# header rules, so a request signed by `sigv4_sign` or `sigv4_presign`
# verifies, and every case of the AWS SigV4 test suite does
# (tests/test_sigv4_verify.mojo).
#
# A verified request gives the material its streamed body is signed with
# (`SigV4Verified.chunk_chain`): the chain of chunk signatures that
# aws_chunked.mojo checks, each chunk's signature covering the one before it
# from the request's own signature.
#
# Pure computation: no clock (the caller passes the time), no network, no
# environment. A refusal is an AwsRefusal holding the error code AWS answers
# with; its message never holds the secret, a key or a signature.
# =============================================================================

from crypto import (
    constant_time_eq_32,
    hex_lower_array_32,
    hmac_sha256,
    sha256,
    zeroize_inline_array,
)

from ._time import civil, days_from_civil
from .sigv4 import (
    EMPTY_PAYLOAD_SHA256,
    MAX_PRESIGN_EXPIRES_SECONDS,
    SIGV4_ALGORITHM,
    Header,
    _ascii_lower,
    _decode_into,
    _from_bytes,
    _hex_value,
    _join_sorted_pairs,
    _query_pairs,
    _split_target,
    _sub,
    _trim_collapse,
    canonical_query,
    canonical_uri,
)


# How far the X-Amz-Date of a request may be from the server's clock: 15
# minutes, as S3 allows.
comptime SIGV4_MAX_SKEW_SECONDS = 900

comptime _SP = UInt8(0x20)
comptime _COMMA = UInt8(0x2C)
comptime _SEMI = UInt8(0x3B)
comptime _SLASH = UInt8(0x2F)
comptime _EQ = UInt8(0x3D)
comptime _AMP = UInt8(0x26)


# -----------------------------------------------------------------------------
# The refusal
# -----------------------------------------------------------------------------


struct AwsRefusal(Copyable, Movable, Writable):
    """Why a request, or its streamed body, was refused: `code` is the error
    code AWS answers with (`SignatureDoesNotMatch`, `AccessDenied`,
    `RequestTimeTooSkewed`, ...), `message` says what is wrong. It writes
    `<code>: <message>`. The message never holds a secret, a key or a
    signature."""

    var code: String
    var message: String

    def __init__(out self, var code: String, var message: String):
        self.code = code^
        self.message = message^

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.code, ": ", self.message)


def _header_malformed() -> AwsRefusal:
    return AwsRefusal(
        String("AuthorizationHeaderMalformed"),
        String(
            "The Authorization header, or the scope of its credential, is"
            " malformed."
        ),
    )


def _query_malformed() -> AwsRefusal:
    return AwsRefusal(
        String("AuthorizationQueryParametersError"),
        String(
            "The X-Amz-* query parameters of a presigned URL, or the scope of"
            " its credential, are malformed."
        ),
    )


def _malformed(presigned: Bool) -> AwsRefusal:
    if presigned:
        return _query_malformed()
    return _header_malformed()


def _mismatch() -> AwsRefusal:
    return AwsRefusal(
        String("SignatureDoesNotMatch"),
        String(
            "The request signature does not match the one calculated from the"
            " request."
        ),
    )


# -----------------------------------------------------------------------------
# What the server knows
# -----------------------------------------------------------------------------


struct SigV4VerifyContext(Copyable, Movable):
    """What a signature is checked against, apart from the request and the
    secret.

    - `region`, `service`: the scope this server answers for; a credential
      scoped to another is refused.
    - `now_unix_seconds`: the server's clock, read by the caller (a test
      passes a fixed one).
    - `normalize_path`, `uri_encode_path`: the canonical URI rules, as
      `SigV4SigningContext` has them (S3: both False).
    - `omit_session_token`: X-Amz-Security-Token is in the query of a
      presigned URL but not in its signature (a service that signs before the
      token is attached), as the signer's option of that name.
    - `max_presign_expires_seconds`: the longest X-Amz-Expires a presigned URL
      may have, at most MAX_PRESIGN_EXPIRES_SECONDS.
    """

    var region: String
    var service: String
    var now_unix_seconds: Int
    var normalize_path: Bool
    var uri_encode_path: Bool
    var omit_session_token: Bool
    var max_presign_expires_seconds: Int

    def __init__(
        out self,
        region: String,
        service: String,
        now_unix_seconds: Int,
        *,
        normalize_path: Bool = True,
        uri_encode_path: Bool = True,
        omit_session_token: Bool = False,
        max_presign_expires_seconds: Int = MAX_PRESIGN_EXPIRES_SECONDS,
    ):
        self.region = region
        self.service = service
        self.now_unix_seconds = now_unix_seconds
        self.normalize_path = normalize_path
        self.uri_encode_path = uri_encode_path
        self.omit_session_token = omit_session_token
        self.max_presign_expires_seconds = max_presign_expires_seconds


# -----------------------------------------------------------------------------
# The claim
# -----------------------------------------------------------------------------


struct SigV4Claim(Copyable, Movable):
    """What a request says of its own signature, before it is checked.

    `presigned` is the form (query, or the Authorization header).
    `access_key_id` is the key whose secret the server looks up for
    `sigv4_verify`. `date`, `region` and `service` are the credential scope;
    `amz_date` is X-Amz-Date; `signed_headers` the names the signature covers;
    `expires_seconds` is X-Amz-Expires of a presigned URL (0 in the header
    form). `signature` is the hex the request carries.
    """

    var presigned: Bool
    var access_key_id: String
    var date: String
    var region: String
    var service: String
    var amz_date: String
    var signed_headers: List[String]
    var expires_seconds: Int
    var signature: String

    def __init__(
        out self,
        presigned: Bool,
        var access_key_id: String,
        var date: String,
        var region: String,
        var service: String,
        var amz_date: String,
        var signed_headers: List[String],
        expires_seconds: Int,
        var signature: String,
    ):
        self.presigned = presigned
        self.access_key_id = access_key_id^
        self.date = date^
        self.region = region^
        self.service = service^
        self.amz_date = amz_date^
        self.signed_headers = signed_headers^
        self.expires_seconds = expires_seconds
        self.signature = signature^

    def scope(self) -> String:
        """`<date>/<region>/<service>/aws4_request`."""
        return (
            self.date
            + "/"
            + self.region
            + "/"
            + self.service
            + "/aws4_request"
        )


def _bytes_text(b: Span[UInt8, _]) -> String:
    var out = List[UInt8](capacity=len(b))
    for i in range(len(b)):
        out.append(b[i])
    return _from_bytes(out)


def _split_on(text: String, sep: UInt8) -> List[String]:
    """`text` cut at every `sep` byte (an empty text gives one empty part)."""
    var out = List[String]()
    var b = text.as_bytes()
    var s = 0
    for i in range(len(b)):
        if b[i] == sep:
            out.append(_bytes_text(b[s:i]))
            s = i + 1
    out.append(_bytes_text(b[s : len(b)]))
    return out^


def _trim_spaces(text: String) -> String:
    var b = text.as_bytes()
    var lo = 0
    var hi = len(b)
    while lo < hi and b[lo] == _SP:
        lo += 1
    while hi > lo and b[hi - 1] == _SP:
        hi -= 1
    return _bytes_text(b[lo:hi])


def _signed_names(text: String) -> Optional[List[String]]:
    """The names of SignedHeaders: each non-empty, with no upper-case
    letter (the canonical request has them lower case)."""
    var names = _split_on(text, _SEMI)
    for i in range(len(names)):
        var b = names[i].as_bytes()
        if len(b) == 0:
            return None
        for j in range(len(b)):
            if b[j] >= UInt8(0x41) and b[j] <= UInt8(0x5A):
                return None
    return names^


@fieldwise_init
struct _Scope(Movable):
    var key_id: String
    var date: String
    var region: String
    var service: String


def _scope(credential: String) -> Optional[_Scope]:
    """`<key id>/<date>/<region>/<service>/aws4_request`, each part
    non-empty."""
    var parts = _split_on(credential, _SLASH)
    if len(parts) != 5 or parts[4] != "aws4_request":
        return None
    for i in range(4):
        if parts[i].byte_length() == 0:
            return None
    return _Scope(parts[0], parts[1], parts[2], parts[3])


def _headers_named(headers: List[Header], name: String) -> List[String]:
    """The values of every header called `name` (lower case), in order."""
    var out = List[String]()
    for i in range(len(headers)):
        if _trim_collapse(_ascii_lower(headers[i].name)) == name:
            out.append(headers[i].value)
    return out^


def _decoded_query(query: String) -> List[Header]:
    """The query's parameters, percent-decoded, in order. A parameter with no
    `=` has an empty value; empty parameters are dropped."""
    var out = List[Header]()
    var b = query.as_bytes()
    var n = len(b)
    var i = 0
    while i <= n:
        var s = i
        while i < n and b[i] != _AMP:
            i += 1
        if i > s:
            var eq = s
            while eq < i and b[eq] != _EQ:
                eq += 1
            var key = List[UInt8]()
            _decode_into(key, b[s:eq])
            var val = List[UInt8]()
            if eq < i:
                _decode_into(val, b[eq + 1 : i])
            out.append(Header(_from_bytes(key), _from_bytes(val)))
        i += 1
    return out^


def _one(params: List[Header], name: String) raises AwsRefusal -> String:
    """The value of the query parameter `name`, which must be there once."""
    var found = 0
    var value = String("")
    for i in range(len(params)):
        if params[i].name == name:
            found += 1
            value = params[i].value
    if found != 1:
        raise _query_malformed()
    return value^


def _digits_value(text: String) -> Int:
    """The value of 1 to 9 decimal digits, or -1."""
    var b = text.as_bytes()
    if len(b) == 0 or len(b) > 9:
        return -1
    var v = 0
    for i in range(len(b)):
        if b[i] < UInt8(0x30) or b[i] > UInt8(0x39):
            return -1
        v = v * 10 + Int(b[i] - UInt8(0x30))
    return v


def _header_claim(
    text: String, headers: List[Header]
) raises AwsRefusal -> SigV4Claim:
    var prefix = String(SIGV4_ALGORITHM) + " "
    if not text.startswith(prefix):
        raise _header_malformed()
    var tb = text.as_bytes()
    var rest = _bytes_text(tb[prefix.byte_length() : len(tb)])
    var fields = _split_on(rest, _COMMA)
    var credential = Optional[String]()
    var signed = Optional[String]()
    var signature = Optional[String]()
    for i in range(len(fields)):
        var field = _trim_spaces(fields[i])
        var eq = field.find("=").or_else(-1)
        if eq < 1:
            raise _header_malformed()
        var name = _sub(field, 0, eq)
        var value = _sub(field, eq + 1, field.byte_length())
        if name == "Credential":
            if credential:
                raise _header_malformed()
            credential = value
        elif name == "SignedHeaders":
            if signed:
                raise _header_malformed()
            signed = value
        elif name == "Signature":
            if signature:
                raise _header_malformed()
            signature = value
    if not credential or not signed or not signature:
        raise _header_malformed()
    var scope = _scope(credential.value())
    if not scope:
        raise _header_malformed()
    var names = _signed_names(signed.value())
    if not names:
        raise _header_malformed()
    var dates = _headers_named(headers, String("x-amz-date"))
    if len(dates) != 1:
        raise _header_malformed()
    ref s = scope.value()
    return SigV4Claim(
        False,
        s.key_id,
        s.date,
        s.region,
        s.service,
        _trim_collapse(dates[0]),
        names.value().copy(),
        0,
        signature.value(),
    )


def _query_claim(params: List[Header]) raises AwsRefusal -> SigV4Claim:
    if _one(params, String("X-Amz-Algorithm")) != SIGV4_ALGORITHM:
        raise _query_malformed()
    var scope = _scope(_one(params, String("X-Amz-Credential")))
    if not scope:
        raise _query_malformed()
    var amz_date = _one(params, String("X-Amz-Date"))
    var expires = _digits_value(_one(params, String("X-Amz-Expires")))
    if expires < 0:
        raise _query_malformed()
    var names = _signed_names(_one(params, String("X-Amz-SignedHeaders")))
    if not names:
        raise _query_malformed()
    var signature = _one(params, String("X-Amz-Signature"))
    ref s = scope.value()
    return SigV4Claim(
        True,
        s.key_id,
        s.date,
        s.region,
        s.service,
        amz_date,
        names.value().copy(),
        expires,
        signature,
    )


def sigv4_claim(
    target: String, headers: List[Header]
) raises AwsRefusal -> SigV4Claim:
    """What the request with this target (path, then `?` and the query) and
    these headers claims of its signature: the key, the scope, the form.

    Refuses a request that is not signed (`AccessDenied`), one signed in both
    forms (`InvalidArgument`), and a claim that cannot be read
    (`AuthorizationHeaderMalformed` in the header form,
    `AuthorizationQueryParametersError` in the query form)."""
    var auths = _headers_named(headers, String("authorization"))
    var params = _decoded_query(_split_target(target)[1])
    var in_query = False
    for i in range(len(params)):
        if params[i].name == "X-Amz-Algorithm":
            in_query = True
    if len(auths) > 0 and in_query:
        raise AwsRefusal(
            String("InvalidArgument"),
            String(
                "Only one auth mechanism allowed: the X-Amz-Algorithm query"
                " parameter or the Authorization header."
            ),
        )
    if len(auths) > 1:
        raise _header_malformed()
    if len(auths) == 1:
        return _header_claim(_trim_collapse(auths[0]), headers)
    if in_query:
        return _query_claim(params)
    raise AwsRefusal(
        String("AccessDenied"),
        String(
            "Access Denied: requests must be signed with AWS Signature"
            " Version 4."
        ),
    )


# -----------------------------------------------------------------------------
# The check
# -----------------------------------------------------------------------------


def _num(b: Span[UInt8, _], at: Int, n: Int) -> Int:
    """The value of the `n` decimal digits at `at` (checked by the caller)."""
    var v = 0
    for i in range(at, at + n):
        v = v * 10 + Int(b[i] - UInt8(0x30))
    return v


def _amz_date_seconds(text: String) -> Int:
    """The Unix time of "YYYYMMDDTHHMMSSZ", or -1 when it is not one (a
    field out of range or a day that does not exist included)."""
    var b = text.as_bytes()
    if len(b) != 16 or b[8] != UInt8(0x54) or b[15] != UInt8(0x5A):
        return -1
    for i in range(15):
        if i != 8 and (b[i] < UInt8(0x30) or b[i] > UInt8(0x39)):
            return -1
    var y = _num(b, 0, 4)
    var mo = _num(b, 4, 2)
    var d = _num(b, 6, 2)
    var h = _num(b, 9, 2)
    var mi = _num(b, 11, 2)
    var s = _num(b, 13, 2)
    if mo < 1 or mo > 12 or d < 1 or d > 31 or h > 23 or mi > 59 or s > 59:
        return -1
    var days = days_from_civil(y, mo, d)
    var back = civil(days)
    if back[1] != mo or back[2] != d:
        return -1
    return days * 86400 + h * 3600 + mi * 60 + s


def _signature_bytes(text: String) -> Optional[Array[UInt8, 32]]:
    """The 32 bytes of 64 hex digits (either case), or none."""
    var b = text.as_bytes()
    if len(b) != 64:
        return None
    var out = Array[UInt8, 32](fill=0)
    for i in range(32):
        var hi = _hex_value(b[2 * i])
        var lo = _hex_value(b[2 * i + 1])
        if hi < 0 or lo < 0:
            return None
        out[i] = UInt8(hi * 16 + lo)
    return out^


def _contains(names: List[String], name: String) -> Bool:
    for i in range(len(names)):
        if names[i] == name:
            return True
    return False


def _signing_key(
    secret: String, date: String, region: String, service: String
) -> Array[UInt8, 32]:
    """The HMAC chain of sigv4.mojo's derive_signing_key, the intermediate
    keys zeroized."""
    var k_secret = String("AWS4") + secret
    var k_date = hmac_sha256(k_secret.as_bytes(), date.as_bytes())
    var k_region = hmac_sha256(Span[UInt8](k_date), region.as_bytes())
    var k_service = hmac_sha256(Span[UInt8](k_region), service.as_bytes())
    var k_signing = hmac_sha256(
        Span[UInt8](k_service), String("aws4_request").as_bytes()
    )
    zeroize_inline_array(k_date)
    zeroize_inline_array(k_region)
    zeroize_inline_array(k_service)
    return k_signing^


def _canonical_request(
    method: String,
    target: String,
    headers: List[Header],
    payload_hash: String,
    claim: SigV4Claim,
    ctx: SigV4VerifyContext,
) raises AwsRefusal -> String:
    """The canonical request of `claim`'s form: a presigned URL's query
    without X-Amz-Signature (nor X-Amz-Security-Token with
    `omit_session_token`); the headers `claim` signs, in its order. A signed
    header the request does not carry is refused as malformed."""
    var split = _split_target(target)
    var cr = method + "\n"
    cr += canonical_uri(split[0], ctx.normalize_path, ctx.uri_encode_path)
    cr += "\n"
    if claim.presigned:
        var all = _query_pairs(split[1])
        var kept = List[Header]()
        for i in range(len(all)):
            var name = all[i].name
            if name == "X-Amz-Signature":
                continue
            if ctx.omit_session_token and name == "X-Amz-Security-Token":
                continue
            kept.append(all[i])
        cr += _join_sorted_pairs(kept^)
    else:
        cr += canonical_query(split[1])
    cr += "\n"
    var signed = String()
    for i in range(len(claim.signed_headers)):
        ref name = claim.signed_headers[i]
        var values = _headers_named(headers, name)
        if len(values) == 0:
            raise _malformed(claim.presigned)
        cr += name
        cr += ":"
        for j in range(len(values)):
            if j > 0:
                cr += ","
            cr += _trim_collapse(values[j])
        cr += "\n"
        if i > 0:
            signed += ";"
        signed += name
    cr += "\n"
    cr += signed
    cr += "\n"
    cr += payload_hash
    return cr^


def _string_to_sign(
    amz_date: String, scope: String, canonical: String
) -> String:
    var sts = String(SIGV4_ALGORITHM)
    sts += "\n"
    sts += amz_date
    sts += "\n"
    sts += scope
    sts += "\n"
    sts += hex_lower_array_32(sha256(canonical.as_bytes()))
    return sts^


def sigv4_verify(
    claim: SigV4Claim,
    method: String,
    target: String,
    headers: List[Header],
    payload_hash: String,
    secret_access_key: String,
    ctx: SigV4VerifyContext,
) raises AwsRefusal -> SigV4Verified:
    """Checks the signature `claim` (from `sigv4_claim` of the same target and
    headers) puts on the request, signed with `secret_access_key`, the secret
    of `claim.access_key_id`.

    `payload_hash` is the last line of the canonical request: the hex SHA-256
    of the body the server holds, or what the request claims of it (S3: its
    x-amz-content-sha256 header; `UNSIGNED_PAYLOAD` for a presigned S3 URL).

    Refuses, in this order:
    - a scope of another region or service: `AuthorizationHeaderMalformed`
      (header form) or `AuthorizationQueryParametersError` (query form);
    - `host` not signed, or in the header form `x-amz-date` not signed, or a
      request carrying x-amz-content-sha256 that does not sign it:
      `AccessDenied`;
    - an X-Amz-Date that is not a time, or whose day is not the scope's:
      malformed, as above;
    - header form: X-Amz-Date more than SIGV4_MAX_SKEW_SECONDS from the clock;
      query form: more than that ahead of it: `RequestTimeTooSkewed`;
    - query form: X-Amz-Expires of 0 or over the context's
      `max_presign_expires_seconds` (and over MAX_PRESIGN_EXPIRES_SECONDS):
      `AuthorizationQueryParametersError`;
    - a signed header the request does not carry: malformed, as above;
    - a signature other than the one the secret gives:
      `SignatureDoesNotMatch`;
    - query form: the clock at or past X-Amz-Date + X-Amz-Expires:
      `AccessDenied` ("Request has expired").
    """
    var presigned = claim.presigned
    if claim.region != ctx.region or claim.service != ctx.service:
        raise _malformed(presigned)
    var host = String("host")
    if not _contains(claim.signed_headers, host):
        raise AwsRefusal(
            String("AccessDenied"), String("The host header must be signed.")
        )
    if not presigned:
        if not _contains(claim.signed_headers, String("x-amz-date")):
            raise AwsRefusal(
                String("AccessDenied"),
                String("The x-amz-date header must be signed."),
            )
        var claims_payload = (
            len(_headers_named(headers, String("x-amz-content-sha256"))) > 0
        )
        if claims_payload and not _contains(
            claim.signed_headers, String("x-amz-content-sha256")
        ):
            raise AwsRefusal(
                String("AccessDenied"),
                String("The x-amz-content-sha256 header must be signed."),
            )
    var sent = _amz_date_seconds(claim.amz_date)
    if sent < 0 or _sub(claim.amz_date, 0, 8) != claim.date:
        raise _malformed(presigned)
    var now = ctx.now_unix_seconds
    var ahead = sent - now > SIGV4_MAX_SKEW_SECONDS
    var behind = now - sent > SIGV4_MAX_SKEW_SECONDS
    if ahead or (behind and not presigned):
        raise AwsRefusal(
            String("RequestTimeTooSkewed"),
            String(
                "The time of the request is too far from the time of the"
                " server."
            ),
        )
    if presigned:
        var longest = min(
            ctx.max_presign_expires_seconds, Int(MAX_PRESIGN_EXPIRES_SECONDS)
        )
        if claim.expires_seconds < 1 or claim.expires_seconds > longest:
            raise AwsRefusal(
                String("AuthorizationQueryParametersError"),
                String(
                    "X-Amz-Expires is zero, or longer than this server"
                    " accepts."
                ),
            )
    var canonical = _canonical_request(
        method, target, headers, payload_hash, claim, ctx
    )
    var scope = claim.scope()
    var sts = _string_to_sign(claim.amz_date, scope, canonical)
    var key = _signing_key(
        secret_access_key, claim.date, claim.region, claim.service
    )
    var got = hmac_sha256(Span[UInt8](key), sts.as_bytes())
    var wanted = _signature_bytes(claim.signature)
    if not wanted or not constant_time_eq_32(got, wanted.value()):
        zeroize_inline_array(key)
        raise _mismatch()
    if presigned and now >= sent + claim.expires_seconds:
        zeroize_inline_array(key)
        raise AwsRefusal(String("AccessDenied"), String("Request has expired."))
    return SigV4Verified(
        claim.access_key_id,
        presigned,
        claim.amz_date,
        scope^,
        hex_lower_array_32(got),
        key^,
    )


# -----------------------------------------------------------------------------
# A verified request, and the chain of its chunk signatures
# -----------------------------------------------------------------------------


struct SigV4Verified(Movable, Deinitable):
    """A request whose signature `sigv4_verify` accepted.

    `access_key_id` signed it; `presigned` is its form. `amz_date`, `scope`
    and `signature` (lower case hex) are what its streamed body's chunks are
    signed from, with the signing key it holds and zeroizes when it goes:
    `chunk_chain()` gives that chain.
    """

    var access_key_id: String
    var presigned: Bool
    var amz_date: String
    var scope: String
    var signature: String
    var _key: Array[UInt8, 32]

    def __init__(
        out self,
        var access_key_id: String,
        presigned: Bool,
        var amz_date: String,
        var scope: String,
        var signature: String,
        var key: Array[UInt8, 32],
    ):
        self.access_key_id = access_key_id^
        self.presigned = presigned
        self.amz_date = amz_date^
        self.scope = scope^
        self.signature = signature^
        self._key = key^

    def chunk_chain(self) -> SigV4ChunkChain:
        """The chain of the chunk signatures of this request's body, seeded
        with its signature."""
        return SigV4ChunkChain(
            self._key.copy(), self.amz_date, self.scope, self.signature
        )

    def __deinit__(deinit self):
        zeroize_inline_array(self._key)


struct SigV4ChunkChain(Copyable, Movable, Deinitable):
    """The chain of signatures of a streamed body
    (`STREAMING-AWS4-HMAC-SHA256-PAYLOAD[-TRAILER]`).

    Each chunk is signed over
        AWS4-HMAC-SHA256-PAYLOAD \\n amz_date \\n scope \\n previous \\n
        hex(SHA-256 of nothing) \\n hex(SHA-256 of the chunk's data)
    and the trailer over
        AWS4-HMAC-SHA256-TRAILER \\n amz_date \\n scope \\n previous \\n
        hex(SHA-256 of the trailer's canonical lines)
    where `previous` is the signature before it, the request's own for the
    first. A checked signature becomes the one the next covers, so a chunk can
    be neither changed nor moved. The signing key is zeroized when the chain
    goes.
    """

    var _key: Array[UInt8, 32]
    var _amz_date: String
    var _scope: String
    var _previous: String

    def __init__(
        out self,
        var signing_key: Array[UInt8, 32],
        amz_date: String,
        scope: String,
        seed_signature: String,
    ):
        """A chain with this signing key (`derive_signing_key` of the
        request's scope), from the request's signature `seed_signature`
        (hex)."""
        self._key = signing_key^
        self._amz_date = amz_date
        self._scope = scope
        self._previous = _ascii_lower(seed_signature)

    def __init__(out self, *, copy: Self):
        self._key = copy._key.copy()
        self._amz_date = copy._amz_date
        self._scope = copy._scope
        self._previous = copy._previous

    def _check(mut self, text: String, signature: Array[UInt8, 32]) -> Bool:
        var got = hmac_sha256(Span[UInt8](self._key), text.as_bytes())
        if not constant_time_eq_32(got, signature):
            return False
        self._previous = hex_lower_array_32(got)
        return True

    def verify_chunk(
        mut self, data_sha256: Array[UInt8, 32], signature: Array[UInt8, 32]
    ) -> Bool:
        """Whether `signature` is the next chunk's, for a chunk whose data
        hashes to `data_sha256`. On True it is the one the next covers; on
        False the chain is unchanged."""
        var text = String("AWS4-HMAC-SHA256-PAYLOAD\n")
        text += self._amz_date
        text += "\n"
        text += self._scope
        text += "\n"
        text += self._previous
        text += "\n"
        text += EMPTY_PAYLOAD_SHA256
        text += "\n"
        text += hex_lower_array_32(data_sha256)
        return self._check(text, signature)

    def verify_trailer(
        mut self, canonical_trailer: String, signature: Array[UInt8, 32]
    ) -> Bool:
        """Whether `signature` is the trailer's, for the trailer whose
        canonical lines (`name:value\\n` each) are `canonical_trailer`."""
        var text = String("AWS4-HMAC-SHA256-TRAILER\n")
        text += self._amz_date
        text += "\n"
        text += self._scope
        text += "\n"
        text += self._previous
        text += "\n"
        text += hex_lower_array_32(sha256(canonical_trailer.as_bytes()))
        return self._check(text, signature)

    def __deinit__(deinit self):
        zeroize_inline_array(self._key)
