# What s3_server answers when its store refuses a verb, through the
# FaultStore a `FakeS3` serves behind (`faults()`): a listing, a
# CreateMultipartUpload, a DeleteObject, and one key of a DeleteObjects,
# whose other keys are still deleted. The store's throttling is S3's 503
# SlowDown, and the fake answers the next request as before.

from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import (
    AwsCredential,
    Header,
    SigV4SigningContext,
    amz_date_from_unix,
    s3_checksum_crc32,
    sigv4_sign_payload_hash,
)
from crypto import hex_lower_array_32, sha256
from objectstore.path import Path
from objectstore.store_ops import STORE_OP_CREATE_UPLOAD, STORE_OP_DELETE, STORE_OP_LIST
from objectstore.types import StoreError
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


def _send(fake: _Fake, method: String, target: String, body: String = "", checksum: Bool = False) raises -> String:
    var headers = List[Header]()
    headers.append(Header(String("Host"), fake.endpoint().replace("http://", "")))
    if checksum:
        headers.append(Header(String("x-amz-checksum-crc32"), s3_checksum_crc32(Span(body.as_bytes()))))
    var ctx = SigV4SigningContext(
        AwsCredential(String(_KEY_ID), String(_SECRET), String("")),
        String("us-east-1"),
        String("s3"),
        amz_date_from_unix(_NOW),
        sign_payload_header=True,
        normalize_path=False,
        uri_encode_path=False,
    )
    var signed = sigv4_sign_payload_hash(method, target, headers, hex_lower_array_32(sha256(Span(body.as_bytes()))), ctx)
    var wire = method + " " + target + " HTTP/1.1\r\n"
    for h in headers:
        wire += h.name + ": " + h.value + "\r\n"
    for h in signed.headers_to_add:
        wire += h.name + ": " + h.value + "\r\n"
    wire += "Content-Length: " + String(body.byte_length()) + "\r\n\r\n" + body
    return String(unsafe_from_utf8=Span(fake.exchange(_bytes(wire))))


def _status(answer: String) -> String:
    return String(answer[byte = 9 : answer.find("\r\n").or_else(-1)])


def _body(answer: String) -> String:
    return String(answer[byte = answer.find("\r\n\r\n").or_else(-1) + 4 :])


def _outcome(answer: String) -> String:
    var b = _body(answer)
    var at = b.find("<Code>").or_else(-1)
    var code = String(b[byte = at + 6 : b.find("</Code>").or_else(-1)]) if at >= 0 else String("<none>")
    return _status(answer) + " " + code


def _slow() -> StoreError:
    return StoreError.throttled(String("FaultStore: throttled on purpose"))


def test_a_store_refusal_of_a_listing_an_upload_or_a_delete_is_s3s_error() raises:
    var fake = _fake()
    _ = fake.store().put(Path.parse("k"), _bytes("v"))
    var faults = fake.faults()
    faults.fail_next_with(STORE_OP_LIST, _slow())
    assert_equal(_outcome(_send(fake, "GET", "/b?list-type=2")), "503 Service Unavailable SlowDown")
    assert_true("<Key>k</Key>" in _body(_send(fake, "GET", "/b?list-type=2")))
    faults.fail_next_with(STORE_OP_CREATE_UPLOAD, _slow())
    assert_equal(_outcome(_send(fake, "POST", "/b/k?uploads")), "503 Service Unavailable SlowDown")
    faults.fail_next_with(STORE_OP_DELETE, _slow())
    assert_equal(_outcome(_send(fake, "DELETE", "/b/k")), "503 Service Unavailable SlowDown")
    assert_equal(len(fake.store().list_with_delimiter(Path(String(""))).objects), 1)
    assert_equal(_status(_send(fake, "DELETE", "/b/k")), "204 No Content")
    assert_equal(fake^.stop(), 5)


def test_a_store_refusal_of_one_key_of_a_delete_objects_is_that_keys_error() raises:
    var fake = _fake()
    _ = fake.store().put(Path.parse("a"), _bytes("1"))
    _ = fake.store().put(Path.parse("b"), _bytes("2"))
    fake.faults().fail_next_on(STORE_OP_DELETE, String("b"), _slow())
    var doc = String("<Delete><Object><Key>a</Key></Object><Object><Key>b</Key></Object></Delete>")
    var r = _send(fake, "POST", "/b?delete", doc, checksum=True)
    assert_equal(_status(r), "200 OK")
    assert_true("<Deleted><Key>a</Key></Deleted>" in _body(r))
    assert_true(
        "<Error><Key>b</Key><Code>SlowDown</Code><Message>Please reduce your request rate.</Message></Error>" in _body(r)
    )
    var held = fake.store().list_with_delimiter(Path(String(""))).objects.copy()
    assert_equal(len(held), 1)
    assert_equal(held[0].location, "b")
    _ = fake^.stop()


def main() raises:
    test_a_store_refusal_of_a_listing_an_upload_or_a_delete_is_s3s_error()
    test_a_store_refusal_of_one_key_of_a_delete_objects_is_that_keys_error()
    print("test_s3_server_faults: OK")
