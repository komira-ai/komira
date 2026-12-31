# What s3_server checks of a request body as it passes into the store, sent
# to a `FakeS3`: each x-amz-checksum-* algorithm right and wrong, a checksum
# that is not one, two of them, one it does not compute, Content-MD5, the
# signed payload hash, a missing Content-Length, a body cut short, plain or
# aws-chunked (no answer, nothing stored), an XML body over its cap; and
# aws-chunked bodies: AWS's documented signed example stored exactly, the
# same with one chunk signature changed refused, an unsigned body with a
# checksum trailer read across small pieces, and one with no last chunk. A
# body refused leaves nothing in the store. And an answer longer than the
# fake reads at once arrives whole.

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import (
    AWS_CHUNKED_SIGNED,
    AWS_CHUNKED_UNSIGNED_TRAILER,
    AwsCredential,
    Header,
    SigV4SigningContext,
    UNSIGNED_PAYLOAD,
    amz_date_from_unix,
    s3_checksum_crc32,
    sigv4_sign_payload_hash,
)
from crypto import Sha1, hex_lower_array_32, sha256
from encoding import base64_encode
from hashing import crc32c_append
from objectstore.path import Path
from s3_server import FakeS3, S3AccessKey, S3ServerConfig

# The runtime type the fake serves under: a test program picks it.
comptime _Fake = FakeS3[BlockingRuntime[NoopSink]]

comptime _KEY_ID = "AKIDEXAMPLE"
comptime _SECRET = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"
comptime _NOW = 1790000000


def _fake(piece_bytes: Int = 1 << 20) raises -> _Fake:
    var keys = List[S3AccessKey]()
    keys.append(S3AccessKey(String(_KEY_ID), String(_SECRET)))
    return _Fake.start(
        S3ServerConfig(String("us-east-1"), String("b"), keys^, piece_bytes=piece_bytes, max_xml_bytes=64), _NOW
    )


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _put(
    fake: _Fake,
    target: String,
    body: String,
    extra: List[Header] = List[Header](),
    payload: String = "",
    length: Bool = True,
    method: String = "PUT",
) raises -> String:
    """`body` sent to `target`, header-signed, with `extra` headers and the
    payload hash `payload` (the body's hex SHA-256 when empty)."""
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
    var hash = payload if payload.byte_length() > 0 else hex_lower_array_32(sha256(Span(body.as_bytes())))
    var signed = sigv4_sign_payload_hash(method, target, headers, hash, ctx)
    var wire = method + " " + target + " HTTP/1.1\r\n"
    for h in headers:
        wire += h.name + ": " + h.value + "\r\n"
    for h in signed.headers_to_add:
        wire += h.name + ": " + h.value + "\r\n"
    if length:
        wire += "Content-Length: " + String(body.byte_length()) + "\r\n"
    wire += "\r\n" + body
    return String(unsafe_from_utf8=Span(fake.exchange(_bytes(wire))))


def _h(name: String, value: String) -> List[Header]:
    var out = List[Header]()
    out.append(Header(name, value))
    return out^


def _status(answer: String) -> String:
    return String(answer[byte = 9 : answer.find("\r\n").or_else(-1)])


def _body(answer: String) -> String:
    return String(answer[byte = answer.find("\r\n\r\n").or_else(-1) + 4 :])


def _code(answer: String) -> String:
    var b = _body(answer)
    var at = b.find("<Code>").or_else(-1)
    if at < 0:
        return String("<none>")
    return String(b[byte = at + 6 : b.find("</Code>").or_else(-1)])


def _outcome(answer: String) -> String:
    return _status(answer) + " " + _code(answer)


def _stored(fake: _Fake) raises -> Int:
    return len(fake.store().list_with_delimiter(Path(String(""))).objects)


def _be32(v: UInt32) -> List[UInt8]:
    var out = List[UInt8]()
    out.append(UInt8((v >> 24) & 0xFF))
    out.append(UInt8((v >> 16) & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
    out.append(UInt8(v & 0xFF))
    return out^


def _crc32c(s: String) -> String:
    return base64_encode(Span(_be32(crc32c_append(UInt32(0), Span(s.as_bytes())))))


def _sha1(s: String) -> String:
    var h = Sha1()
    h.update(Span(s.as_bytes()))
    var d = List[UInt8](length=20, fill=UInt8(0))
    h.finalize_into(Span(d))
    return base64_encode(Span(d))


def _sha256(s: String) -> String:
    var d = sha256(Span(s.as_bytes()))
    var out = List[UInt8]()
    for i in range(32):
        out.append(d[i])
    return base64_encode(Span(out))


def _zeros(n: Int) -> String:
    return base64_encode(Span(List[UInt8](length=n, fill=UInt8(0))))


def test_each_checksum_algorithm_is_checked_against_the_data() raises:
    var fake = _fake()
    var data = String("checksummed body")
    assert_equal(_status(_put(fake, "/b/crc32", data, _h(String("x-amz-checksum-crc32"), s3_checksum_crc32(Span(data.as_bytes()))))), "200 OK")
    assert_equal(_status(_put(fake, "/b/crc32c", data, _h(String("x-amz-checksum-crc32c"), _crc32c(data)))), "200 OK")
    assert_equal(_status(_put(fake, "/b/sha1", data, _h(String("X-Amz-Checksum-SHA1"), _sha1(data)))), "200 OK")
    var both = _h(String("x-amz-checksum-sha256"), _sha256(data))
    both.append(Header(String("x-amz-checksum-algorithm"), String("SHA256")))
    both.append(Header(String("x-amz-checksum-type"), String("FULL_OBJECT")))
    assert_equal(_status(_put(fake, "/b/sha256", data, both)), "200 OK")
    assert_equal(_stored(fake), 4)
    var wrong = List[String]()
    wrong.append(String("x-amz-checksum-crc32"))
    wrong.append(String("x-amz-checksum-crc32c"))
    wrong.append(String("x-amz-checksum-sha1"))
    wrong.append(String("x-amz-checksum-sha256"))
    var sizes = List[Int]()
    sizes.append(4)
    sizes.append(4)
    sizes.append(20)
    sizes.append(32)
    for i in range(len(wrong)):
        var r = _put(fake, "/b/wrong", data, _h(wrong[i], _zeros(sizes[i])))
        assert_equal(_outcome(r), "400 Bad Request BadDigest")
        assert_true(("<Message>The " + wrong[i] + " you specified did not match the calculated checksum.</Message>") in _body(r))
    assert_equal(_stored(fake), 4)
    _ = fake^.stop()


def test_checksum_headers_that_cannot_be_checked_are_refused() raises:
    var fake = _fake()
    var data = String("x")
    assert_equal(_outcome(_put(fake, "/b/k", data, _h(String("x-amz-checksum-crc32"), String("!!!!")))), "400 Bad Request InvalidDigest")
    assert_equal(_outcome(_put(fake, "/b/k", data, _h(String("x-amz-checksum-crc32"), _zeros(3)))), "400 Bad Request InvalidDigest")
    var two = _h(String("x-amz-checksum-crc32"), s3_checksum_crc32(Span(data.as_bytes())))
    two.append(Header(String("x-amz-checksum-crc32c"), _crc32c(data)))
    assert_equal(_outcome(_put(fake, "/b/k", data, two)), "400 Bad Request InvalidRequest")
    var nvme = _put(fake, "/b/k", data, _h(String("x-amz-checksum-crc64nvme"), _zeros(8)))
    assert_equal(_outcome(nvme), "501 Not Implemented NotImplemented")
    assert_true("x-amz-checksum-crc64nvme" in _body(nvme))
    var md5 = _put(fake, "/b/k", data, _h(String("Content-MD5"), _zeros(16)))
    assert_equal(_outcome(md5), "501 Not Implemented NotImplemented")
    assert_true("Content-MD5" in _body(md5))
    assert_equal(_stored(fake), 0)
    _ = fake^.stop()


def test_the_signed_payload_hash_is_checked_against_the_body() raises:
    var fake = _fake()
    var other = hex_lower_array_32(sha256(Span(String("another body").as_bytes())))
    var r = _put(fake, "/b/k", "this body", payload=other)
    assert_equal(_outcome(r), "400 Bad Request XAmzContentSHA256Mismatch")
    assert_equal(_outcome(_put(fake, "/b/k", "this body", payload="abc")), "400 Bad Request InvalidArgument")
    assert_equal(_outcome(_put(fake, "/b/k", "this body", payload="abcd")), "400 Bad Request InvalidArgument")
    assert_equal(_outcome(_put(fake, "/b/k", "this body", payload=other.upper().replace("A", "G"))), "400 Bad Request InvalidArgument")
    assert_equal(_status(_put(fake, "/b/upper", "this body", payload=hex_lower_array_32(sha256(Span(String("this body").as_bytes()))).upper())), "200 OK")
    assert_equal(_status(_put(fake, "/b/unsigned", "this body", payload=UNSIGNED_PAYLOAD)), "200 OK")
    assert_equal(_stored(fake), 2)
    var none = _put(fake, "/b/k", "", length=False)
    assert_equal(_outcome(none), "411 Length Required MissingContentLength")
    var chunked = _put(fake, "/b?delete", "<Delete/>", payload=String(AWS_CHUNKED_SIGNED), method="POST")
    assert_equal(_outcome(chunked), "501 Not Implemented NotImplemented")
    var big = _put(fake, "/b?delete", "<Delete><Object><Key>a-long-key-name-for-the-cap</Key></Object></Delete>", _h(String("x-amz-checksum-crc32"), _zeros(4)), method="POST")
    assert_equal(_outcome(big), "400 Bad Request EntityTooLarge")
    _ = fake^.stop()


def test_a_body_cut_short_stores_nothing_and_gets_no_answer() raises:
    var fake = _fake()
    var headers = List[Header]()
    headers.append(Header(String("Host"), fake.endpoint().replace("http://", "")))
    var ctx = SigV4SigningContext(
        AwsCredential(String(_KEY_ID), String(_SECRET), String("")),
        String("us-east-1"),
        String("s3"),
        amz_date_from_unix(_NOW),
        sign_payload_header=True,
        normalize_path=False,
        uri_encode_path=False,
    )
    var signed = sigv4_sign_payload_hash(String("PUT"), String("/b/short"), headers, String(UNSIGNED_PAYLOAD), ctx)
    var wire = String("PUT /b/short HTTP/1.1\r\n")
    for h in headers:
        wire += h.name + ": " + h.value + "\r\n"
    for h in signed.headers_to_add:
        wire += h.name + ": " + h.value + "\r\n"
    # The same head for a plain body and an aws-chunked one.
    var plain = wire + "Content-Length: 10\r\n\r\nhalf"
    # The client closes after 4 of 10 bytes: the store's write is refused
    # (IncompleteBody) and http_server drops the connection, answering
    # nothing. The GET after it is answered: the key is not there.
    fake.send_and_close(_bytes(plain))
    assert_equal(_status(_put(fake, "/b/short", "", method="GET")), "404 Not Found")
    var framed = headers.copy()
    framed.append(Header(String("Content-Encoding"), String("aws-chunked")))
    framed.append(Header(String("x-amz-decoded-content-length"), String("11")))
    framed.append(Header(String("x-amz-trailer"), String("x-amz-checksum-crc32")))
    var chunked_signed = sigv4_sign_payload_hash(
        String("PUT"), String("/b/short"), framed, String(AWS_CHUNKED_UNSIGNED_TRAILER), ctx
    )
    var chunked = String("PUT /b/short HTTP/1.1\r\n")
    for h in framed:
        chunked += h.name + ": " + h.value + "\r\n"
    for h in chunked_signed.headers_to_add:
        chunked += h.name + ": " + h.value + "\r\n"
    # The client closes 8 bytes into an aws-chunked body of 40.
    chunked += "Content-Length: 40\r\n\r\n5\r\nhel"
    fake.send_and_close(_bytes(chunked))
    assert_equal(_status(_put(fake, "/b/short", "", method="GET")), "404 Not Found")
    assert_equal(_stored(fake), 0)
    assert_equal(fake^.stop(), 4)


# AWS's documented aws-chunked PUT (the SigV4 streaming example): its key,
# time, seed signature and chunk signatures, 65536 then 1024 bytes of `a`.
comptime _DOC_KEY = "AKIAIOSFODNN7EXAMPLE"
comptime _DOC_SECRET = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
comptime _DOC_NOW = 1369353600
comptime _DOC_SEED = "4f232c4386841ef735655705268965c44a0e4690baa4adea153f7db9fa80a0a9"
comptime _DOC_SIG1 = "ad80c730a21e5b8d04586a2213dd63b9a0e99e0e2307b0ade35a65485a288648"
comptime _DOC_SIG2 = "0055627c9e194cb4542bae2aa5492e3c1575bbb81b612b7d234b86a503ef5497"
comptime _DOC_SIG3 = "b6c6ea8a5354eaf15b3cb7646744f4275b71ea724fed81ceb9323e279d449df9"


def _doc_fake() raises -> _Fake:
    var keys = List[S3AccessKey]()
    keys.append(S3AccessKey(String(_DOC_KEY), String(_DOC_SECRET)))
    return _Fake.start(S3ServerConfig(String("us-east-1"), String("examplebucket"), keys^, piece_bytes=4096), _DOC_NOW)


def _doc_request(sig2: String) raises -> List[UInt8]:
    var date = amz_date_from_unix(_DOC_NOW)
    var scope = String(date[byte=0:8]) + "/us-east-1/s3/aws4_request"
    var head = (
        String("PUT /examplebucket/chunkObject.txt HTTP/1.1\r\n")
        + "Host: s3.amazonaws.com\r\n"
        + "x-amz-date: " + date + "\r\n"
        + "x-amz-storage-class: REDUCED_REDUNDANCY\r\n"
        + "Authorization: AWS4-HMAC-SHA256 Credential=" + String(_DOC_KEY) + "/" + scope
        + ",SignedHeaders=content-encoding;content-length;host;x-amz-content-sha256;x-amz-date;"
        + "x-amz-decoded-content-length;x-amz-storage-class,Signature=" + String(_DOC_SEED) + "\r\n"
        + "x-amz-content-sha256: " + String(AWS_CHUNKED_SIGNED) + "\r\n"
        + "Content-Encoding: aws-chunked\r\n"
        + "x-amz-decoded-content-length: 66560\r\n"
        + "Content-Length: 66824\r\n\r\n"
    )
    var w = _bytes(head)
    w.extend(Span(String("10000;chunk-signature=" + String(_DOC_SIG1) + "\r\n").as_bytes()))
    for _ in range(65536):
        w.append(UInt8(0x61))
    w.extend(Span(String("\r\n400;chunk-signature=" + sig2 + "\r\n").as_bytes()))
    for _ in range(1024):
        w.append(UInt8(0x61))
    w.extend(Span(String("\r\n0;chunk-signature=" + String(_DOC_SIG3) + "\r\n\r\n").as_bytes()))
    return w^


def test_the_documented_aws_chunked_put_is_stored_exactly() raises:
    var fake = _doc_fake()
    var r = String(unsafe_from_utf8=Span(fake.exchange(_doc_request(String(_DOC_SIG2)))))
    assert_equal(_status(r), "200 OK")
    var meta = fake.store().head(Path.parse("chunkObject.txt"))
    assert_equal(meta.size, Int64(66560))
    _ = fake^.stop()


def test_a_changed_chunk_signature_is_refused_and_nothing_is_stored() raises:
    var fake = _doc_fake()
    var changed = String(_DOC_SIG2)
    changed = String(changed[byte=0:63]) + ("0" if not changed.endswith("0") else "1")
    var r = String(unsafe_from_utf8=Span(fake.exchange(_doc_request(changed))))
    assert_equal(_outcome(r), "403 Forbidden SignatureDoesNotMatch")
    assert_equal(_stored(fake), 0)
    _ = fake^.stop()


def _trailer_put(fake: _Fake, key: String, trailer_name: String, trailer_value: String, declared: String = "") raises -> String:
    var body = String("5\r\nhello\r\n6\r\n world\r\n0\r\n") + trailer_name + ":" + trailer_value + "\r\n\r\n"
    var h = List[Header]()
    h.append(Header(String("Content-Encoding"), String("aws-chunked")))
    h.append(Header(String("x-amz-decoded-content-length"), String("11")))
    h.append(Header(String("x-amz-trailer"), declared if declared.byte_length() > 0 else trailer_name))
    return _put(fake, "/b/" + key, body, h, payload=String(AWS_CHUNKED_UNSIGNED_TRAILER))


def test_an_unsigned_body_with_a_checksum_trailer_is_checked() raises:
    var fake = _fake(piece_bytes=7)
    var crc = s3_checksum_crc32(Span(String("hello world").as_bytes()))
    assert_equal(_status(_trailer_put(fake, "ok", "x-amz-checksum-crc32", crc)), "200 OK")
    assert_equal(String(unsafe_from_utf8=Span(fake.store().get(Path.parse("ok")))), "hello world")
    assert_equal(_outcome(_trailer_put(fake, "bad", "x-amz-checksum-crc32", _zeros(4))), "400 Bad Request BadDigest")
    assert_equal(_outcome(_trailer_put(fake, "bad", "x-amz-checksum-crc32", "!!!!")), "400 Bad Request InvalidDigest")
    assert_equal(_outcome(_trailer_put(fake, "bad", "x-amz-checksum-crc64nvme", _zeros(8))), "501 Not Implemented NotImplemented")
    assert_equal(_outcome(_trailer_put(fake, "bad", "x-amz-checksum-crc32", crc, "x-amz-meta-x")), "400 Bad Request InvalidRequest")
    var cut = String("5\r\nhello\r\n0\r\n\r\n")
    var h = List[Header]()
    h.append(Header(String("Content-Encoding"), String("aws-chunked")))
    h.append(Header(String("x-amz-decoded-content-length"), String("11")))
    h.append(Header(String("x-amz-trailer"), String("x-amz-checksum-crc32")))
    assert_equal(_status(_put(fake, "/b/bad", cut, h, payload=String(AWS_CHUNKED_UNSIGNED_TRAILER))), "400 Bad Request")
    # Every byte the head promised, but no last chunk.
    var unended = String("5\r\nhello\r\n6\r\n world\r\n")
    assert_equal(_outcome(_put(fake, "/b/bad", unended, h, payload=String(AWS_CHUNKED_UNSIGNED_TRAILER))), "400 Bad Request IncompleteBody")
    var nolen = List[Header]()
    nolen.append(Header(String("Content-Encoding"), String("aws-chunked")))
    assert_equal(_outcome(_put(fake, "/b/bad", cut, nolen, payload=String(AWS_CHUNKED_UNSIGNED_TRAILER))), "411 Length Required MissingContentLength")
    assert_equal(_outcome(_put(fake, "/b/bad", cut, payload="STREAMING-OTHER")), "501 Not Implemented NotImplemented")
    assert_equal(_stored(fake), 1)
    _ = fake^.stop()


def test_an_answer_longer_than_one_read_arrives_whole() raises:
    var fake = _fake()
    var data = List[UInt8](length=5000, fill=UInt8(0x62))
    _ = fake.store().put(Path.parse("long"), data^)
    var r = _put(fake, "/b/long", "", method="GET")
    assert_equal(_status(r), "200 OK")
    assert_equal(_body(r).byte_length(), 5000)
    _ = fake^.stop()


def main() raises:
    test_each_checksum_algorithm_is_checked_against_the_data()
    test_checksum_headers_that_cannot_be_checked_are_refused()
    test_the_signed_payload_hash_is_checked_against_the_body()
    test_a_body_cut_short_stores_nothing_and_gets_no_answer()
    test_the_documented_aws_chunked_put_is_stored_exactly()
    test_a_changed_chunk_signature_is_refused_and_nothing_is_stored()
    test_an_unsigned_body_with_a_checksum_trailer_is_checked()
    test_an_answer_longer_than_one_read_arrives_whole()
    print("test_s3_server_bodies: OK")
