# The parsers of s3_server, called directly with input no well-formed
# client sends: decimals, percent-encoding, the target of a path and Host,
# the characters an XML document cannot carry, the store path of a key, the
# body checks a request's head names, ETag lists, the request documents of
# DeleteObjects and CompleteMultipartUpload, an object's headers, and the
# answer documents' escaping.

from std.testing import assert_equal, assert_false, assert_raises, assert_true

from aws_core import Header
from http_core.codec.types import HttpResponse
from objectstore.types import ObjectMeta
from s3_server.body import ALGO_CRC32, ALGO_NONE, body_check
from s3_server.objects import etag_matches, object_headers
from s3_server.request import TARGET_BUCKET, TARGET_OBJECT, decimal, key_path, percent_decode, resolve_target, xml_forbidden
from s3_server.xml_bodies import copy_document, parse_complete, parse_delete


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _text(var b: List[UInt8]) -> String:
    return String(unsafe_from_utf8=Span(b))


def _headers(length: String, name: String = "", value: String = "") -> List[Header]:
    var out = List[Header]()
    out.append(Header(String("content-length"), length))
    if name.byte_length() > 0:
        out.append(Header(name, value))
    return out^


def test_a_decimal_is_digits_only_and_bounded_in_length() raises:
    assert_equal(decimal(String("0").as_bytes(), 1), 0)
    assert_equal(decimal(String("10000").as_bytes(), 5), 10000)
    assert_equal(decimal(String("").as_bytes(), 5), -1)
    assert_equal(decimal(String("123456").as_bytes(), 5), -1)
    assert_equal(decimal(String("1/").as_bytes(), 5), -1)
    assert_equal(decimal(String("1:").as_bytes(), 5), -1)
    assert_equal(decimal(String("-1").as_bytes(), 5), -1)


def test_percent_decoding_reads_both_cases_and_refuses_what_is_not_hex() raises:
    assert_equal(percent_decode(String("%4a%4A%7e%7E%30")), "JJ~~0")
    for bad in [String("%G1"), String("%1G"), String("%g1"), String("%1g"), String("%@1"), String("%1`"), String("%/1"), String("%1:")]:
        with assert_raises(contains="InvalidURI: Couldn't parse the specified URI."):
            _ = percent_decode(bad)


def test_the_target_of_a_path_and_host() raises:
    var nested = List[String]()
    nested.append(String("eu.s3.test"))
    nested.append(String("s3.test"))
    var t = resolve_target(String("/k"), String("b.eu.s3.test"), nested)
    assert_equal(t.bucket, "b")
    assert_equal(t.key, "k")
    assert_equal(t.kind, TARGET_OBJECT)
    t = resolve_target(String("/k"), String("b.x.s3.test"), nested)
    assert_equal(t.bucket, "b.x")
    # A host that is a domain with a leading dot names no bucket: path style.
    t = resolve_target(String("/b"), String(".s3.test"), nested)
    assert_equal(t.bucket, "b")
    assert_equal(t.kind, TARGET_BUCKET)
    with assert_raises(contains="InvalidURI"):
        _ = resolve_target(String("b/k"), String(""), nested)


def test_the_characters_xml_cannot_carry() raises:
    assert_false(xml_forbidden(String("tab\tnew\nline\rend ~")))
    assert_true(xml_forbidden(String("a") + chr(1)))
    assert_true(xml_forbidden(String("a") + chr(0x1F)))
    assert_true(xml_forbidden(_text([UInt8(0xEF), UInt8(0xBF), UInt8(0xBE)])))
    assert_true(xml_forbidden(_text([UInt8(0x61), UInt8(0xEF), UInt8(0xBF), UInt8(0xBF)])))
    assert_false(xml_forbidden(_text([UInt8(0xEF), UInt8(0xBF), UInt8(0xBD)])))
    assert_false(xml_forbidden(_text([UInt8(0xEF), UInt8(0x80), UInt8(0x80)])))


def test_a_key_is_one_the_store_holds_as_it_is_spelled() raises:
    assert_equal(key_path(String("a/b")).raw(), "a/b")
    with assert_raises(contains="InvalidArgument: The key cannot be held by this server's store"):
        _ = key_path(String(""))
    with assert_raises(contains="InvalidArgument: The key cannot be held by this server's store"):
        _ = key_path(String("a//b"))


def test_the_body_checks_a_head_names() raises:
    with assert_raises(contains="InvalidArgument: The Content-Length header is not a length."):
        _ = body_check(_headers(String("")), String("UNSIGNED-PAYLOAD"), True)
    with assert_raises(contains="InvalidArgument: The Content-Length header is not a length."):
        _ = body_check(_headers(String("1e3")), String("UNSIGNED-PAYLOAD"), True)
    var hash_refusal = "InvalidArgument: x-amz-content-sha256 must be UNSIGNED-PAYLOAD"
    with assert_raises(contains=hash_refusal):
        _ = body_check(_headers(String("0")), String("abcd"), True)
    with assert_raises(contains=hash_refusal):
        _ = body_check(_headers(String("0")), String("zz"), True)
    var check = body_check(_headers(String("12"), String("x-amz-checksum-mode"), String("ENABLED")), String("UNSIGNED-PAYLOAD"), True)
    assert_equal(check.length, 12)
    assert_equal(check.checksum_algo, ALGO_NONE)
    check = body_check(_headers(String("0"), String("x-amz-checksum-type"), String("COMPOSITE")), String("UNSIGNED-PAYLOAD"), True)
    assert_equal(check.checksum_algo, ALGO_NONE)
    check = body_check(_headers(String("0"), String("x-amz-checksum-crc32"), String("AAAAAA==")), String("UNSIGNED-PAYLOAD"), True)
    assert_equal(check.checksum_algo, ALGO_CRC32)


def test_etag_lists_match_with_and_without_quotes() raises:
    assert_true(etag_matches(String('W/"1"'), String('"1"')))
    assert_true(etag_matches(String('"'), String('"')))
    assert_false(etag_matches(String('"1'), String('"1"')))
    assert_true(etag_matches(String('"1'), String('"1')))
    assert_false(etag_matches(String("1\""), String('"1"')))


def test_the_request_documents_refuse_what_s3_refuses() raises:
    with assert_raises(contains="MalformedXML"):
        _ = parse_delete([UInt8(0x3C), UInt8(0xFF), UInt8(0x3E)])
    for number in [String("0"), String("10001"), String("x"), String("1234567")]:
        var doc = String("<CompleteMultipartUpload><Part><PartNumber>") + number + "</PartNumber><ETag>e</ETag></Part></CompleteMultipartUpload>"
        with assert_raises(contains="MalformedXML"):
            _ = parse_complete(_bytes(doc))
    var parts = parse_complete(_bytes("<CompleteMultipartUpload><Part><PartNumber>10000</PartNumber><ETag>e</ETag></Part></CompleteMultipartUpload>"))
    assert_equal(parts[0].number, 10000)


def test_an_objects_headers_carry_its_time_when_the_store_keeps_one() raises:
    var r = HttpResponse(status=Int32(200))
    object_headers(r, ObjectMeta(String("k"), Int64(1), String('"1"'), Int64(-1), String("")))
    assert_false(String("last-modified") in r.headers)
    assert_equal(r.headers[String("etag")], '"1"')
    object_headers(r, ObjectMeta(String("k"), Int64(1), String('"1"'), Int64(1500), String("")))
    assert_equal(r.headers[String("last-modified")], "Thu, 01 Jan 1970 00:00:01 GMT")
    with assert_raises(contains="InternalError"):
        object_headers(r, ObjectMeta(String("k"), Int64(1), String('"1"'), Int64(400_000_000_000_000), String("")))


def test_an_answer_document_escapes_its_text() raises:
    assert_equal(
        copy_document(String("a<b&c")),
        String('<?xml version="1.0" encoding="UTF-8"?>\n')
        + '<CopyObjectResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><ETag>a&lt;b&amp;c</ETag></CopyObjectResult>',
    )


def main() raises:
    test_a_decimal_is_digits_only_and_bounded_in_length()
    test_percent_decoding_reads_both_cases_and_refuses_what_is_not_hex()
    test_the_target_of_a_path_and_host()
    test_the_characters_xml_cannot_carry()
    test_a_key_is_one_the_store_holds_as_it_is_spelled()
    test_the_body_checks_a_head_names()
    test_etag_lists_match_with_and_without_quotes()
    test_the_request_documents_refuse_what_s3_refuses()
    test_an_objects_headers_carry_its_time_when_the_store_keeps_one()
    test_an_answer_document_escapes_its_text()
    print("test_s3_server_parsing: OK")
