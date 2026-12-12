# The body writers of the three multipart outputs this package adds:
# S3ListPartsOutput, S3ListMultipartUploadsOutput and
# S3UploadPartCopyOutput (with its CopyPartResult). A server, or a fake
# of one, answers with what `write_aws_xml` writes, so each test writes a
# populated output into its result element, compares the document with
# the exact text the Amazon S3 API Reference shows for that result, then
# parses the document and reads it back with `from_aws_xml`, member by
# member.
#
# Unset members are omitted, a flattened list (Part, Upload,
# CommonPrefixes) writes one element per item and nothing for an empty
# list, text is escaped, timestamps are ISO 8601 in UTC, and the members
# S3 sends as headers (the abort date and rule, the copy source version)
# are not written into the body.
from aws_s3.aws_s3 import (
    S3CommonPrefix,
    S3CopyPartResult,
    S3Initiator,
    S3ListMultipartUploadsOutput,
    S3ListPartsOutput,
    S3MultipartUpload,
    S3Owner,
    S3Part,
    S3UploadPartCopyOutput,
)
from aws_core import aws_xml_end, aws_xml_start
from xml import XmlWriter, parse_xml
from std.testing import assert_equal, assert_false, assert_true


# Thu, 01 Oct 2026 12:00:00 GMT
comptime _T = Float64(1790856000.0)
comptime _T_TEXT = "2026-10-01T12:00:00Z"
comptime _OWNER_ID = "75aa57f09aa0c8caeab4f8c24e99d10f8e7faeebf76c078efc7c6caea54ba06a"
comptime _WRITER_ARN = "arn:aws:iam::111122223333:user/writer"


def _initiator() -> S3Initiator:
    var i = S3Initiator()
    i.set_id(String(_WRITER_ARN))
    i.set_display_name(String("writer"))
    return i^


def _owner() -> S3Owner:
    var o = S3Owner()
    o.set_display_name(String("owner"))
    o.set_id(String(_OWNER_ID))
    return o^


def _list_parts_doc(value: S3ListPartsOutput) raises -> String:
    var w = XmlWriter()
    aws_xml_start(w, String("ListPartsResult"))
    value.write_aws_xml(w)
    aws_xml_end(w)
    return w.finish()


def _list_uploads_doc(value: S3ListMultipartUploadsOutput) raises -> String:
    var w = XmlWriter()
    aws_xml_start(w, String("ListMultipartUploadsResult"))
    value.write_aws_xml(w)
    aws_xml_end(w)
    return w.finish()


def _part_copy_doc(value: S3UploadPartCopyOutput) raises -> String:
    # The output's body is its CopyPartResult payload; the writer opens it.
    var w = XmlWriter()
    aws_xml_start(w, String("UploadPartCopyOutput"))
    value.write_aws_xml(w)
    aws_xml_end(w)
    return w.finish()


# ---- ListParts ---------------------------------------------------------------


def test_list_parts_output_written_and_read_back() raises:
    var p2 = S3Part()
    p2.set_part_number(Int32(2))
    p2.set_last_modified(_T)
    p2.set_e_tag(String('"7778aef83f66abc1fa1e8477f296d394"'))
    p2.set_size(Int64(10485760))
    var p3 = S3Part()
    p3.set_part_number(Int32(3))
    p3.set_last_modified(_T)
    p3.set_e_tag(String('"aaaa18db4cc2f85cedef654fccc4a4d8"'))
    # Above 4 GiB: written as the full 64-bit value.
    p3.set_size(Int64(5368709120))
    p3.set_checksum_crc32(String("L8IwAg=="))
    var parts = List[S3Part]()
    parts.append(p2^)
    parts.append(p3^)

    var out = S3ListPartsOutput()
    out.set_bucket(String("lake"))
    out.set_key(String("big.bin"))
    out.set_upload_id(String("u1"))
    out.set_part_number_marker(Int32(1))
    out.set_next_part_number_marker(Int32(3))
    out.set_max_parts(Int32(2))
    out.set_is_truncated(True)
    out.set_parts(parts^)
    out.set_initiator(_initiator())
    out.set_owner(_owner())
    out.set_storage_class(String("STANDARD"))
    # Headers on the wire, never body elements.
    out.set_abort_date(Float64(1791417600.0))
    out.set_abort_rule_id(String("abort-after-7-days"))

    var doc = _list_parts_doc(out)
    assert_equal(
        doc,
        String("<ListPartsResult>")
        + "<Bucket>lake</Bucket><Key>big.bin</Key><UploadId>u1</UploadId>"
        + "<PartNumberMarker>1</PartNumberMarker>"
        + "<NextPartNumberMarker>3</NextPartNumberMarker>"
        + "<MaxParts>2</MaxParts><IsTruncated>true</IsTruncated>"
        + "<Part><PartNumber>2</PartNumber><LastModified>"
        + _T_TEXT
        + '</LastModified><ETag>"7778aef83f66abc1fa1e8477f296d394"</ETag>'
        + "<Size>10485760</Size></Part>"
        + "<Part><PartNumber>3</PartNumber><LastModified>"
        + _T_TEXT
        + '</LastModified><ETag>"aaaa18db4cc2f85cedef654fccc4a4d8"</ETag>'
        + "<Size>5368709120</Size><ChecksumCRC32>L8IwAg==</ChecksumCRC32></Part>"
        + "<Initiator><ID>"
        + _WRITER_ARN
        + "</ID><DisplayName>writer</DisplayName></Initiator>"
        + "<Owner><DisplayName>owner</DisplayName><ID>"
        + _OWNER_ID
        + "</ID></Owner>"
        + "<StorageClass>STANDARD</StorageClass>"
        + "</ListPartsResult>",
    )

    var back = S3ListPartsOutput.from_aws_xml(parse_xml(doc))
    assert_equal(back.bucket.value(), "lake")
    assert_equal(back.key.value(), "big.bin")
    assert_equal(back.upload_id.value(), "u1")
    assert_equal(back.part_number_marker.value(), Int32(1))
    assert_equal(back.next_part_number_marker.value(), Int32(3))
    assert_equal(back.max_parts.value(), Int32(2))
    assert_true(back.is_truncated.value())
    assert_equal(back.storage_class.value(), "STANDARD")
    assert_equal(back.initiator.value().id.value(), _WRITER_ARN)
    assert_equal(back.initiator.value().display_name.value(), "writer")
    assert_equal(back.owner.value().id.value(), _OWNER_ID)
    assert_equal(back.owner.value().display_name.value(), "owner")
    var got = back.parts.value().copy()
    assert_equal(len(got), 2)
    assert_equal(got[0].part_number.value(), Int32(2))
    assert_equal(got[0].last_modified.value(), _T)
    assert_equal(got[0].e_tag.value(), '"7778aef83f66abc1fa1e8477f296d394"')
    assert_equal(got[0].size.value(), Int64(10485760))
    assert_false(Bool(got[0].checksum_crc32))
    assert_equal(got[1].part_number.value(), Int32(3))
    assert_equal(got[1].size.value(), Int64(5368709120))
    assert_equal(got[1].checksum_crc32.value(), "L8IwAg==")
    # The header members did not travel in the body.
    assert_false(Bool(back.abort_date))
    assert_false(Bool(back.abort_rule_id))


def test_list_parts_output_unset_and_empty() raises:
    # Nothing set: the result element alone, and nothing reads back.
    var bare = _list_parts_doc(S3ListPartsOutput())
    assert_equal(bare, "<ListPartsResult/>")
    var none = S3ListPartsOutput.from_aws_xml(parse_xml(bare))
    assert_false(Bool(none.bucket))
    assert_false(Bool(none.is_truncated))
    assert_false(Bool(none.parts))

    # A false flag and a zero marker are written, not dropped as unset;
    # an empty flattened part list writes no element.
    var out = S3ListPartsOutput()
    out.set_part_number_marker(Int32(0))
    out.set_is_truncated(False)
    out.set_parts(List[S3Part]())
    var doc = _list_parts_doc(out)
    assert_equal(
        doc,
        "<ListPartsResult><PartNumberMarker>0</PartNumberMarker>"
        + "<IsTruncated>false</IsTruncated></ListPartsResult>",
    )
    var back = S3ListPartsOutput.from_aws_xml(parse_xml(doc))
    assert_equal(back.part_number_marker.value(), Int32(0))
    assert_false(back.is_truncated.value())
    assert_false(Bool(back.parts))


def test_list_parts_output_escapes_text() raises:
    var out = S3ListPartsOutput()
    out.set_key(String("a&b<c>.bin"))
    var doc = _list_parts_doc(out)
    assert_equal(doc, "<ListPartsResult><Key>a&amp;b&lt;c&gt;.bin</Key></ListPartsResult>")
    var back = S3ListPartsOutput.from_aws_xml(parse_xml(doc))
    assert_equal(back.key.value(), "a&b<c>.bin")


# ---- ListMultipartUploads ----------------------------------------------------


def test_list_multipart_uploads_output_written_and_read_back() raises:
    var u1 = S3MultipartUpload()
    u1.set_upload_id(String("u1"))
    u1.set_key(String("data%2Fa%20b.bin"))
    u1.set_initiated(_T)
    u1.set_storage_class(String("STANDARD"))
    u1.set_owner(_owner())
    u1.set_initiator(_initiator())
    var u2 = S3MultipartUpload()
    u2.set_upload_id(String("u2"))
    u2.set_key(String("data%2Fb.bin"))
    u2.set_initiated(_T)
    var uploads = List[S3MultipartUpload]()
    uploads.append(u1^)
    uploads.append(u2^)
    var cp = S3CommonPrefix()
    cp.set_prefix(String("data%2Fyear%3D2026%2F"))
    var prefixes = List[S3CommonPrefix]()
    prefixes.append(cp^)

    var out = S3ListMultipartUploadsOutput()
    out.set_bucket(String("lake"))
    # An empty marker is a value: it is written as an empty element pair.
    out.set_key_marker(String(""))
    out.set_upload_id_marker(String(""))
    out.set_next_key_marker(String("data%2Fb.bin"))
    out.set_prefix(String("data%2F"))
    out.set_delimiter(String("%2F"))
    out.set_next_upload_id_marker(String("u2"))
    out.set_max_uploads(Int32(2))
    out.set_is_truncated(True)
    out.set_uploads(uploads^)
    out.set_common_prefixes(prefixes^)
    out.set_encoding_type(String("url"))

    var doc = _list_uploads_doc(out)
    assert_equal(
        doc,
        String("<ListMultipartUploadsResult>")
        + "<Bucket>lake</Bucket><KeyMarker></KeyMarker><UploadIdMarker></UploadIdMarker>"
        + "<NextKeyMarker>data%2Fb.bin</NextKeyMarker><Prefix>data%2F</Prefix>"
        + "<Delimiter>%2F</Delimiter><NextUploadIdMarker>u2</NextUploadIdMarker>"
        + "<MaxUploads>2</MaxUploads><IsTruncated>true</IsTruncated>"
        + "<Upload><UploadId>u1</UploadId><Key>data%2Fa%20b.bin</Key>"
        + "<Initiated>"
        + _T_TEXT
        + "</Initiated><StorageClass>STANDARD</StorageClass>"
        + "<Owner><DisplayName>owner</DisplayName><ID>"
        + _OWNER_ID
        + "</ID></Owner><Initiator><ID>"
        + _WRITER_ARN
        + "</ID><DisplayName>writer</DisplayName></Initiator></Upload>"
        + "<Upload><UploadId>u2</UploadId><Key>data%2Fb.bin</Key>"
        + "<Initiated>"
        + _T_TEXT
        + "</Initiated></Upload>"
        + "<CommonPrefixes><Prefix>data%2Fyear%3D2026%2F</Prefix></CommonPrefixes>"
        + "<EncodingType>url</EncodingType>"
        + "</ListMultipartUploadsResult>",
    )

    var back = S3ListMultipartUploadsOutput.from_aws_xml(parse_xml(doc))
    assert_equal(back.bucket.value(), "lake")
    assert_equal(back.key_marker.value(), "")
    assert_equal(back.upload_id_marker.value(), "")
    assert_equal(back.next_key_marker.value(), "data%2Fb.bin")
    assert_equal(back.next_upload_id_marker.value(), "u2")
    assert_equal(back.prefix.value(), "data%2F")
    assert_equal(back.delimiter.value(), "%2F")
    assert_equal(back.max_uploads.value(), Int32(2))
    assert_true(back.is_truncated.value())
    assert_equal(back.encoding_type.value(), "url")
    var got = back.uploads.value().copy()
    assert_equal(len(got), 2)
    assert_equal(got[0].upload_id.value(), "u1")
    assert_equal(got[0].key.value(), "data%2Fa%20b.bin")
    assert_equal(got[0].initiated.value(), _T)
    assert_equal(got[0].storage_class.value(), "STANDARD")
    assert_equal(got[0].owner.value().id.value(), _OWNER_ID)
    assert_equal(got[0].initiator.value().display_name.value(), "writer")
    assert_equal(got[1].upload_id.value(), "u2")
    assert_false(Bool(got[1].owner))
    assert_false(Bool(got[1].initiator))
    var got_prefixes = back.common_prefixes.value().copy()
    assert_equal(len(got_prefixes), 1)
    assert_equal(got_prefixes[0].prefix.value(), "data%2Fyear%3D2026%2F")


def test_list_multipart_uploads_output_none() raises:
    # A bucket with no uploads in progress: empty flattened lists write
    # no element and read back unset.
    var out = S3ListMultipartUploadsOutput()
    out.set_bucket(String("lake"))
    out.set_max_uploads(Int32(1000))
    out.set_is_truncated(False)
    out.set_uploads(List[S3MultipartUpload]())
    out.set_common_prefixes(List[S3CommonPrefix]())
    var doc = _list_uploads_doc(out)
    assert_equal(
        doc,
        "<ListMultipartUploadsResult><Bucket>lake</Bucket>"
        + "<MaxUploads>1000</MaxUploads><IsTruncated>false</IsTruncated>"
        + "</ListMultipartUploadsResult>",
    )
    var back = S3ListMultipartUploadsOutput.from_aws_xml(parse_xml(doc))
    assert_equal(back.max_uploads.value(), Int32(1000))
    assert_false(back.is_truncated.value())
    assert_false(Bool(back.uploads))
    assert_false(Bool(back.common_prefixes))
    assert_false(Bool(back.key_marker))


# ---- UploadPartCopy ----------------------------------------------------------


def test_upload_part_copy_output_written_and_read_back() raises:
    var result = S3CopyPartResult()
    result.set_e_tag(String('"b0c6f0e7e054ab8fa2536a2677f8734d"'))
    result.set_last_modified(_T)
    result.set_checksum_crc32(String("L8IwAg=="))
    var out = S3UploadPartCopyOutput()
    out.set_copy_part_result(result^)
    # Headers on the wire, never body elements.
    out.set_copy_source_version_id(String("v1"))
    out.set_server_side_encryption(String("AES256"))

    var doc = _part_copy_doc(out)
    assert_equal(
        doc,
        String("<UploadPartCopyOutput><CopyPartResult>")
        + '<ETag>"b0c6f0e7e054ab8fa2536a2677f8734d"</ETag>'
        + "<LastModified>"
        + _T_TEXT
        + "</LastModified><ChecksumCRC32>L8IwAg==</ChecksumCRC32>"
        + "</CopyPartResult></UploadPartCopyOutput>",
    )

    var back = S3UploadPartCopyOutput.from_aws_xml(parse_xml(doc))
    var got = back.copy_part_result.value().copy()
    assert_equal(got.e_tag.value(), '"b0c6f0e7e054ab8fa2536a2677f8734d"')
    assert_equal(got.last_modified.value(), _T)
    assert_equal(got.checksum_crc32.value(), "L8IwAg==")
    assert_false(Bool(got.checksum_sha256))
    assert_false(Bool(back.copy_source_version_id))
    assert_false(Bool(back.server_side_encryption))


def test_upload_part_copy_output_without_result() raises:
    # No CopyPartResult set: no payload element is written or read.
    var doc = _part_copy_doc(S3UploadPartCopyOutput())
    assert_equal(doc, "<UploadPartCopyOutput/>")
    var back = S3UploadPartCopyOutput.from_aws_xml(parse_xml(doc))
    assert_false(Bool(back.copy_part_result))


def main() raises:
    test_list_parts_output_written_and_read_back()
    test_list_parts_output_unset_and_empty()
    test_list_parts_output_escapes_text()
    test_list_multipart_uploads_output_written_and_read_back()
    test_list_multipart_uploads_output_none()
    test_upload_part_copy_output_written_and_read_back()
    test_upload_part_copy_output_without_result()
    print("OK")
