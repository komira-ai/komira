# The fake holds a body to its checksum as S3 does (fake_s3.mojo's module
# header): a PutObject or UploadPart whose `x-amz-checksum-crc32` is not its
# body's is answered 400 BadDigest and stores nothing, one with no checksum
# is taken, another algorithm's is 501 NotImplemented, and an upload created
# with CRC32 takes only parts that carry theirs and a completion that lists
# each one. Each request is written to the fake as raw HTTP/1.1 and its
# answer compared whole. The CRC-32 values are zlib's.
from std.testing import assert_equal

from komira_test_fake_s3 import FakeS3Connector, fake_s3_error_response
from komira_test_fake_s3.checksums import crc32_base64
from komira_test_fake_s3.fake_s3 import _serve


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _text(b: List[UInt8]) -> String:
    return String(unsafe_from_utf8=Span(b))


def _send(mut fake: FakeS3Connector, method: String, target: String, headers: String, body: String) raises -> String:
    """The fake's whole answer to one request, as text."""
    var request = (
        method + " " + target + " HTTP/1.1\r\nHost: fake\r\n" + headers
        + "Content-Length: " + String(body.byte_length()) + "\r\n\r\n" + body
    )
    ref st = fake._state[]
    return _text(_serve(st, _bytes(request)))


def _ok(etag: String) -> String:
    return String("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\nETag: ") + etag + "\r\n\r\n"


def _refused(status: Int, reason: String, code: String) -> String:
    return _text(fake_s3_error_response(status, reason, code))


def _body_of(mut fake: FakeS3Connector, key: String) raises -> String:
    """The body of a GET of `key` in bucket `lake`, or its status line."""
    var answer = _send(fake, "GET", "/lake/" + key, "", "")
    var end = answer.find("\r\n\r\n")
    if not answer.startswith("HTTP/1.1 200 "):
        return String(answer[byte=0 : answer.find("\r\n")])
    return String(answer[byte = end + 4 : answer.byte_length()])


def _completion(*parts: String) -> String:
    """A CompleteMultipartUpload document of upload 0: `parts` are each
    part's `<ChecksumCRC32>`, "" to list none, numbered from 1."""
    var doc = String("<CompleteMultipartUpload>")
    for i in range(len(parts)):
        doc += String("<Part><ETag>\"p-0-") + String(i + 1) + "\"</ETag><PartNumber>" + String(i + 1) + "</PartNumber>"
        if parts[i].byte_length() > 0:
            doc += "<ChecksumCRC32>" + parts[i] + "</ChecksumCRC32>"
        doc += "</Part>"
    return doc + "</CompleteMultipartUpload>"


comptime _CREATED = (
    "HTTP/1.1 200 OK\r\nContent-Length: 88\r\nConnection: close\r\nContent-Type: application/xml\r\n\r\n"
    + "<InitiateMultipartUploadResult><UploadId>up-0</UploadId></InitiateMultipartUploadResult>"
)


def test_the_crc32_is_zlibs_base64_big_endian() raises:
    assert_equal(crc32_base64(Span(_bytes(""))), "AAAAAA==")
    assert_equal(crc32_base64(Span(_bytes("123456789"))), "y/Q5Jg==")
    assert_equal(crc32_base64(Span(_bytes("hello"))), "NhCmhg==")
    assert_equal(crc32_base64(Span(_bytes("The quick brown fox jumps over the lazy dog"))), "QU+jOQ==")


def test_a_put_object_is_held_to_its_crc32() raises:
    var fake = FakeS3Connector()
    assert_equal(
        _send(fake, "PUT", "/lake/bad", "x-amz-checksum-crc32: AAAAAA==\r\n", "hello"),
        _refused(400, "Bad Request", "BadDigest"),
    )
    assert_equal(_body_of(fake, "bad"), "HTTP/1.1 404 Not Found", "a refused body was stored")
    assert_equal(
        _send(fake, "PUT", "/lake/good", "X-Amz-Checksum-CRC32: NhCmhg==\r\n", "hello"), _ok('"etag-1"')
    )
    assert_equal(_body_of(fake, "good"), "hello")
    assert_equal(_send(fake, "PUT", "/lake/none", "", "hello"), _ok('"etag-2"'))
    assert_equal(_body_of(fake, "none"), "hello")
    assert_equal(
        _send(fake, "PUT", "/lake/empty", "x-amz-checksum-crc32: NhCmhg==\r\n", ""),
        _refused(400, "Bad Request", "BadDigest"),
        "the checksum of another body was taken for an empty one",
    )
    assert_equal(_send(fake, "PUT", "/lake/empty", "x-amz-checksum-crc32: AAAAAA==\r\n", ""), _ok('"etag-3"'))


def test_another_algorithm_is_not_implemented_and_the_upload_headers_are_not_checksums() raises:
    var fake = FakeS3Connector()
    assert_equal(
        _send(fake, "PUT", "/lake/sha", "x-amz-checksum-sha256: LPJNul+wow4m6DsqxbninhsWHlwfp0JecwQzYpOLmCQ=\r\n", "hello"),
        _refused(501, "Not Implemented", "NotImplemented"),
    )
    assert_equal(_body_of(fake, "sha"), "HTTP/1.1 404 Not Found", "a refused body was stored")
    assert_equal(
        _send(
            fake,
            "PUT",
            "/lake/typed",
            "x-amz-checksum-algorithm: CRC32\r\nx-amz-checksum-type: COMPOSITE\r\n",
            "hello",
        ),
        _ok('"etag-1"'),
    )
    assert_equal(
        _send(fake, "POST", "/lake/up?uploads", "x-amz-checksum-algorithm: SHA256\r\n", ""),
        _refused(501, "Not Implemented", "NotImplemented"),
    )


def test_a_part_of_an_upload_made_with_no_algorithm_is_held_to_any_crc32_it_carries() raises:
    var fake = FakeS3Connector()
    assert_equal(_send(fake, "POST", "/lake/up?uploads", "", ""), _CREATED)
    assert_equal(
        _send(fake, "PUT", "/lake/up?partNumber=1&uploadId=up-0", "x-amz-checksum-crc32: 4LIfJw==\r\n", "part one"),
        _refused(400, "Bad Request", "BadDigest"),
    )
    assert_equal(
        _send(fake, "PUT", "/lake/up?partNumber=1&uploadId=up-0", "x-amz-checksum-crc32: ixQTsA==\r\n", "part one"),
        _ok('"p-0-1"'),
    )
    assert_equal(_send(fake, "PUT", "/lake/up?partNumber=2&uploadId=up-0", "", "part two"), _ok('"p-0-2"'))
    var done = _send(fake, "POST", "/lake/up?uploadId=up-0", "", _completion("", ""))
    assert_equal(done.startswith("HTTP/1.1 200 OK"), True, done)
    assert_equal(_body_of(fake, "up"), "part onepart two")


def test_an_upload_made_with_crc32_needs_each_parts_checksum() raises:
    var fake = FakeS3Connector()
    assert_equal(_send(fake, "POST", "/lake/up?uploads", "x-amz-checksum-algorithm: CRC32\r\n", ""), _CREATED)
    assert_equal(
        _send(fake, "PUT", "/lake/up?partNumber=1&uploadId=up-0", "", "part one"),
        _refused(400, "Bad Request", "InvalidRequest"),
        "a part without its checksum was taken by an upload made with CRC32",
    )
    assert_equal(
        _send(fake, "PUT", "/lake/up?partNumber=1&uploadId=up-0", "x-amz-checksum-crc32: ixQTsA==\r\n", "part one"),
        _ok('"p-0-1"'),
    )
    assert_equal(
        _send(fake, "PUT", "/lake/up?partNumber=2&uploadId=up-0", "x-amz-checksum-crc32: 4LIfJw==\r\n", "part two"),
        _ok('"p-0-2"'),
    )
    assert_equal(
        _send(fake, "POST", "/lake/up?uploadId=up-0", "", _completion("ixQTsA==", "")),
        _refused(400, "Bad Request", "InvalidRequest"),
        "a completion that lists no checksum for a part was taken",
    )
    assert_equal(
        _send(fake, "POST", "/lake/up?uploadId=up-0", "", _completion("ixQTsA==", "ixQTsA==")),
        _refused(400, "Bad Request", "InvalidPart"),
        "a completion that lists another part's checksum was taken",
    )
    assert_equal(_body_of(fake, "up"), "HTTP/1.1 404 Not Found", "a refused completion made the object")
    var done = _send(fake, "POST", "/lake/up?uploadId=up-0", "", _completion("ixQTsA==", "4LIfJw=="))
    assert_equal(done.startswith("HTTP/1.1 200 OK"), True, done)
    assert_equal(_body_of(fake, "up"), "part onepart two")


def main() raises:
    test_the_crc32_is_zlibs_base64_big_endian()
    test_a_put_object_is_held_to_its_crc32()
    test_another_algorithm_is_not_implemented_and_the_upload_headers_are_not_checksums()
    test_a_part_of_an_upload_made_with_no_algorithm_is_held_to_any_crc32_it_carries()
    test_an_upload_made_with_crc32_needs_each_parts_checksum()
    print("OK")
