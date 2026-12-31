# What s3_server answers multipart uploads and DeleteObjects, sent as an S3
# client sends them to a `FakeS3`: an upload opened, its parts put, the
# upload completed into one object or aborted, with S3's refusals of a part
# number, a part list and an upload the store does not know; and a batch
# delete, which needs its body's checksum, deletes each key in order and
# answers each key's outcome.

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import AwsCredential, Header, SigV4SigningContext, amz_date_from_unix, s3_checksum_crc32, sigv4_sign_payload_hash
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
def _element(answer: String, name: String) -> String:
    """The text of the first element `name` of `answer`'s body."""
    var b = _body(answer)
    var at = b.find("<" + name + ">").or_else(-1)
    if at < 0:
        return String("<none>")
    var start = at + name.byte_length() + 2
    return String(b[byte = start : b.find("</" + name + ">", start).or_else(-1)])


def _open(fake: _Fake, key: String) raises -> String:
    var r = _send(fake, "POST", "/b/" + key + "?uploads")
    assert_equal(_status(r), "200 OK")
    assert_equal(_element(r, "Key"), key)
    assert_equal(_element(r, "Bucket"), "b")
    return _element(r, "UploadId")


def _part_list(numbers: List[Int], etags: List[String]) -> String:
    var x = String("<CompleteMultipartUpload>")
    for i in range(len(numbers)):
        x += "<Part><PartNumber>" + String(numbers[i]) + "</PartNumber><ETag>" + etags[i] + "</ETag></Part>"
    return x + "</CompleteMultipartUpload>"


def test_an_upload_of_two_parts_completes_into_one_object() raises:
    var fake = _fake()
    var id = _open(fake, "big")
    var p1 = _send(fake, "PUT", "/b/big?partNumber=1&uploadId=" + id, body="first-")
    assert_equal(_status(p1), "200 OK")
    var p2 = _send(fake, "PUT", "/b/big?uploadId=" + id + "&partNumber=2", body="second")
    var numbers = List[Int]()
    numbers.append(1)
    numbers.append(2)
    var etags = List[String]()
    etags.append(_header(p1, "etag"))
    etags.append(_header(p2, "etag"))
    var done = _send(fake, "POST", "/b/big?uploadId=" + id, body=_part_list(numbers, etags))
    assert_equal(_status(done), "200 OK")
    assert_equal(_element(done, "Location"), "/b/big")
    assert_true(_element(done, "ETag").byte_length() > 0)
    assert_equal(_body(_send(fake, "GET", "/b/big")), "first-second")
    _ = fake^.stop()


def test_an_upload_completes_under_a_create_only_precondition() raises:
    var fake = _fake()
    _ = _send(fake, "PUT", "/b/taken", body="old")
    var id = _open(fake, "taken")
    var p1 = _send(fake, "PUT", "/b/taken?partNumber=1&uploadId=" + id, body="new")
    var numbers = List[Int]()
    numbers.append(1)
    var etags = List[String]()
    etags.append(_header(p1, "etag"))
    var refused = _send(fake, "POST", "/b/taken?uploadId=" + id, _h(String("If-None-Match"), String("*")), _part_list(numbers, etags))
    assert_equal(_status(refused), "412 Precondition Failed")
    assert_equal(_body(_send(fake, "GET", "/b/taken")), "old")
    _ = fake^.stop()


def test_multipart_refusals() raises:
    var fake = _fake()
    var id = _open(fake, "k")
    for n in [String("0"), String("10001"), String("x"), String(""), String("123456")]:
        var r = _send(fake, "PUT", "/b/k?partNumber=" + n + "&uploadId=" + id, body="x")
        assert_equal(_status(r), "400 Bad Request")
        assert_equal(_code(r), "InvalidArgument")
    var p1 = _send(fake, "PUT", "/b/k?partNumber=1&uploadId=" + id, body="x")
    var numbers = List[Int]()
    numbers.append(1)
    var wrong = List[String]()
    wrong.append(String('"nope"'))
    var r = _send(fake, "POST", "/b/k?uploadId=" + id, body=_part_list(numbers, wrong))
    assert_equal(_status(r) + " " + _code(r), "400 Bad Request InvalidPart")
    var twice = List[Int]()
    twice.append(2)
    twice.append(1)
    var etags = List[String]()
    etags.append(_header(p1, "etag"))
    etags.append(_header(p1, "etag"))
    r = _send(fake, "POST", "/b/k?uploadId=" + id, body=_part_list(twice, etags))
    assert_equal(_status(r) + " " + _code(r), "400 Bad Request InvalidPartOrder")
    for doc in [
        String("<CompleteMultipartUpload></CompleteMultipartUpload>"),
        String("<Other/>"),
        String("not xml"),
        String("<CompleteMultipartUpload><Part><PartNumber>0</PartNumber><ETag>x</ETag></Part></CompleteMultipartUpload>"),
        String("<CompleteMultipartUpload><Part><PartNumber>1</PartNumber></Part></CompleteMultipartUpload>"),
        String("<CompleteMultipartUpload><Part><PartNumber>1234567</PartNumber><ETag>x</ETag></Part></CompleteMultipartUpload>"),
    ]:
        r = _send(fake, "POST", "/b/k?uploadId=" + id, body=doc)
        assert_equal(_status(r) + " " + _code(r), "400 Bad Request MalformedXML")
    assert_equal(_status(_send(fake, "GET", "/b/k?uploadId=" + id)), "501 Not Implemented")
    var copy_part = _send(fake, "PUT", "/b/k?partNumber=1&uploadId=" + id, _h(String("x-amz-copy-source"), String("/b/k")))
    assert_equal(_status(copy_part), "501 Not Implemented")
    assert_true("UploadPartCopy" in _body(copy_part))
    assert_equal(_status(_send(fake, "POST", "/b/k")), "501 Not Implemented")
    assert_equal(_status(_send(fake, "DELETE", "/b/k?uploadId=" + id)), "204 No Content")
    r = _send(fake, "PUT", "/b/k?partNumber=1&uploadId=" + id, body="x")
    assert_equal(_status(r) + " " + _code(r), "404 Not Found NoSuchUpload")
    r = _send(fake, "POST", "/b/k?uploadId=" + id, body=_part_list(numbers, etags))
    assert_equal(_status(r) + " " + _code(r), "404 Not Found NoSuchUpload")
    r = _send(fake, "DELETE", "/b/k?uploadId=nosuch")
    assert_equal(_status(r) + " " + _code(r), "404 Not Found NoSuchUpload")
    r = _send(fake, "POST", "/b/a%2F..%2Fb?uploads")
    assert_equal(_status(r) + " " + _code(r), "400 Bad Request InvalidArgument")
    assert_equal(len(fake.store().list_with_delimiter(Path(String(""))).objects), 0)
    _ = fake^.stop()


def _delete(fake: _Fake, doc: String, checksum: Bool = True) raises -> String:
    var h = List[Header]()
    if checksum:
        h.append(Header(String("x-amz-checksum-crc32"), s3_checksum_crc32(Span(doc.as_bytes()))))
    return _send(fake, "POST", "/b?delete", h, doc)


def test_delete_objects_deletes_each_key_and_answers_each_outcome() raises:
    var fake = _fake()
    _ = _send(fake, "PUT", "/b/a", body="1")
    _ = _send(fake, "PUT", "/b/b", body="2")
    var doc = String(
        "<Delete xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\"><Object><Key>a</Key></Object>"
        "<Object><Key>../x</Key></Object><Object><Key>missing</Key></Object>"
        "<Object><Key>b</Key></Object></Delete>"
    )
    var r = _delete(fake, doc)
    assert_equal(_status(r), "200 OK")
    var body = _body(r)
    assert_true("<Deleted><Key>a</Key></Deleted>" in body)
    assert_true("<Deleted><Key>missing</Key></Deleted>" in body)
    assert_true("<Deleted><Key>b</Key></Deleted>" in body)
    assert_true("<Error><Key>../x</Key><Code>InvalidArgument</Code>" in body)
    assert_true(body.find("<Key>a</Key>").or_else(-1) < body.find("<Key>../x</Key>").or_else(-1))
    assert_equal(len(fake.store().list_with_delimiter(Path(String(""))).objects), 0)
    _ = _send(fake, "PUT", "/b/c", body="3")
    r = _delete(fake, "<Delete><Quiet>true</Quiet><Object><Key>c</Key></Object><Object><Key>a//b</Key></Object></Delete>")
    assert_false("<Deleted>" in _body(r))
    assert_true("<Error><Key>a//b</Key>" in _body(r))
    r = _delete(fake, "<Delete><Quiet>False</Quiet><Object><Key>c</Key></Object></Delete>")
    assert_true("<Deleted><Key>c</Key></Deleted>" in _body(r))
    _ = fake^.stop()


def test_delete_objects_refusals() raises:
    var fake = _fake()
    var ok = String("<Delete><Object><Key>a</Key></Object></Delete>")
    var r = _delete(fake, ok, checksum=False)
    assert_equal(_status(r) + " " + _code(r), "400 Bad Request InvalidRequest")
    var many = String("<Delete>")
    for i in range(1001):
        many += "<Object><Key>k" + String(i) + "</Key></Object>"
    many += "</Delete>"
    for doc in [
        String("<Delete></Delete>"),
        String("<Delete><Quiet>maybe</Quiet><Object><Key>a</Key></Object></Delete>"),
        String("<Delete><Object><Key></Key></Object></Delete>"),
        String("<Delete><Object></Object></Delete>"),
        String("<NotDelete/>"),
        String("<Delete><Object><Key>a</Key>"),
        many,
    ]:
        r = _delete(fake, doc)
        assert_equal(_status(r) + " " + _code(r), "400 Bad Request MalformedXML")
    r = _delete(fake, "<Delete><Object><Key>a</Key><VersionId>1</VersionId></Object></Delete>")
    assert_equal(_status(r), "501 Not Implemented")
    assert_true("object versions" in _body(r))
    r = _send(fake, "POST", "/b?delete", _h(String("x-amz-checksum-crc32"), String("AAAAAA==")), ok)
    assert_equal(_status(r) + " " + _code(r), "400 Bad Request BadDigest")
    _ = fake^.stop()


def main() raises:
    test_an_upload_of_two_parts_completes_into_one_object()
    test_an_upload_completes_under_a_create_only_precondition()
    test_multipart_refusals()
    test_delete_objects_deletes_each_key_and_answers_each_outcome()
    test_delete_objects_refusals()
    print("test_s3_server_uploads: OK")
