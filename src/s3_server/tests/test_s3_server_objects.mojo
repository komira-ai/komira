# What s3_server answers the object verbs, sent as an S3 client sends them
# (signed with aws_core's signer, on a connection of their own) to a
# `FakeS3`: GetObject and HeadObject with ranges and conditions, PutObject
# with its preconditions, DeleteObject, and CopyObject, each with the status,
# headers and body S3 answers, and the store holding what the answer says.

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import AwsCredential, Header, SigV4SigningContext, amz_date_from_unix, sigv4_sign_payload_hash
from crypto import hex_lower_array_32, sha256
from objectstore.path import Path
from s3_server import FakeS3, S3AccessKey, S3ServerConfig

# The runtime type the fake serves under: a test program picks it.
comptime _Fake = FakeS3[BlockingRuntime[NoopSink]]

comptime _KEY_ID = "AKIDEXAMPLE"
comptime _SECRET = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"
comptime _NOW = 1790000000


def _fake() raises -> _Fake:
    var keys = List[S3AccessKey]()
    keys.append(S3AccessKey(String(_KEY_ID), String(_SECRET)))
    return _Fake.start(S3ServerConfig(String("us-east-1"), String("b"), keys^, max_get_bytes=64), _NOW)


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


def test_a_put_object_is_answered_by_get_and_head() raises:
    var fake = _fake()
    var put = _send(fake, "PUT", "/b/k", body="hello")
    assert_equal(_status(put), "200 OK")
    var etag = _header(put, "etag")
    assert_true(etag.startswith('"'))
    var got = _send(fake, "GET", "/b/k")
    assert_equal(_status(got), "200 OK")
    assert_equal(_body(got), "hello")
    assert_equal(_header(got, "etag"), etag)
    assert_equal(_header(got, "content-length"), "5")
    assert_equal(_header(got, "content-type"), "application/octet-stream")
    assert_equal(_header(got, "accept-ranges"), "bytes")
    assert_equal(_header(got, "last-modified"), "<none>")
    var head = _send(fake, "HEAD", "/b/k")
    assert_equal(_status(head), "200 OK")
    assert_equal(_header(head, "content-length"), "5")
    assert_equal(_header(head, "etag"), etag)
    assert_equal(_body(head), "")
    var absent = _send(fake, "GET", "/b/absent")
    assert_equal(_status(absent), "404 Not Found")
    assert_equal(_code(absent), "NoSuchKey")
    var absent_head = _send(fake, "HEAD", "/b/absent")
    assert_equal(_status(absent_head), "404 Not Found")
    assert_equal(_body(absent_head), "")
    _ = fake^.stop()


def _range(fake: _Fake, method: String, spec: String) raises -> String:
    return _send(fake, method, "/b/digits", _h(String("Range"), spec))


def test_a_range_answers_its_window_and_a_window_past_the_end_is_416() raises:
    var fake = _fake()
    _ = _send(fake, "PUT", "/b/digits", body="0123456789")
    var r = _range(fake, "GET", "bytes=2-4")
    assert_equal(_status(r), "206 Partial Content")
    assert_equal(_body(r), "234")
    assert_equal(_header(r, "content-range"), "bytes 2-4/10")
    r = _range(fake, "GET", "bytes=7-")
    assert_equal(_body(r), "789")
    assert_equal(_header(r, "content-range"), "bytes 7-9/10")
    r = _range(fake, "GET", "bytes=-3")
    assert_equal(_body(r), "789")
    r = _range(fake, "GET", "bytes=-20")
    assert_equal(_body(r), "0123456789")
    assert_equal(_header(r, "content-range"), "bytes 0-9/10")
    r = _range(fake, "GET", "bytes=8-100")
    assert_equal(_body(r), "89")
    assert_equal(_header(r, "content-range"), "bytes 8-9/10")
    # Not one window: the whole object, as S3 answers.
    for spec in [String("bytes=5-2"), String("items=1-2"), String("bytes=1-2,4-5"), String("bytes=x-"), String("bytes=-x"), String("bytes=1-x"), String("bytes=")]:
        r = _range(fake, "GET", spec)
        assert_equal(_status(r), "200 OK")
        assert_equal(_body(r), "0123456789")
    for spec in [String("bytes=10-"), String("bytes=10-12"), String("bytes=-0")]:
        r = _range(fake, "GET", spec)
        assert_equal(_status(r), "416 Range Not Satisfiable")
        assert_equal(_code(r), "InvalidRange")
        assert_equal(_header(r, "content-range"), "bytes */10")
    r = _range(fake, "HEAD", "bytes=2-4")
    assert_equal(_status(r), "206 Partial Content")
    assert_equal(_header(r, "content-length"), "3")
    assert_equal(_header(r, "content-range"), "bytes 2-4/10")
    r = _range(fake, "HEAD", "bytes=20-")
    assert_equal(_status(r), "416 Range Not Satisfiable")
    assert_equal(_body(r), "")
    _ = _send(fake, "PUT", "/b/empty", body="")
    r = _send(fake, "GET", "/b/empty", _h(String("Range"), String("bytes=0-")))
    assert_equal(_status(r), "416 Range Not Satisfiable")
    assert_equal(_header(r, "content-range"), "bytes */0")
    r = _send(fake, "GET", "/b/empty", _h(String("Range"), String("bytes=-5")))
    assert_equal(_status(r), "416 Range Not Satisfiable")
    r = _send(fake, "GET", "/b/empty")
    assert_equal(_status(r), "200 OK")
    assert_equal(_header(r, "content-length"), "0")
    # A range on a missing key is the key's 404, not a 416.
    r = _send(fake, "GET", "/b/missing", _h(String("Range"), String("bytes=0-1")))
    assert_equal(_status(r) + " " + _code(r), "404 Not Found NoSuchKey")
    _ = fake^.stop()


def test_a_get_larger_than_max_get_bytes_is_not_implemented() raises:
    var fake = _fake()
    var big = String("")
    for _ in range(65):
        big += "x"
    _ = _send(fake, "PUT", "/b/big", body=big)
    var r = _send(fake, "GET", "/b/big")
    assert_equal(_status(r), "501 Not Implemented")
    assert_true("a GET of more than 64 bytes in one answer: ask for a range" in _body(r))
    r = _send(fake, "GET", "/b/big", _h(String("Range"), String("bytes=0-63")))
    assert_equal(_status(r), "206 Partial Content")
    assert_equal(_header(r, "content-length"), "64")
    _ = fake^.stop()


def test_read_conditions_answer_412_and_304() raises:
    var fake = _fake()
    var etag = _header(_send(fake, "PUT", "/b/k", body="v1"), "etag")
    assert_equal(_status(_send(fake, "GET", "/b/k", _h(String("If-Match"), etag))), "200 OK")
    assert_equal(_status(_send(fake, "GET", "/b/k", _h(String("If-Match"), String('"other", ') + etag))), "200 OK")
    assert_equal(_status(_send(fake, "GET", "/b/k", _h(String("If-Match"), String("*")))), "200 OK")
    var refused = _send(fake, "GET", "/b/k", _h(String("If-Match"), String('"other"')))
    assert_equal(_status(refused), "412 Precondition Failed")
    assert_equal(_code(refused), "PreconditionFailed")
    assert_equal(_status(_send(fake, "HEAD", "/b/k", _h(String("If-Match"), String('"other"')))), "412 Precondition Failed")
    var same = _send(fake, "GET", "/b/k", _h(String("If-None-Match"), String("W/") + etag))
    assert_equal(_status(same), "304 Not Modified")
    assert_equal(_header(same, "etag"), etag)
    assert_equal(_body(same), "")
    assert_equal(_status(_send(fake, "HEAD", "/b/k", _h(String("If-None-Match"), String("*")))), "304 Not Modified")
    assert_equal(_status(_send(fake, "GET", "/b/k", _h(String("If-None-Match"), String('"other"')))), "200 OK")
    assert_equal(_status(_send(fake, "GET", "/b/k", _h(String("If-None-Match"), String("unquoted")))), "200 OK")
    var timed = _send(fake, "GET", "/b/k", _h(String("If-Modified-Since"), String("Sat, 01 Jan 2028 00:00:00 GMT")))
    assert_equal(_status(timed), "501 Not Implemented")
    assert_equal(
        _status(_send(fake, "GET", "/b/k", _h(String("If-Unmodified-Since"), String("Sat, 01 Jan 2028 00:00:00 GMT")))),
        "501 Not Implemented",
    )
    _ = fake^.stop()


def test_write_preconditions_create_only_and_replace_one_version() raises:
    var fake = _fake()
    var star = _h(String("If-None-Match"), String("*"))
    var first = _send(fake, "PUT", "/b/k", star, "one")
    assert_equal(_status(first), "200 OK")
    var again = _send(fake, "PUT", "/b/k", star, "two")
    assert_equal(_status(again), "412 Precondition Failed")
    assert_equal(_code(again), "PreconditionFailed")
    var etag = _header(first, "etag")
    var stale = _send(fake, "PUT", "/b/k", _h(String("If-Match"), String('"999"')), "two")
    assert_equal(_status(stale), "412 Precondition Failed")
    assert_equal(_status(_send(fake, "PUT", "/b/k", _h(String("If-None-Match"), etag), "two")), "412 Precondition Failed")
    var replaced = _send(fake, "PUT", "/b/k", _h(String("If-Match"), etag), "two")
    assert_equal(_status(replaced), "200 OK")
    assert_true(_header(replaced, "etag") != etag)
    var both = List[Header]()
    both.append(Header(String("If-Match"), etag))
    both.append(Header(String("If-None-Match"), String("*")))
    var refused = _send(fake, "PUT", "/b/k", both, "three")
    assert_equal(_status(refused), "501 Not Implemented")
    assert_true("If-Match and If-None-Match on one write" in _body(refused))
    assert_equal(_body(_send(fake, "GET", "/b/k")), "two")
    _ = fake^.stop()


def test_delete_answers_204_and_if_match_deletes_one_version() raises:
    var fake = _fake()
    assert_equal(_status(_send(fake, "DELETE", "/b/absent")), "204 No Content")
    var etag = _header(_send(fake, "PUT", "/b/k", body="x"), "etag")
    var wrong = _send(fake, "DELETE", "/b/k", _h(String("If-Match"), String('"999"')))
    assert_equal(_status(wrong), "412 Precondition Failed")
    assert_equal(_status(_send(fake, "GET", "/b/k")), "200 OK")
    assert_equal(_status(_send(fake, "DELETE", "/b/k", _h(String("If-Match"), etag))), "204 No Content")
    assert_equal(_status(_send(fake, "GET", "/b/k")), "404 Not Found")
    _ = _send(fake, "PUT", "/b/k2", body="y")
    assert_equal(_status(_send(fake, "DELETE", "/b/k2")), "204 No Content")
    assert_equal(len(fake.store().list_with_delimiter(Path(String(""))).objects), 0)
    _ = fake^.stop()


def test_copy_object_copies_within_the_bucket() raises:
    var fake = _fake()
    var etag = _header(_send(fake, "PUT", "/b/src", body="payload"), "etag")
    var copied = _send(fake, "PUT", "/b/dst", _h(String("x-amz-copy-source"), String("/b/src")))
    assert_equal(_status(copied), "200 OK")
    assert_true("<CopyObjectResult" in _body(copied))
    assert_true("<ETag>" in _body(copied))
    assert_equal(_body(_send(fake, "GET", "/b/dst")), "payload")
    var cond = List[Header]()
    cond.append(Header(String("x-amz-copy-source"), String("b/src?versionId=null")))
    cond.append(Header(String("x-amz-copy-source-if-match"), etag))
    cond.append(Header(String("x-amz-metadata-directive"), String("COPY")))
    assert_equal(_status(_send(fake, "PUT", "/b/dst2", cond)), "200 OK")
    var stale = List[Header]()
    stale.append(Header(String("x-amz-copy-source"), String("/b/src")))
    stale.append(Header(String("x-amz-copy-source-if-match"), String('"999"')))
    assert_equal(_status(_send(fake, "PUT", "/b/dst3", stale)), "412 Precondition Failed")
    var encoded = _send(fake, "PUT", "/b/dst4", _h(String("x-amz-copy-source"), String("/b/s%72c")))
    assert_equal(_status(encoded), "200 OK")
    _ = fake^.stop()


def _copy_code(fake: _Fake, source: String, extra_name: String = "", extra_value: String = "") raises -> String:
    var h = List[Header]()
    h.append(Header(String("x-amz-copy-source"), source))
    if extra_name.byte_length() > 0:
        h.append(Header(extra_name, extra_value))
    var r = _send(fake, "PUT", "/b/dst", h)
    return _status(r) + " " + _code(r)


def test_copy_object_refusals() raises:
    var fake = _fake()
    _ = _send(fake, "PUT", "/b/src", body="payload")
    assert_equal(_copy_code(fake, "/other/src"), "404 Not Found NoSuchBucket")
    assert_equal(_copy_code(fake, "/b/absent"), "404 Not Found NoSuchKey")
    var itself = _send(fake, "PUT", "/b/src", _h(String("x-amz-copy-source"), String("/b/src")))
    assert_equal(_status(itself) + " " + _code(itself), "400 Bad Request InvalidRequest")
    assert_equal(_copy_code(fake, "/b/src?versionId=3"), "501 Not Implemented NotImplemented")
    assert_equal(_copy_code(fake, "/b/src?partNumber=1"), "400 Bad Request InvalidArgument")
    assert_equal(_copy_code(fake, "/b"), "400 Bad Request InvalidArgument")
    assert_equal(_copy_code(fake, "/b/"), "400 Bad Request InvalidArgument")
    assert_equal(_copy_code(fake, "//src"), "400 Bad Request InvalidArgument")
    assert_equal(_copy_code(fake, "/b/%zz"), "400 Bad Request InvalidURI")
    assert_equal(
        _copy_code(fake, "/b/src", "x-amz-copy-source-if-none-match", '"1"'), "501 Not Implemented NotImplemented"
    )
    assert_equal(
        _copy_code(fake, "/b/src", "x-amz-copy-source-if-modified-since", "Sat, 01 Jan 2028 00:00:00 GMT"),
        "501 Not Implemented NotImplemented",
    )
    assert_equal(
        _copy_code(fake, "/b/src", "x-amz-copy-source-if-unmodified-since", "Sat, 01 Jan 2028 00:00:00 GMT"),
        "501 Not Implemented NotImplemented",
    )
    assert_equal(_copy_code(fake, "/b/src", "x-amz-metadata-directive", "REPLACE"), "501 Not Implemented NotImplemented")
    assert_equal(_copy_code(fake, "/b/src", "If-Match", '"1"'), "501 Not Implemented NotImplemented")
    assert_equal(_copy_code(fake, "/b/src", "If-None-Match", "*"), "501 Not Implemented NotImplemented")
    assert_equal(_copy_code(fake, "/b/a%2F..%2Fsrc"), "400 Bad Request InvalidArgument")
    assert_false(_status(_send(fake, "GET", "/b/dst")) == "200 OK")
    _ = fake^.stop()


def main() raises:
    test_a_put_object_is_answered_by_get_and_head()
    test_a_range_answers_its_window_and_a_window_past_the_end_is_416()
    test_a_get_larger_than_max_get_bytes_is_not_implemented()
    test_read_conditions_answer_412_and_304()
    test_write_preconditions_create_only_and_replace_one_version()
    test_delete_answers_204_and_if_match_deletes_one_version()
    test_copy_object_copies_within_the_bucket()
    test_copy_object_refusals()
    print("test_s3_server_objects: OK")
