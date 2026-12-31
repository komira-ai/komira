# What s3_server answers ListObjectsV2, sent as an S3 client sends it to a
# `FakeS3`: every key in key order, a prefix, a delimiter's common
# prefixes, pages of max-keys joined by continuation tokens (a common prefix
# is answered once across pages), start-after, url encoding of the names,
# and S3's refusals of a bad token, max-keys, encoding type or owner request.

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import AwsCredential, Header, SigV4SigningContext, amz_date_from_unix, sigv4_sign_payload_hash
from crypto import hex_lower_array_32, sha256
from encoding import hex_encode
from s3_server import FakeS3, S3AccessKey, S3ServerConfig

# The runtime type the fake serves under: a test program picks it.
comptime _Fake = FakeS3[BlockingRuntime[NoopSink]]

comptime _KEY_ID = "AKIDEXAMPLE"
comptime _SECRET = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"
comptime _NOW = 1790000000


def _fake() raises -> _Fake:
    var keys = List[S3AccessKey]()
    keys.append(S3AccessKey(String(_KEY_ID), String(_SECRET)))
    return _Fake.start(S3ServerConfig(String("us-east-1"), String("b"), keys^), _NOW)


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _send(
    fake: _Fake, method: String, target: String, extra: List[Header] = List[Header](), body: String = ""
) raises -> String:
    """`method target` with the headers `extra` and `body`, header-signed
    with the fake's key; the whole answer."""
    var headers = List[Header]()
    headers.append(Header(String("Host"), fake.endpoint().replace("http://", "")))
    for h in extra:
        headers.append(h.copy())
    var ctx = SigV4SigningContext(
        AwsCredential(String(_KEY_ID), String(_SECRET), String("")),
        String("us-east-1"),
        String("s3"),
        amz_date_from_unix(_NOW),
        sign_payload_header=True,
        normalize_path=False,
        uri_encode_path=False,
    )
    var payload = _bytes(body)
    var signed = sigv4_sign_payload_hash(method, target, headers, hex_lower_array_32(sha256(Span(payload))), ctx)
    var wire = method + " " + target + " HTTP/1.1\r\n"
    for h in headers:
        wire += h.name + ": " + h.value + "\r\n"
    for h in signed.headers_to_add:
        wire += h.name + ": " + h.value + "\r\n"
    wire += "Content-Length: " + String(payload.__len__()) + "\r\n\r\n" + body
    return String(unsafe_from_utf8=Span(fake.exchange(_bytes(wire))))


def _h(name: String, value: String) -> List[Header]:
    var out = List[Header]()
    out.append(Header(name, value))
    return out^


def _status(answer: String) -> String:
    return String(answer[byte = 9 : answer.find("\r\n").or_else(-1)])


def _body(answer: String) -> String:
    return String(answer[byte = answer.find("\r\n\r\n").or_else(-1) + 4 :])


def _header(answer: String, name: String) -> String:
    """The value of header `name` (lower case) of `answer`, or "<none>"."""
    var head = String(answer[byte = 0 : answer.find("\r\n\r\n").or_else(-1)])
    var at = head.find("\r\n" + name + ": ").or_else(-1)
    if at < 0:
        return String("<none>")
    var start = at + 4 + name.byte_length()
    var end = head.find("\r\n", start).or_else(-1)
    if end < 0:
        end = head.byte_length()
    return String(head[byte=start:end])


def _code(answer: String) -> String:
    var b = _body(answer)
    var at = b.find("<Code>").or_else(-1)
    if at < 0:
        return String("<none>")
    return String(b[byte = at + 6 : b.find("</Code>").or_else(-1)])
def _all(answer: String, name: String) -> List[String]:
    """The text of every element `name` of `answer`'s body, in order."""
    var out = List[String]()
    var b = _body(answer)
    var open = "<" + name + ">"
    var at = b.find(open).or_else(-1)
    while at >= 0:
        var start = at + open.byte_length()
        var end = b.find("</" + name + ">", start).or_else(-1)
        out.append(String(b[byte=start:end]))
        at = b.find(open, end).or_else(-1)
    return out^


def _one(answer: String, name: String) -> String:
    var all = _all(answer, name)
    return all[0] if len(all) > 0 else String("<none>")


def _keys(answer: String) -> String:
    """The listed keys, then the common prefixes, joined by spaces."""
    var out = String("")
    for k in _all(answer, "Key"):
        out += k + " "
    out += "|"
    var b = _body(answer)
    var at = b.find("<CommonPrefixes><Prefix>").or_else(-1)
    while at >= 0:
        var start = at + 24
        var end = b.find("</Prefix>", start).or_else(-1)
        out += " " + String(b[byte=start:end])
        at = b.find("<CommonPrefixes><Prefix>", end).or_else(-1)
    return out^


def _seeded() raises -> _Fake:
    var fake = _fake()
    for key in [String("a/1"), String("a/2"), String("b"), String("c/d/e"), String("sp%20ace")]:
        assert_equal(_status(_send(fake, "PUT", "/b/" + key, body="x")), "200 OK")
    return fake^


def _list(fake: _Fake, query: String) raises -> String:
    return _send(fake, "GET", "/b?list-type=2" + query)


def test_a_listing_answers_every_key_in_order() raises:
    var fake = _seeded()
    var r = _list(fake, "")
    assert_equal(_status(r), "200 OK")
    assert_equal(_header(r, "content-type"), "application/xml")
    assert_equal(_keys(r), "a/1 a/2 b c/d/e sp ace |")
    assert_equal(_one(r, "Name"), "b")
    assert_equal(_one(r, "KeyCount"), "5")
    assert_equal(_one(r, "MaxKeys"), "1000")
    assert_equal(_one(r, "IsTruncated"), "false")
    assert_equal(_one(r, "Size"), "1")
    assert_equal(_one(r, "StorageClass"), "STANDARD")
    assert_true(_one(r, "ETag").startswith("&quot;") or _one(r, "ETag").startswith('"'))
    assert_equal(_one(r, "NextContinuationToken"), "<none>")
    assert_equal(_one(r, "Delimiter"), "<none>")
    assert_equal(_keys(_list(fake, "&prefix=a/")), "a/1 a/2 |")
    assert_equal(_one(_list(fake, "&prefix=a/"), "Prefix"), "a/")
    assert_equal(_keys(_list(fake, "&prefix=zz")), "|")
    assert_equal(_keys(_list(fake, "&max-keys=5000&fetch-owner=false")), "a/1 a/2 b c/d/e sp ace |")
    assert_equal(_one(_list(fake, "&max-keys=5000"), "MaxKeys"), "1000")
    var none = _list(fake, "&max-keys=0")
    assert_equal(_keys(none), "|")
    assert_equal(_one(none, "KeyCount"), "0")
    assert_equal(_one(none, "IsTruncated"), "false")
    _ = fake^.stop()


def test_a_delimiter_folds_keys_into_common_prefixes() raises:
    var fake = _seeded()
    var r = _list(fake, "&delimiter=/")
    assert_equal(_keys(r), "b sp ace | a/ c/")
    assert_equal(_one(r, "KeyCount"), "4")
    assert_equal(_one(r, "Delimiter"), "/")
    assert_equal(_keys(_list(fake, "&delimiter=/&prefix=c/")), "| c/d/")
    assert_equal(_keys(_list(fake, "&delimiter=/&start-after=a/1")), "b sp ace | c/")
    assert_equal(_keys(_list(fake, "&start-after=a/1")), "a/2 b c/d/e sp ace |")
    var after = _list(fake, "&start-after=b")
    assert_equal(_keys(after), "c/d/e sp ace |")
    assert_equal(_one(after, "StartAfter"), "b")
    _ = fake^.stop()


def _walk(fake: _Fake, query: String) raises -> String:
    """Every page of a listing joined, each page's keys and prefixes then
    `;`."""
    var out = String("")
    var token = String("")
    for _ in range(20):
        var r = _list(fake, query + token)
        assert_equal(_status(r), "200 OK")
        out += _keys(r) + ";"
        var next = _one(r, "NextContinuationToken")
        if next == "<none>":
            assert_equal(_one(r, "IsTruncated"), "false")
            return out^
        assert_equal(_one(r, "IsTruncated"), "true")
        token = "&continuation-token=" + next
    raise Error("the listing did not end")


def test_pages_join_into_the_whole_listing() raises:
    var fake = _seeded()
    assert_equal(_walk(fake, "&max-keys=2"), "a/1 a/2 |;b c/d/e |;sp ace |;")
    assert_equal(_walk(fake, "&max-keys=1&delimiter=/"), "| a/;b |;| c/;sp ace |;")
    assert_equal(_walk(fake, "&max-keys=1&prefix=a/"), "a/1 |;a/2 |;")
    var first = _list(fake, "&max-keys=1")
    var token = _one(first, "NextContinuationToken")
    var second = _list(fake, "&max-keys=1&continuation-token=" + token)
    assert_equal(_one(second, "ContinuationToken"), token)
    _ = fake^.stop()


def test_url_encoding_encodes_the_names() raises:
    var fake = _seeded()
    var r = _list(fake, "&encoding-type=url&prefix=sp%20&delimiter=%3B&start-after=s%2Ap")
    assert_equal(_keys(r), "sp+ace |")
    assert_equal(_one(r, "Prefix"), "sp+")
    assert_equal(_one(r, "Delimiter"), "%3B")
    assert_equal(_one(r, "StartAfter"), "s*p")
    assert_equal(_one(r, "EncodingType"), "url")
    _ = fake^.stop()


def _hex(s: String) -> String:
    return hex_encode(Span(s.as_bytes()))


def test_listing_refusals() raises:
    var fake = _seeded()
    for q in [
        String("&continuation-token=zz"),
        String("&continuation-token=") + _hex("x"),
        String("&continuation-token=") + _hex(":x"),
        String("&continuation-token=") + _hex("0:"),
        String("&continuation-token=") + _hex("a:b"),
        String("&continuation-token=") + _hex("9:ab"),
        String("&continuation-token=") + _hex("1234567890:x"),
        String("&continuation-token=ff"),
        String("&continuation-token=313aff"),
        String("&continuation-token=313ac3a9"),
        String("&continuation-token=313a61ff"),
        String("&max-keys=-1"),
        String("&max-keys=abc"),
        String("&max-keys="),
        String("&max-keys=99999999999"),
        String("&max-keys=2147483648"),
        String("&encoding-type=xml"),
        String("&prefix=a//b"),
        String("&continuation-token=") + _hex("/:x"),
        String("&delimiter=%01"),
        String("&start-after=a%1Fb"),
    ]:
        var r = _list(fake, q)
        assert_equal(_status(r) + " " + _code(r), "400 Bad Request InvalidArgument")
    assert_equal(_status(_list(fake, "&max-keys=2147483647")), "200 OK")
    assert_equal(_status(_list(fake, "&fetch-owner=true")), "501 Not Implemented")
    assert_equal(_status(_send(fake, "GET", "/b")), "501 Not Implemented")
    assert_equal(_status(_send(fake, "GET", "/b?list-type=1")), "501 Not Implemented")
    _ = fake^.stop()


def main() raises:
    test_a_listing_answers_every_key_in_order()
    test_a_delimiter_folds_keys_into_common_prefixes()
    test_pages_join_into_the_whole_listing()
    test_url_encoding_encodes_the_names()
    test_listing_refusals()
    print("test_s3_server_listing: OK")
