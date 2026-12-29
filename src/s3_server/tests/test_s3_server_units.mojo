# The parts of s3_server that answer without a request: the configuration's
# refusals, S3's status of each error code, the S3 error of each store
# refusal, the error document, ETag matching, Range reading, the listing's
# name encoding and continuation tokens, the request id, and the XML
# documents of the multipart and batch-delete answers.

from std.testing import assert_equal, assert_false, assert_raises, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from objectstore.refined_store import ListCursor
from objectstore.types import StoreError
from s3_server import FakeS3, S3AccessKey, S3Error, S3ServerConfig, error_document, s3_error_status
from s3_server.handler import request_id_text
from s3_server.listing import ListPosition, decode_token, encode_token, url_encode_key
from s3_server.objects import etag_matches, parse_range, window_of
from s3_server.request import S3Query, percent_decode
from s3_server.s3_error import store_refusal
from s3_server.xml_bodies import DeleteOutcome, delete_result_document

# The runtime type the fake serves under: a test program picks it.
comptime _Fake = FakeS3[BlockingRuntime[NoopSink]]


def _keys(id: String = "AKID", secret: String = "s") -> List[S3AccessKey]:
    var keys = List[S3AccessKey]()
    keys.append(S3AccessKey(id, secret))
    return keys^


def test_the_configuration_refuses_what_a_server_cannot_work_with() raises:
    with assert_raises(contains="S3ServerConfig: the region is empty"):
        _ = S3ServerConfig(String(""), String("b"), _keys())
    with assert_raises(contains="S3ServerConfig: the bucket name is empty"):
        _ = S3ServerConfig(String("r"), String(""), _keys())
    with assert_raises(contains="S3ServerConfig: no access key is accepted"):
        _ = S3ServerConfig(String("r"), String("b"), List[S3AccessKey]())
    with assert_raises(contains="S3ServerConfig: an access key id is empty"):
        _ = S3ServerConfig(String("r"), String("b"), _keys(""))
    with assert_raises(contains="S3ServerConfig: the secret of AKID is empty"):
        _ = S3ServerConfig(String("r"), String("b"), _keys("AKID", ""))
    var twice = _keys()
    twice.append(S3AccessKey(String("AKID"), String("t")))
    with assert_raises(contains="S3ServerConfig: the access key id AKID is named twice"):
        _ = S3ServerConfig(String("r"), String("b"), twice^)
    var empty = List[String]()
    empty.append(String(""))
    with assert_raises(contains="S3ServerConfig: a virtual-host domain is empty"):
        _ = S3ServerConfig(String("r"), String("b"), _keys(), virtual_host_domains=empty^)
    var upper = List[String]()
    upper.append(String("S3.test"))
    with assert_raises(contains="S3ServerConfig: the virtual-host domain S3.test is not lower case"):
        _ = S3ServerConfig(String("r"), String("b"), _keys(), virtual_host_domains=upper^)
    with assert_raises(contains="must each be at least 1"):
        _ = S3ServerConfig(String("r"), String("b"), _keys(), piece_bytes=0)
    with assert_raises(contains="must each be at least 1"):
        _ = S3ServerConfig(String("r"), String("b"), _keys(), max_get_bytes=0)
    with assert_raises(contains="must each be at least 1"):
        _ = S3ServerConfig(String("r"), String("b"), _keys(), max_xml_bytes=0)
    var two = _keys()
    two.append(S3AccessKey(String("AKID2"), String("t")))
    var config = S3ServerConfig(String("r"), String("b"), two^)
    assert_equal(config.secret_of(String("AKID2")).value(), "t")
    assert_false(config.secret_of(String("nope")))


def test_each_error_code_has_s3s_status() raises:
    var rows = List[Tuple[String, Int]]()
    rows.append((String("AccessDenied"), 403))
    rows.append((String("AuthorizationHeaderMalformed"), 400))
    rows.append((String("AuthorizationQueryParametersError"), 400))
    rows.append((String("BadDigest"), 400))
    rows.append((String("ConditionalRequestConflict"), 409))
    rows.append((String("EntityTooLarge"), 400))
    rows.append((String("IncompleteBody"), 400))
    rows.append((String("InternalError"), 500))
    rows.append((String("InvalidAccessKeyId"), 403))
    rows.append((String("InvalidArgument"), 400))
    rows.append((String("InvalidDigest"), 400))
    rows.append((String("InvalidPart"), 400))
    rows.append((String("InvalidPartOrder"), 400))
    rows.append((String("InvalidRange"), 416))
    rows.append((String("InvalidRequest"), 400))
    rows.append((String("InvalidURI"), 400))
    rows.append((String("KeyTooLongError"), 400))
    rows.append((String("MalformedXML"), 400))
    rows.append((String("MethodNotAllowed"), 405))
    rows.append((String("MissingContentLength"), 411))
    rows.append((String("NoSuchBucket"), 404))
    rows.append((String("NoSuchKey"), 404))
    rows.append((String("NoSuchUpload"), 404))
    rows.append((String("NotImplemented"), 501))
    rows.append((String("PreconditionFailed"), 412))
    rows.append((String("RequestTimeTooSkewed"), 403))
    rows.append((String("SignatureDoesNotMatch"), 403))
    rows.append((String("SlowDown"), 503))
    rows.append((String("XAmzContentSHA256Mismatch"), 400))
    for r in rows:
        assert_equal(s3_error_status(r[0]), r[1], r[0])
        assert_equal(S3Error(r[0], String("m")).status, r[1], r[0])
    assert_equal(String(S3Error(String("NoSuchKey"), String("gone"))), "NoSuchKey: gone")


def _refusal(err: StoreError, upload: Bool = False) -> String:
    var e = store_refusal(String(err.to_error()), upload)
    return e.code


def test_each_store_refusal_is_its_s3_error() raises:
    assert_equal(_refusal(StoreError.not_found(String("m"))), "NoSuchKey")
    assert_equal(_refusal(StoreError.not_found(String("m")), True), "NoSuchUpload")
    assert_equal(_refusal(StoreError.precondition(String("m"))), "PreconditionFailed")
    assert_equal(_refusal(StoreError.already_exists(String("m"))), "PreconditionFailed")
    assert_equal(_refusal(StoreError.conflict(String("m"))), "ConditionalRequestConflict")
    assert_equal(_refusal(StoreError.bad_digest(String("m"))), "BadDigest")
    assert_equal(_refusal(StoreError.invalid_part(String("m"))), "InvalidPart")
    assert_equal(_refusal(StoreError.invalid_key(String("m"))), "KeyTooLongError")
    assert_equal(_refusal(StoreError.too_large(String("m"))), "EntityTooLarge")
    assert_equal(_refusal(StoreError.permission_denied(String("m"))), "AccessDenied")
    assert_equal(_refusal(StoreError.throttled(String("m"))), "SlowDown")
    assert_equal(_refusal(StoreError.transport(String("m"))), "InternalError")
    assert_equal(_refusal(StoreError.malformed(String("m"))), "InternalError")
    assert_equal(store_refusal(String("head: not_found (404)"), False).code, "NoSuchKey")
    assert_equal(store_refusal(String("put: precondition failed"), False).code, "PreconditionFailed")
    var other = store_refusal(String("something else"), False)
    assert_equal(other.code, "InternalError")
    assert_equal(other.status, 500)


def test_the_error_document_escapes_its_text() raises:
    var doc = error_document(S3Error(String("InvalidArgument"), String("a <b> & c")), String("/b/k&<"), String("0000000000000001"))
    assert_equal(
        doc,
        String('<?xml version="1.0" encoding="UTF-8"?>\n')
        + "<Error><Code>InvalidArgument</Code><Message>a &lt;b&gt; &amp; c</Message>"
        + "<Resource>/b/k&amp;&lt;</Resource><RequestId>0000000000000001</RequestId></Error>",
    )


def test_etags_ranges_and_windows() raises:
    assert_true(etag_matches(String('"abc"'), String('"abc"')))
    assert_true(etag_matches(String('W/"abc"'), String('"abc"')))
    assert_true(etag_matches(String(' "x" , "abc" '), String('"abc"')))
    assert_true(etag_matches(String("abc"), String('"abc"')))
    assert_true(etag_matches(String("*"), String('"abc"')))
    assert_false(etag_matches(String('"ab"'), String('"abc"')))
    assert_false(etag_matches(String('"'), String('"abc"')))
    var digits19 = String("bytes=1234567890123456789-")
    assert_equal(parse_range(Optional[String](digits19)).kind, 0)
    assert_equal(parse_range(Optional[String](String("bytes=-1234567890123456789"))).kind, 0)
    assert_equal(parse_range(Optional[String](String("bytes=1-1234567890123456789"))).kind, 0)
    assert_equal(parse_range(Optional[String](String("bytes=3"))).kind, 0)
    assert_equal(parse_range(Optional[String](String(" bytes=3-4 "))).kind, 1)
    var w = window_of(parse_range(Optional[String](String("bytes=2-"))), 10)
    assert_true(w.satisfiable)
    assert_equal(w.start, 2)
    assert_equal(w.end, 10)
    var whole = window_of(parse_range(Optional[String]()), 7)
    assert_equal(whole.end, 7)
    assert_false(window_of(parse_range(Optional[String](String("bytes=-0"))), 7).satisfiable)
    assert_false(window_of(parse_range(Optional[String](String("bytes=7-9"))), 7).satisfiable)


def test_listing_names_and_tokens() raises:
    assert_equal(url_encode_key(String("aZ09-._*/ ~é")), "aZ09-._*/+%7E%C3%A9")
    var pos = ListPosition(Optional[ListCursor](ListCursor(String("a/1"))), String("a/"))
    var back = decode_token(encode_token(pos))
    assert_equal(back.cursor.value().token, "a/1")
    assert_equal(back.skip, "a/")
    with assert_raises(contains="The continuation token provided is incorrect"):
        _ = decode_token(encode_token(ListPosition(Optional[ListCursor](), String("x"))))


def test_queries_and_request_ids() raises:
    var q = S3Query(String("a=1&&b&c=%2F&a=2"))
    assert_equal(q.value_or(String("a"), String("")), "1")
    assert_true(q.has(String("b")))
    assert_equal(q.value_or(String("b"), String("none")), "")
    assert_equal(q.value_or(String("c"), String("")), "/")
    assert_equal(q.value_or(String("d"), String("none")), "none")
    assert_equal(len(S3Query(String("")).names), 0)
    assert_equal(percent_decode(String("a%20b%2fc")), "a b/c")
    assert_equal(request_id_text(1), "0000000000000001")
    assert_equal(request_id_text(0xABCDEF), "0000000000ABCDEF")


def test_the_delete_result_document() raises:
    var outcomes = List[DeleteOutcome]()
    outcomes.append(DeleteOutcome(String("a"), String(""), String("")))
    outcomes.append(DeleteOutcome(String("b"), String("AccessDenied"), String("Access Denied")))
    var loud = delete_result_document(outcomes, False)
    assert_true("<Deleted><Key>a</Key></Deleted><Error><Key>b</Key><Code>AccessDenied</Code><Message>Access Denied</Message></Error>" in loud)
    var quiet = delete_result_document(outcomes, True)
    assert_false("<Deleted>" in quiet)
    assert_true("<Error><Key>b</Key>" in quiet)


def test_a_fake_names_its_port_and_stops_when_dropped() raises:
    var fake = _Fake.start(S3ServerConfig(String("r"), String("b"), _keys()), 0)
    assert_true(fake.port() > 0)
    assert_equal(fake.endpoint(), String("http://127.0.0.1:") + String(Int(fake.port())))
    _ = fake^


def main() raises:
    test_the_configuration_refuses_what_a_server_cannot_work_with()
    test_each_error_code_has_s3s_status()
    test_each_store_refusal_is_its_s3_error()
    test_the_error_document_escapes_its_text()
    test_etags_ranges_and_windows()
    test_listing_names_and_tokens()
    test_queries_and_request_ids()
    test_the_delete_result_document()
    test_a_fake_names_its_port_and_stops_when_dropped()
    print("test_s3_server_units: OK")
