# =============================================================================
# aws_core/tests/test_sigv4_verify.mojo
# =============================================================================
#
# The verifier against the official AWS SigV4 signing test suite: every
# case's signed request, as the suite writes it (header-signed-request.txt
# and query-signed-request.txt, not this package's signer), verifies at the
# case's own time with the case's credential.
#
# Then one changed byte is refused: for every case and both forms, each byte
# the signature covers is changed on its own (XOR 0x01, so a letter never
# becomes the same letter in another case and a byte never becomes white
# space it was not) and the request must be refused. The bytes are the
# method, the target (path and query), the names and values of the signed
# headers, the Authorization header (name and value) and the body. Left out,
# as not covered by any signature: the headers the signature does not name,
# and in a case with `omit_session_token` the X-Amz-Security-Token query
# value. Where the case normalizes the path, a changed path byte that leaves
# the normalized path as it was (a letter of a segment `..` removes, a `/`
# that becomes a `.` in `/./`) is the same request, and it must be accepted;
# every other changed path byte must be refused. Bytes past ASCII are left
# out so each changed target stays text.
#
# The server in this test knows one key, the case's: a request whose
# credential names another key id is refused before its signature is
# checked, as a server's key lookup refuses it.
#
# The suite is staged at aws_c_auth/ as for test_sigv4_test_suite, which
# checks it is whole; this test checks it holds _EXPECTED_CASES cases.
# =============================================================================

from std.os import listdir

from crypto import hex_lower_array_32, sha256

from aws_core import (
    AwsRefusal,
    Header,
    SigV4VerifyContext,
    amz_date_from_unix,
    canonical_uri,
    sigv4_claim,
    sigv4_verify,
)


comptime _ROOT = "aws_c_auth/tests/aws-signing-test-suite/v4/"
comptime _EXPECTED_CASES = 38

# Every case is signed at one time; this is it as a Unix time, and
# _load_case checks each case's timestamp is this one.
comptime _NOW = 1440938160


def _read_text(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _sorted(var xs: List[String]) -> List[String]:
    for i in range(1, len(xs)):
        var cur = xs[i]
        var j = i - 1
        while j >= 0 and xs[j] > cur:
            xs[j + 1] = xs[j]
            j -= 1
        xs[j + 1] = cur
    return xs^


def _text(b: Span[UInt8, _]) -> String:
    var out = List[UInt8](capacity=len(b))
    for i in range(len(b)):
        out.append(b[i])
    return String(unsafe_from_utf8=Span(out))


# -----------------------------------------------------------------------------
# context.json: flat keys, string / bool / integer values, no escapes
# -----------------------------------------------------------------------------


def _json_raw(text: String, key: String) -> Optional[String]:
    var at = text.find('"' + key + '"').or_else(-1)
    if at < 0:
        return None
    var b = text.as_bytes()
    var i = at + key.byte_length() + 2
    while i < len(b) and (b[i] == UInt8(0x20) or b[i] == UInt8(0x3A)):
        i += 1
    if i < len(b) and b[i] == UInt8(0x22):
        var j = i + 1
        while j < len(b) and b[j] != UInt8(0x22):
            j += 1
        return _text(b[i + 1 : j])
    var j = i
    while j < len(b) and b[j] != UInt8(0x2C) and b[j] != UInt8(0x0A) and b[j] != UInt8(0x7D):
        j += 1
    return _text(b[i:j])


def _json_str(text: String, key: String) raises -> String:
    var v = _json_raw(text, key)
    if not v:
        raise Error("context.json has no " + key)
    return v.value()


def _json_true(text: String, key: String, default: Bool) -> Bool:
    var v = _json_raw(text, key)
    if not v:
        return default
    return v.value() == "true"


@fieldwise_init
struct _Case(Movable):
    var key_id: String
    var secret: String
    var region: String
    var service: String
    var normalize: Bool
    var omit_session_token: Bool


def _load_case(text: String) raises -> _Case:
    var stamp = _json_str(text, "timestamp").replace("-", "").replace(":", "")
    if stamp != amz_date_from_unix(_NOW):
        raise Error("a case is signed at " + stamp + ", not at the suite's time")
    return _Case(
        _json_str(text, "access_key_id"),
        _json_str(text, "secret_access_key"),
        _json_str(text, "region"),
        _json_str(text, "service"),
        _json_true(text, "normalize", True),
        _json_true(text, "omit_session_token", False),
    )


# -----------------------------------------------------------------------------
# A request file
# -----------------------------------------------------------------------------


@fieldwise_init
struct _Request(Copyable, Movable):
    var method: String
    var target: String
    var headers: List[Header]
    var body: String


def _parse_request(text: String) raises -> _Request:
    var b = text.as_bytes()
    var head = text
    var body = String("")
    var sep = text.find("\n\n").or_else(-1)
    if sep >= 0:
        head = _text(b[0:sep])
        body = _text(b[sep + 2 : len(b)])
    var lines = head.split("\n")
    var first = String(lines[0])
    var sp = first.find(" ").or_else(-1)
    if sp < 0 or not first.endswith(" HTTP/1.1"):
        raise Error("bad request line: " + first)
    var fb = first.as_bytes()
    var headers = List[Header]()
    for i in range(1, len(lines)):
        var line = String(lines[i])
        if line.byte_length() == 0:
            continue
        if line.startswith(" ") or line.startswith("\t"):
            # obs-fold: a continuation line joins the value with SP.
            headers[len(headers) - 1].value += " " + line
            continue
        var colon = line.find(":").or_else(-1)
        if colon < 0:
            raise Error("bad header line: " + line)
        var lb = line.as_bytes()
        headers.append(Header(_text(lb[0:colon]), _text(lb[colon + 1 : len(lb)])))
    return _Request(_text(fb[0:sp]), _text(fb[sp + 1 : len(fb) - 9]), headers^, body^)


# -----------------------------------------------------------------------------
# The server of the test
# -----------------------------------------------------------------------------


def _verdict(c: _Case, r: _Request) -> Optional[AwsRefusal]:
    """None when the server accepts `r`, else its refusal."""
    var ctx = SigV4VerifyContext(
        c.region,
        c.service,
        _NOW,
        normalize_path=c.normalize,
        uri_encode_path=True,
        omit_session_token=c.omit_session_token,
    )
    var payload = hex_lower_array_32(sha256(r.body.as_bytes()))
    try:
        var claim = sigv4_claim(r.target, r.headers)
        if claim.access_key_id != c.key_id:
            raise AwsRefusal(String("InvalidAccessKeyId"), String("unknown key"))
        _ = sigv4_verify(claim, r.method, r.target, r.headers, payload, c.secret, ctx)
        return None
    except e:
        return AwsRefusal(e.code, e.message)


def _flip(s: String, at: Int) -> String:
    var b = s.as_bytes()
    var out = List[UInt8](capacity=len(b))
    for i in range(len(b)):
        out.append(b[i] ^ UInt8(0x01) if i == at else b[i])
    return String(unsafe_from_utf8=Span(out))


def _lower(s: String) -> String:
    return s.lower()


def _signed_names(r: _Request) -> List[String]:
    """The names the request's signature covers, from its own claim (none
    when it has no claim; the caller has seen it verify)."""
    try:
        var claim = sigv4_claim(r.target, r.headers)
        return claim.signed_headers.copy()
    except e:
        return List[String]()


@fieldwise_init
struct _Tally(Movable):
    var changed: Int
    var same: Int
    var failures: List[String]


def _expect_accepted(c: _Case, r: _Request, what: String, mut tally: _Tally):
    tally.same += 1
    var v = _verdict(c, r)
    if v:
        tally.failures.append(what + " names the same path and was refused: " + String(v.value()))


def _expect_refused(c: _Case, r: _Request, what: String, mut tally: _Tally):
    tally.changed += 1
    var v = _verdict(c, r)
    if not v:
        tally.failures.append(what + " was accepted")


def _is_ascii(c: UInt8) -> Bool:
    return c < UInt8(0x80)


def _flip_all(
    c: _Case, r: _Request, form: String, signed: List[String], mut tally: _Tally
):
    """Every byte the signature covers, changed on its own, is refused."""
    var tag = form + ": "
    # The method.
    for i in range(r.method.byte_length()):
        var m = r.copy()
        m.method = _flip(r.method, i)
        _expect_refused(c, m, tag + "method byte " + String(i), tally)
    # The target: the path, then the query.
    var tb = r.target.as_bytes()
    var q = r.target.find("?").or_else(-1)
    var path_end = q if q >= 0 else len(tb)
    var token_from = -1
    var token_to = -1
    if c.omit_session_token and q >= 0:
        var t = r.target.find("X-Amz-Security-Token=").or_else(-1)
        if t >= 0:
            token_from = t + 21
            token_to = token_from
            while token_to < len(tb) and tb[token_to] != UInt8(0x26):
                token_to += 1
    var path = _text(tb[0:path_end])
    var canonical_path = canonical_uri(path, c.normalize, True)
    for i in range(len(tb)):
        if not _is_ascii(tb[i]):
            continue
        if i >= token_from and i < token_to:
            continue
        var m = r.copy()
        m.target = _flip(r.target, i)
        var what = tag + "target byte " + String(i)
        if i < path_end and canonical_uri(_flip(path, i), c.normalize, True) == canonical_path:
            _expect_accepted(c, m, what, tally)
        else:
            _expect_refused(c, m, what, tally)
    # The headers the signature covers, and the Authorization header.
    for h in range(len(r.headers)):
        var name = _lower(r.headers[h].name)
        var covered = name == "authorization"
        for k in range(len(signed)):
            if signed[k] == name:
                covered = True
        if not covered:
            continue
        for i in range(r.headers[h].name.byte_length()):
            var m = r.copy()
            m.headers[h].name = _flip(r.headers[h].name, i)
            _expect_refused(c, m, tag + name + " name byte " + String(i), tally)
        var vb = r.headers[h].value.as_bytes()
        for i in range(len(vb)):
            if not _is_ascii(vb[i]):
                continue
            var m = r.copy()
            m.headers[h].value = _flip(r.headers[h].value, i)
            _expect_refused(c, m, tag + name + " value byte " + String(i), tally)
    # The body.
    for i in range(r.body.byte_length()):
        var m = r.copy()
        m.body = _flip(r.body, i)
        _expect_refused(c, m, tag + "body byte " + String(i), tally)


def _run_case(cname: String, mut tally: _Tally) raises:
    var dir = String(_ROOT) + cname + "/"
    var c = _load_case(_read_text(dir + "context.json"))
    var forms = List[String]()
    forms.append(String("header-signed-request.txt"))
    forms.append(String("query-signed-request.txt"))
    for f in range(len(forms)):
        var r = _parse_request(_read_text(dir + forms[f]))
        var v = _verdict(c, r)
        if v:
            tally.failures.append(cname + " " + forms[f] + " was refused: " + String(v.value()))
            continue
        var before = tally.changed
        var signed = _signed_names(r)
        _flip_all(c, r, cname + " " + forms[f], signed, tally)
        if tally.changed == before:
            tally.failures.append(cname + " " + forms[f] + ": no byte was changed")


def main() raises:
    var cases = List[String]()
    for name in listdir(_ROOT):
        cases.append(String(name))
    cases = _sorted(cases^)
    if len(cases) != _EXPECTED_CASES:
        raise Error("the suite has " + String(len(cases)) + " cases, expected " + String(_EXPECTED_CASES))
    var tally = _Tally(0, 0, List[String]())
    for i in range(len(cases)):
        _run_case(cases[i], tally)
    for i in range(len(tally.failures)):
        print("FAIL", tally.failures[i])
    if len(tally.failures) > 0:
        raise Error(String(len(tally.failures)) + " SigV4 verifier checks failed")
    print(
        "aws sigv4 verifier:",
        len(cases),
        "cases verify in both forms;",
        tally.changed,
        "requests with one changed byte, each refused;",
        tally.same,
        "with a changed byte naming the same normalized path, each accepted",
    )
    print("OK")
