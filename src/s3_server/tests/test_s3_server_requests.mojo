# What s3_server answers before an operation runs, sent to a `FakeS3`: the
# signature (unsigned, an unknown key, a missing payload hash, a clock an
# hour off, a presigned URL), the target (path and virtual-host
# addressing, another bucket, the root, a key the store cannot hold), the
# query (a parameter it does not read) and the method; the request id
# every answer carries; and a refused body of the size the server drains.

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import (
    AwsCredential,
    Header,
    SigV4SigningContext,
    UNSIGNED_PAYLOAD,
    amz_date_from_unix,
    sigv4_presign,
    sigv4_sign_payload_hash,
)
from crypto import hex_lower_array_32, sha256
from s3_server import FakeS3, S3AccessKey, S3ServerConfig

# The runtime type the fake serves under: a test program picks it.
comptime _Fake = FakeS3[BlockingRuntime[NoopSink]]

comptime _KEY_ID = "AKIDEXAMPLE"
comptime _SECRET = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"
comptime _NOW = 1790000000


def _fake() raises -> _Fake:
    var keys = List[S3AccessKey]()
    keys.append(S3AccessKey(String(_KEY_ID), String(_SECRET)))
    var domains = List[String]()
    domains.append(String("s3.test"))
    domains.append(String("eu.s3.test"))
    return _Fake.start(S3ServerConfig(String("us-east-1"), String("b"), keys^, virtual_host_domains=domains^), _NOW)


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _ctx(key_id: String = _KEY_ID, now: Int = _NOW, payload_header: Bool = True) raises -> SigV4SigningContext:
    return SigV4SigningContext(
        AwsCredential(key_id, String(_SECRET), String("")),
        String("us-east-1"),
        String("s3"),
        amz_date_from_unix(now),
        sign_payload_header=payload_header,
        normalize_path=False,
        uri_encode_path=False,
    )


def _wire(method: String, target: String, headers: List[Header], added: List[Header], body: String) -> List[UInt8]:
    var wire = method + " " + target + " HTTP/1.1\r\n"
    for h in headers:
        wire += h.name + ": " + h.value + "\r\n"
    for h in added:
        wire += h.name + ": " + h.value + "\r\n"
    wire += "Content-Length: " + String(body.byte_length()) + "\r\n\r\n" + body
    return _bytes(wire)


def _send(
    fake: _Fake,
    method: String,
    target: String,
    host: String = "",
    body: String = "",
    key_id: String = _KEY_ID,
    now: Int = _NOW,
    payload_header: Bool = True,
) raises -> String:
    var headers = List[Header]()
    headers.append(Header(String("Host"), host if host.byte_length() > 0 else fake.endpoint().replace("http://", "")))
    var signed = sigv4_sign_payload_hash(
        method, target, headers, hex_lower_array_32(sha256(Span(body.as_bytes()))), _ctx(key_id, now, payload_header)
    )
    return String(unsafe_from_utf8=Span(fake.exchange(_wire(method, target, headers, signed.headers_to_add, body))))


def _status(answer: String) -> String:
    return String(answer[byte = 9 : answer.find("\r\n").or_else(-1)])


def _body(answer: String) -> String:
    return String(answer[byte = answer.find("\r\n\r\n").or_else(-1) + 4 :])


def _header(answer: String, name: String) -> String:
    var head = String(answer[byte = 0 : answer.find("\r\n\r\n").or_else(-1)])
    var at = head.find("\r\n" + name + ": ").or_else(-1)
    if at < 0:
        return String("<none>")
    var start = at + 4 + name.byte_length()
    var end = head.find("\r\n", start).or_else(-1)
    return String(head[byte = start : end if end >= 0 else head.byte_length()])


def _code(answer: String) -> String:
    var b = _body(answer)
    var at = b.find("<Code>").or_else(-1)
    if at < 0:
        return String("<none>")
    return String(b[byte = at + 6 : b.find("</Code>").or_else(-1)])


def _outcome(answer: String) -> String:
    return _status(answer) + " " + _code(answer)


def test_signature_refusals() raises:
    var fake = _fake()
    var unsigned = String("GET /b/k HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\n\r\n")
    var r = String(unsafe_from_utf8=Span(fake.exchange(_bytes(unsigned))))
    assert_equal(_outcome(r), "403 Forbidden AccessDenied")
    assert_equal(_header(r, "x-amz-request-id"), "0000000000000001")
    r = _send(fake, "GET", "/b/k", key_id="AKIDOTHER")
    assert_equal(_outcome(r), "403 Forbidden InvalidAccessKeyId")
    assert_true("<Message>The AWS Access Key Id you provided does not exist in our records.</Message>" in _body(r))
    assert_equal(_header(r, "x-amz-request-id"), "0000000000000002")
    r = _send(fake, "GET", "/b/k", payload_header=False)
    assert_equal(_outcome(r), "400 Bad Request InvalidRequest")
    assert_true("x-amz-content-sha256" in _body(r))
    r = _send(fake, "GET", "/b/k", now=_NOW + 3600)
    assert_equal(_outcome(r), "403 Forbidden RequestTimeTooSkewed")
    var head = _send(fake, "HEAD", "/b/k", key_id="AKIDOTHER")
    assert_equal(_status(head), "403 Forbidden")
    assert_equal(_body(head), "")
    assert_equal(_header(head, "x-amz-request-id"), "0000000000000005")
    assert_equal(fake^.stop(), 5)


def test_a_presigned_url_is_accepted_for_a_get_and_a_put() raises:
    var fake = _fake()
    var host = fake.endpoint().replace("http://", "")
    var headers = List[Header]()
    headers.append(Header(String("Host"), host))
    var put = sigv4_presign(String("PUT"), String("/b/pre"), headers, String(UNSIGNED_PAYLOAD), _ctx(), 600)
    var r = String(unsafe_from_utf8=Span(fake.exchange(_wire(String("PUT"), put.signed_target, headers, List[Header](), String("presigned")))))
    assert_equal(_status(r), "200 OK")
    var get = sigv4_presign(String("GET"), String("/b/pre"), headers, String(UNSIGNED_PAYLOAD), _ctx(), 600)
    r = String(unsafe_from_utf8=Span(fake.exchange(_wire(String("GET"), get.signed_target, headers, List[Header](), String("")))))
    assert_equal(_status(r), "200 OK")
    assert_equal(_body(r), "presigned")
    var late = sigv4_presign(String("GET"), String("/b/pre"), headers, String(UNSIGNED_PAYLOAD), _ctx(now=_NOW - 7200), 600)
    r = String(unsafe_from_utf8=Span(fake.exchange(_wire(String("GET"), late.signed_target, headers, List[Header](), String("")))))
    assert_equal(_status(r), "403 Forbidden")
    _ = fake^.stop()


def test_virtual_host_addressing_names_the_bucket_in_the_host() raises:
    var fake = _fake()
    assert_equal(_status(_send(fake, "PUT", "/k", host="b.s3.test", body="hosted")), "200 OK")
    assert_equal(_body(_send(fake, "GET", "/b/k")), "hosted")
    assert_equal(_body(_send(fake, "GET", "/k", host="B.S3.Test:9000")), "hosted")
    assert_equal(_body(_send(fake, "GET", "/k", host="b.eu.s3.test.")), "hosted")
    assert_equal(_body(_send(fake, "GET", "/b/k", host="s3.test")), "hosted")
    assert_equal(_body(_send(fake, "GET", "/b/k", host="[::1]:9000")), "hosted")
    assert_equal(_outcome(_send(fake, "GET", "/k", host="other.s3.test")), "404 Not Found NoSuchBucket")
    assert_equal(_status(_send(fake, "GET", "/?list-type=2", host="b.s3.test")), "200 OK")
    _ = fake^.stop()


def test_target_query_and_method_refusals() raises:
    var fake = _fake()
    var r = _send(fake, "GET", "/b/k?acl")
    assert_equal(_outcome(r), "501 Not Implemented NotImplemented")
    assert_true("<Message>This server does not implement the query parameter acl.</Message>" in _body(r))
    assert_true("<Resource>/b/k</Resource>" in _body(r))
    assert_equal(_status(_send(fake, "GET", "/b/k?x-id=GetObject")), "404 Not Found")
    r = _send(fake, "GET", "/")
    assert_equal(_outcome(r), "501 Not Implemented NotImplemented")
    assert_true("ListBuckets" in _body(r))
    assert_equal(_outcome(_send(fake, "GET", "/other/k")), "404 Not Found NoSuchBucket")
    assert_equal(_outcome(_send(fake, "GET", "/other")), "404 Not Found NoSuchBucket")
    assert_equal(_outcome(_send(fake, "PATCH", "/b/k")), "405 Method Not Allowed MethodNotAllowed")
    assert_equal(_outcome(_send(fake, "PUT", "/b")), "501 Not Implemented NotImplemented")
    assert_equal(_outcome(_send(fake, "PUT", "/b/")), "501 Not Implemented NotImplemented")
    r = _send(fake, "GET", "/b?uploads")
    assert_true("ListMultipartUploads" in _body(r))
    assert_equal(_status(_send(fake, "DELETE", "/b/k?delete")), "501 Not Implemented")
    assert_equal(_status(_send(fake, "GET", "/b/k?list-type=2")), "501 Not Implemented")
    assert_equal(_outcome(_send(fake, "GET", "/b/%zz")), "400 Bad Request InvalidURI")
    assert_equal(_outcome(_send(fake, "GET", "/b/%e")), "400 Bad Request InvalidURI")
    assert_equal(_outcome(_send(fake, "GET", "/b/%ff")), "400 Bad Request InvalidURI")
    assert_equal(_outcome(_send(fake, "GET", "/b/k?prefix=%zz")), "400 Bad Request InvalidURI")
    assert_equal(_outcome(_send(fake, "GET", "/b/a%01b")), "400 Bad Request InvalidArgument")
    assert_equal(_outcome(_send(fake, "GET", "/b/a%EF%BF%BEb")), "400 Bad Request InvalidArgument")
    assert_false("XML" in _body(_send(fake, "GET", "/b/tab%09ok")))
    assert_equal(_outcome(_send(fake, "GET", "/b/a//b")), "400 Bad Request InvalidArgument")
    assert_equal(_outcome(_send(fake, "GET", "/b/./b")), "400 Bad Request InvalidArgument")
    assert_equal(_outcome(_send(fake, "POST", "/b")), "501 Not Implemented NotImplemented")
    assert_equal(_outcome(_send(fake, "PUT", "/b/k?partNumber=1", body="part")), "404 Not Found NoSuchUpload")
    var long = String("/b/")
    for _ in range(1025):
        long += "k"
    assert_equal(_outcome(_send(fake, "GET", long)), "400 Bad Request KeyTooLongError")
    _ = fake^.stop()


def test_a_refused_body_of_the_drain_size_is_read_and_answered() raises:
    # s3_server reads and drops up to 1 MiB of a body it refuses unread, so
    # the client reads the answer rather than a reset. A body of exactly
    # that size is read to its end and the refusal arrives.
    var fake = _fake()
    var body = String("x")
    for _ in range(20):
        body += body.copy()
    assert_equal(body.byte_length(), 1 << 20)
    assert_equal(_outcome(_send(fake, "PUT", "/b/k", body=body, key_id="AKIDOTHER")), "403 Forbidden InvalidAccessKeyId")
    assert_equal(_status(_send(fake, "GET", "/b/k")), "404 Not Found")
    assert_equal(fake^.stop(), 2)


def main() raises:
    test_signature_refusals()
    test_a_presigned_url_is_accepted_for_a_get_and_a_put()
    test_a_refused_body_of_the_drain_size_is_read_and_answered()
    test_virtual_host_addressing_names_the_bucket_in_the_host()
    test_target_query_and_method_refusals()
    print("test_s3_server_requests: OK")
