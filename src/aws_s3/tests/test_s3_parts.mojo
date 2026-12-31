# The multipart operations an object store needs beyond the upload
# itself: ListParts (the parts of one upload, to resume it or to complete
# it with the ETags S3 holds), ListMultipartUploads (the uploads in a
# bucket, to find and abort the abandoned ones) and UploadPartCopy (a part
# copied from an existing object, server side). Each request is compared
# exactly with the wire form the Amazon S3 API Reference states for it,
# each response is written as the reference shows it and read field by
# field, and each verb is driven through the generated `S3Client` over
# http_core's ScriptedConnector (no socket) and over aws_core's
# AwsEchoConnector, whose answer names the request head as it reached the
# wire.
#
# The bucket is not in any built target: the endpoint ruleset puts it in
# the host or the endpoint's path (test_s3_endpoints), so a target starts
# at the key, or at `/` for the bucket-level ListMultipartUploads.
#
# None of the three carries a request checksum: their models name no
# checksum algorithm member, and UploadPartCopy has no body.
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_s3.aws_s3 import (
    S3_ENCODING_TYPE_URL,
    S3Client,
    S3EndpointConfig,
    S3ListMultipartUploadsRequest,
    S3ListPartsRequest,
    S3UploadPartCopyRequest,
    build_list_multipart_uploads_request,
    build_list_parts_request,
    build_upload_part_copy_request,
    parse_list_multipart_uploads_response,
    parse_list_parts_response,
    parse_upload_part_copy_response,
)
from aws_core import (
    AWS_ECHO_CODE,
    AwsCredential,
    AwsEchoConnector,
    AwsRequest,
    AwsResponse,
    StaticCredsSource,
    aws_rest_xml_error,
    s3_copy_source,
)
from http_client.client import HttpClientConfig
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from std.testing import assert_equal, assert_false, assert_raises, assert_true


comptime _Rt = BlockingRuntime[NoopSink]
comptime _NS = 'xmlns="http://s3.amazonaws.com/doc/2006-03-01/"'
comptime _UPLOAD_ID = "VXBsb2FkIElEIGZvciA2aWWpbmcncyBteS1tb3ZpZS5tMnRzIHVwbG9hZA"
# Thu, 01 Oct 2026 12:00:00 GMT
comptime _T = Float64(1790856000.0)
# Thu, 08 Oct 2026 00:00:00 GMT
comptime _ABORT = Float64(1791417600.0)


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _no_checksum(req: AwsRequest) raises:
    var names: List[String] = [
        "x-amz-sdk-checksum-algorithm",
        "x-amz-checksum-crc32",
        "x-amz-checksum-crc32c",
        "x-amz-checksum-crc64nvme",
        "x-amz-checksum-sha1",
        "x-amz-checksum-sha256",
        "Content-MD5",
    ]
    for i in range(len(names)):
        assert_false(req.has_header(names[i]), names[i])


# ---- ListParts: the request ----------------------------------------------------


def test_list_parts_request() raises:
    var input = S3ListPartsRequest(String("lake"), String("big.bin"), String(_UPLOAD_ID))
    input.set_max_parts(Int32(2))
    input.set_part_number_marker(Int32(1))
    var req = build_list_parts_request(input)
    assert_equal(req.method, "GET")
    # The members in the model's order, each value encoded.
    assert_equal(
        req.uri,
        "/big.bin?max-parts=2&part-number-marker=1&uploadId=" + String(_UPLOAD_ID),
    )
    assert_equal(len(req.header_names), 0)
    assert_equal(len(req.body), 0)
    _no_checksum(req)


def test_list_parts_request_bare_and_encoded() raises:
    # The first page names only the upload; an upload id and a key with
    # reserved characters are encoded, the key keeping its '/'.
    var req = build_list_parts_request(
        S3ListPartsRequest(String("lake"), String("dir/a b+c.bin"), String("a/b+c="))
    )
    assert_equal(req.uri, "/dir/a%20b%2Bc.bin?uploadId=a%2Fb%2Bc%3D")


def test_list_parts_request_refuses_an_empty_key() raises:
    # The model's Key has min length 1.
    with assert_raises(contains="S3ListPartsRequest.Key"):
        _ = build_list_parts_request(
            S3ListPartsRequest(String("lake"), String(""), String(_UPLOAD_ID))
        )


# ---- ListParts: the response ---------------------------------------------------


def test_list_parts_page() raises:
    var body = String(
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        + "<ListPartsResult "
        + _NS
        + ">\n"
        + "  <Bucket>lake</Bucket>\n"
        + "  <Key>big.bin</Key>\n"
        + "  <UploadId>"
        + _UPLOAD_ID
        + "</UploadId>\n"
        + "  <Initiator><ID>arn:aws:iam::111122223333:user/writer</ID>"
        + "<DisplayName>writer</DisplayName></Initiator>\n"
        + "  <Owner><ID>75aa57f09aa0c8caeab4f8c24e99d10f8e7faeebf76c078efc7c6caea54ba06a</ID>"
        + "<DisplayName>owner</DisplayName></Owner>\n"
        + "  <StorageClass>STANDARD</StorageClass>\n"
        + "  <PartNumberMarker>1</PartNumberMarker>\n"
        + "  <NextPartNumberMarker>3</NextPartNumberMarker>\n"
        + "  <MaxParts>2</MaxParts>\n"
        + "  <IsTruncated>true</IsTruncated>\n"
        + "  <Part>\n"
        + "    <PartNumber>2</PartNumber>\n"
        + "    <LastModified>2026-10-01T12:00:00.000Z</LastModified>\n"
        + "    <ETag>&quot;7778aef83f66abc1fa1e8477f296d394&quot;</ETag>\n"
        + "    <Size>10485760</Size>\n"
        + "  </Part>\n"
        + "  <Part>\n"
        + "    <PartNumber>3</PartNumber>\n"
        + "    <LastModified>2026-10-01T12:00:00.000Z</LastModified>\n"
        + '    <ETag>"aaaa18db4cc2f85cedef654fccc4a4d8"</ETag>\n'
        + "    <Size>5368709120</Size>\n"
        + "    <ChecksumCRC32>L8IwAg==</ChecksumCRC32>\n"
        + "  </Part>\n"
        + "</ListPartsResult>"
    )
    var resp = AwsResponse.of_text(200, body)
    resp.add_header(String("x-amz-abort-date"), String("Thu, 08 Oct 2026 00:00:00 GMT"))
    resp.add_header(String("x-amz-abort-rule-id"), String("abort-after-7-days"))
    var out = parse_list_parts_response(resp)
    assert_equal(out.bucket.value(), "lake")
    assert_equal(out.key.value(), "big.bin")
    assert_equal(out.upload_id.value(), _UPLOAD_ID)
    assert_equal(out.part_number_marker.value(), Int32(1))
    assert_equal(out.next_part_number_marker.value(), Int32(3))
    assert_equal(out.max_parts.value(), Int32(2))
    assert_true(out.is_truncated.value())
    assert_equal(out.storage_class.value(), "STANDARD")
    assert_equal(out.initiator.value().display_name.value(), "writer")
    assert_equal(out.initiator.value().id.value(), "arn:aws:iam::111122223333:user/writer")
    assert_equal(out.owner.value().display_name.value(), "owner")
    # The lifecycle rule that will abort the upload, from the headers.
    assert_equal(out.abort_date.value(), _ABORT)
    assert_equal(out.abort_rule_id.value(), "abort-after-7-days")
    # The flattened <Part> elements, in document order; an ETag reads the
    # same escaped or not.
    var parts = out.parts.value().copy()
    assert_equal(len(parts), 2)
    assert_equal(parts[0].part_number.value(), Int32(2))
    assert_equal(parts[0].last_modified.value(), _T)
    assert_equal(parts[0].e_tag.value(), '"7778aef83f66abc1fa1e8477f296d394"')
    assert_equal(parts[0].size.value(), Int64(10485760))
    assert_false(Bool(parts[0].checksum_crc32))
    assert_equal(parts[1].part_number.value(), Int32(3))
    assert_equal(parts[1].e_tag.value(), '"aaaa18db4cc2f85cedef654fccc4a4d8"')
    # A part above 4 GiB: Size is a 64-bit integer.
    assert_equal(parts[1].size.value(), Int64(5368709120))
    assert_equal(parts[1].checksum_crc32.value(), "L8IwAg==")


def test_list_parts_of_an_upload_with_no_parts() raises:
    # An upload begun and not yet written to: no <Part>, and the parts
    # member is unset rather than an empty list read from nothing.
    var body = String(
        "<ListPartsResult "
        + _NS
        + "><Bucket>lake</Bucket><Key>big.bin</Key><UploadId>u1</UploadId>"
        + "<PartNumberMarker>0</PartNumberMarker><MaxParts>1000</MaxParts>"
        + "<IsTruncated>false</IsTruncated></ListPartsResult>"
    )
    var out = parse_list_parts_response(AwsResponse.of_text(200, body))
    assert_false(out.is_truncated.value())
    assert_equal(out.part_number_marker.value(), Int32(0))
    assert_false(Bool(out.next_part_number_marker))
    assert_false(Bool(out.parts))
    assert_false(Bool(out.abort_date))


def test_list_parts_200_error_is_raised() raises:
    # A ListParts answer is an XML document, so a 200 whose body is an
    # <Error>, or is cut short, is raised as an HTTP 500 is.
    with assert_raises(contains="ListParts failed: HTTP 500 InternalError"):
        _ = parse_list_parts_response(
            AwsResponse.of_text(
                200, String("<Error><Code>InternalError</Code></Error>")
            )
        )
    with assert_raises(contains="ListParts failed: HTTP 500 "):
        _ = parse_list_parts_response(
            AwsResponse.of_text(200, String("<ListPartsResult><Bucket>la"))
        )


# ---- ListMultipartUploads: the request -----------------------------------------


def test_list_multipart_uploads_request() raises:
    var input = S3ListMultipartUploadsRequest(String("lake"))
    input.set_delimiter(String("/"))
    input.set_encoding_type(String(S3_ENCODING_TYPE_URL))
    input.set_key_marker(String("data/a.bin"))
    input.set_max_uploads(Int32(2))
    input.set_prefix(String("data/"))
    input.set_upload_id_marker(String("u/1"))
    var req = build_list_multipart_uploads_request(input)
    assert_equal(req.method, "GET")
    # `uploads` first, as the operation's literal query (a key with no
    # value), then the members in the model's order, each encoded.
    assert_equal(
        req.uri,
        "/?uploads&delimiter=%2F&encoding-type=url&key-marker=data%2Fa.bin"
        + "&max-uploads=2&prefix=data%2F&upload-id-marker=u%2F1",
    )
    assert_equal(len(req.header_names), 0)
    assert_equal(len(req.body), 0)
    _no_checksum(req)


def test_list_multipart_uploads_request_bare() raises:
    var req = build_list_multipart_uploads_request(
        S3ListMultipartUploadsRequest(String("lake"))
    )
    assert_equal(req.uri, "/?uploads")


# ---- ListMultipartUploads: the response ----------------------------------------


def test_list_multipart_uploads_page() raises:
    var body = String(
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        + "<ListMultipartUploadsResult "
        + _NS
        + ">\n"
        + "  <Bucket>lake</Bucket>\n"
        + "  <KeyMarker></KeyMarker>\n"
        + "  <UploadIdMarker></UploadIdMarker>\n"
        + "  <NextKeyMarker>data%2Fb.bin</NextKeyMarker>\n"
        + "  <NextUploadIdMarker>u2</NextUploadIdMarker>\n"
        + "  <Prefix>data%2F</Prefix>\n"
        + "  <Delimiter>%2F</Delimiter>\n"
        + "  <EncodingType>url</EncodingType>\n"
        + "  <MaxUploads>2</MaxUploads>\n"
        + "  <IsTruncated>true</IsTruncated>\n"
        + "  <Upload>\n"
        + "    <Key>data%2Fa%20b.bin</Key>\n"
        + "    <UploadId>u1</UploadId>\n"
        + "    <Initiator><ID>arn:aws:iam::111122223333:user/writer</ID>"
        + "<DisplayName>writer</DisplayName></Initiator>\n"
        + "    <Owner><DisplayName>owner</DisplayName>"
        + "<ID>75aa57f09aa0c8caeab4f8c24e99d10f8e7faeebf76c078efc7c6caea54ba06a</ID></Owner>\n"
        + "    <StorageClass>STANDARD</StorageClass>\n"
        + "    <Initiated>2026-10-01T12:00:00.000Z</Initiated>\n"
        + "  </Upload>\n"
        + "  <Upload>\n"
        + "    <Key>data%2Fb.bin</Key>\n"
        + "    <UploadId>u2</UploadId>\n"
        + "    <Initiated>2026-10-01T12:00:00.000Z</Initiated>\n"
        + "  </Upload>\n"
        + "  <CommonPrefixes><Prefix>data%2Fyear%3D2026%2F</Prefix></CommonPrefixes>\n"
        + "</ListMultipartUploadsResult>"
    )
    var out = parse_list_multipart_uploads_response(AwsResponse.of_text(200, body))
    assert_equal(out.bucket.value(), "lake")
    # An empty marker element reads as the empty string, not as unset.
    assert_equal(out.key_marker.value(), "")
    assert_equal(out.upload_id_marker.value(), "")
    assert_equal(out.next_upload_id_marker.value(), "u2")
    assert_equal(out.max_uploads.value(), Int32(2))
    assert_true(out.is_truncated.value())
    assert_equal(out.encoding_type.value(), "url")
    # With encoding-type=url the keys, prefixes, markers and delimiter
    # arrive URL-encoded and are read as sent: decoding is the caller's.
    assert_equal(out.next_key_marker.value(), "data%2Fb.bin")
    assert_equal(out.prefix.value(), "data%2F")
    assert_equal(out.delimiter.value(), "%2F")
    var uploads = out.uploads.value().copy()
    assert_equal(len(uploads), 2)
    assert_equal(uploads[0].key.value(), "data%2Fa%20b.bin")
    assert_equal(uploads[0].upload_id.value(), "u1")
    assert_equal(uploads[0].initiated.value(), _T)
    assert_equal(uploads[0].storage_class.value(), "STANDARD")
    assert_equal(uploads[0].initiator.value().display_name.value(), "writer")
    assert_equal(
        uploads[0].owner.value().id.value(),
        "75aa57f09aa0c8caeab4f8c24e99d10f8e7faeebf76c078efc7c6caea54ba06a",
    )
    assert_equal(uploads[1].key.value(), "data%2Fb.bin")
    assert_equal(uploads[1].upload_id.value(), "u2")
    assert_false(Bool(uploads[1].initiator))
    var prefixes = out.common_prefixes.value().copy()
    assert_equal(len(prefixes), 1)
    assert_equal(prefixes[0].prefix.value(), "data%2Fyear%3D2026%2F")


def test_list_multipart_uploads_none() raises:
    var body = String(
        "<ListMultipartUploadsResult "
        + _NS
        + "><Bucket>lake</Bucket><KeyMarker></KeyMarker>"
        + "<UploadIdMarker></UploadIdMarker><MaxUploads>1000</MaxUploads>"
        + "<IsTruncated>false</IsTruncated></ListMultipartUploadsResult>"
    )
    var out = parse_list_multipart_uploads_response(AwsResponse.of_text(200, body))
    assert_false(out.is_truncated.value())
    assert_equal(out.max_uploads.value(), Int32(1000))
    assert_false(Bool(out.uploads))
    assert_false(Bool(out.common_prefixes))
    assert_false(Bool(out.next_key_marker))


def test_list_multipart_uploads_200_error_is_raised() raises:
    with assert_raises(contains="ListMultipartUploads failed: HTTP 500 SlowDown"):
        _ = parse_list_multipart_uploads_response(
            AwsResponse.of_text(
                200,
                String(
                    "<Error><Code>SlowDown</Code><Message>Please reduce your"
                    " request rate.</Message></Error>"
                ),
            )
        )


# ---- UploadPartCopy: the request -----------------------------------------------


def test_upload_part_copy_request() raises:
    var source = s3_copy_source(String("src-bucket"), String("in/a b+c.bin"))
    var input = S3UploadPartCopyRequest(
        String("lake"), source, String("big.bin"), Int32(2), String(_UPLOAD_ID)
    )
    input.set_copy_source_range(String("bytes=5242880-10485759"))
    input.set_copy_source_if_match(String('"9b2cf535f27731c974343645a3985328"'))
    var req = build_upload_part_copy_request(input)
    assert_equal(req.method, "PUT")
    assert_equal(
        req.uri,
        "/big.bin?partNumber=2&uploadId=" + String(_UPLOAD_ID),
    )
    assert_equal(
        req.header(String("x-amz-copy-source")), "src-bucket/in/a%20b%2Bc.bin"
    )
    assert_equal(
        req.header(String("x-amz-copy-source-range")), "bytes=5242880-10485759"
    )
    assert_equal(
        req.header(String("x-amz-copy-source-if-match")),
        '"9b2cf535f27731c974343645a3985328"',
    )
    assert_equal(len(req.header_names), 3)
    # The part's bytes are S3's to copy: no body, so no request checksum.
    assert_equal(len(req.body), 0)
    _no_checksum(req)


def test_upload_part_copy_request_whole_source() raises:
    # Without a range the whole source is the part; only the source is
    # named. A version of the source rides in the header's query.
    var source = s3_copy_source(
        String("src-bucket"), String("k"), Optional[String](String("v1"))
    )
    var req = build_upload_part_copy_request(
        S3UploadPartCopyRequest(
            String("lake"), source, String("big.bin"), Int32(10000), String("u1")
        )
    )
    assert_equal(req.uri, "/big.bin?partNumber=10000&uploadId=u1")
    assert_equal(req.header(String("x-amz-copy-source")), "src-bucket/k?versionId=v1")
    assert_equal(len(req.header_names), 1)


def test_upload_part_copy_refuses_an_empty_key() raises:
    with assert_raises(contains="S3UploadPartCopyRequest.Key"):
        _ = build_upload_part_copy_request(
            S3UploadPartCopyRequest(
                String("lake"),
                s3_copy_source(String("src-bucket"), String("k")),
                String(""),
                Int32(1),
                String("u1"),
            )
        )


# ---- UploadPartCopy: the response ----------------------------------------------


def test_upload_part_copy_response() raises:
    var body = String(
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        + "<CopyPartResult "
        + _NS
        + ">"
        + "<LastModified>2026-10-01T12:00:00.000Z</LastModified>"
        + "<ETag>&quot;b0c6f0e7e054ab8fa2536a2677f8734d&quot;</ETag>"
        + "</CopyPartResult>"
    )
    var resp = AwsResponse.of_text(200, body)
    resp.add_header(String("x-amz-copy-source-version-id"), String("v1"))
    resp.add_header(String("x-amz-server-side-encryption"), String("AES256"))
    var out = parse_upload_part_copy_response(resp)
    var result = out.copy_part_result.value().copy()
    assert_equal(result.e_tag.value(), '"b0c6f0e7e054ab8fa2536a2677f8734d"')
    assert_equal(result.last_modified.value(), _T)
    assert_false(Bool(result.checksum_crc32))
    assert_equal(out.copy_source_version_id.value(), "v1")
    assert_equal(out.server_side_encryption.value(), "AES256")


def test_upload_part_copy_200_error_is_raised() raises:
    # S3 answers a part copy 200 before it has copied, and an error found
    # while copying is the body (the UploadPartCopy API reference): it is
    # raised as an HTTP 500 is, never read as a part with no ETag.
    var body = String(
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        + "<Error><Code>InternalError</Code>"
        + "<Message>We encountered an internal error. Please try again.</Message>"
        + "</Error>"
    )
    with assert_raises(
        contains=(
            "UploadPartCopy failed: HTTP 500 InternalError"
            " We encountered an internal error. Please try again."
        )
    ):
        _ = parse_upload_part_copy_response(AwsResponse.of_text(200, body))


def test_upload_part_copy_errors() raises:
    # The errors a copy of a part is answered with, in S3's document form:
    # the source changed (412), the range is outside the source (416), the
    # upload is gone (404).
    var statuses: List[Int] = [412, 416, 404]
    var codes: List[String] = [
        "PreconditionFailed",
        "InvalidRange",
        "NoSuchUpload",
    ]
    for i in range(len(codes)):
        var info = aws_rest_xml_error(
            AwsResponse.of_text(
                statuses[i],
                "<Error><Code>" + codes[i] + "</Code><Message>m</Message></Error>",
            )
        )
        assert_equal(info.status, statuses[i], codes[i])
        assert_equal(info.code, codes[i])


# ---- the client ----------------------------------------------------------------


def _answer(status: Int, reason: String, body: String, headers: String = "") -> ScriptedStream:
    """S3's answer, closing the connection after it."""
    return ScriptedStream.from_read_script(
        _bytes(
            String("HTTP/1.1 ")
            + String(status)
            + " "
            + reason
            + "\r\nContent-Length: "
            + String(body.byte_length())
            + "\r\nConnection: close\r\nx-amz-request-id: 4442587FB7D0A2F9\r\n"
            + headers
            + "\r\n"
            + body
        )
    )


def _config() -> S3EndpointConfig:
    var config = S3EndpointConfig()
    config.endpoint = Optional[String](String("http://127.0.0.1:9000"))
    config.force_path_style = Optional[Bool](True)
    return config^


def _creds() -> StaticCredsSource:
    return StaticCredsSource(
        AwsCredential(
            String("AKIDEXAMPLE"),
            String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"),
            String(""),
        )
    )


comptime _Client = S3Client[ScriptedConnector, StaticCredsSource]


def _client(
    mk: def () raises thin -> ScriptedConnector, var creds: StaticCredsSource
) raises -> _Client:
    return _Client(
        mk, HttpClientConfig.defaults(), creds^, String("us-east-1"), _config()
    )


def _mk_parts_page_1() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(
        _answer(
            200,
            "OK",
            String("<ListPartsResult ")
            + _NS
            + "><Bucket>lake</Bucket><Key>big.bin</Key><UploadId>u1</UploadId>"
            + "<PartNumberMarker>0</PartNumberMarker>"
            + "<NextPartNumberMarker>1</NextPartNumberMarker>"
            + "<MaxParts>1</MaxParts><IsTruncated>true</IsTruncated>"
            + "<Part><PartNumber>1</PartNumber><ETag>&quot;e1&quot;</ETag>"
            + "<Size>5242880</Size></Part></ListPartsResult>",
        )
    )


def _mk_parts_page_2() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(
        _answer(
            200,
            "OK",
            String("<ListPartsResult ")
            + _NS
            + "><Bucket>lake</Bucket><Key>big.bin</Key><UploadId>u1</UploadId>"
            + "<PartNumberMarker>1</PartNumberMarker>"
            + "<MaxParts>1</MaxParts><IsTruncated>false</IsTruncated>"
            + "<Part><PartNumber>2</PartNumber><ETag>&quot;e2&quot;</ETag>"
            + "<Size>7</Size></Part></ListPartsResult>",
        )
    )


def _mk_uploads() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(
        _answer(
            200,
            "OK",
            String("<ListMultipartUploadsResult ")
            + _NS
            + "><Bucket>lake</Bucket><MaxUploads>1000</MaxUploads>"
            + "<IsTruncated>false</IsTruncated>"
            + "<Upload><Key>big.bin</Key><UploadId>u1</UploadId>"
            + "<Initiated>2026-10-01T12:00:00.000Z</Initiated></Upload>"
            + "</ListMultipartUploadsResult>",
        )
    )


def _mk_part_copy() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(
        _answer(
            200,
            "OK",
            String("<CopyPartResult ")
            + _NS
            + "><LastModified>2026-10-01T12:00:00.000Z</LastModified>"
            + "<ETag>&quot;e3&quot;</ETag></CopyPartResult>",
        )
    )


def _mk_list_parts_404() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(
        _answer(
            404,
            "Not Found",
            "<Error><Code>NoSuchUpload</Code><Message>The specified upload does"
            " not exist.</Message></Error>",
        )
    )


def test_list_parts_two_pages() raises:
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var first = _client(_mk_parts_page_1, _creds())
    var input = S3ListPartsRequest(String("lake"), String("big.bin"), String("u1"))
    input.set_max_parts(Int32(1))
    var page = first.list_parts[_Rt](input, rt.reactor())
    assert_true(page.is_truncated.value())
    assert_equal(page.parts.value()[0].e_tag.value(), '"e1"')
    var marker = page.next_part_number_marker.value()
    assert_equal(marker, Int32(1))
    # The next page, asked for from the marker the first one gave.
    var second = _client(_mk_parts_page_2, first^.into_creds_source())
    input.set_part_number_marker(marker)
    var last = second.list_parts[_Rt](input, rt.reactor())
    assert_false(last.is_truncated.value())
    assert_false(Bool(last.next_part_number_marker))
    assert_equal(last.parts.value()[0].part_number.value(), Int32(2))
    assert_equal(last.parts.value()[0].size.value(), Int64(7))


def test_list_parts_of_a_gone_upload_is_404() raises:
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var client = _client(_mk_list_parts_404, _creds())
    with assert_raises(contains="ListParts failed: HTTP 404 NoSuchUpload"):
        _ = client.list_parts[_Rt](
            S3ListPartsRequest(String("lake"), String("big.bin"), String("u1")),
            rt.reactor(),
        )


def test_list_multipart_uploads_verb() raises:
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var client = _client(_mk_uploads, _creds())
    var out = client.list_multipart_uploads[_Rt](S3ListMultipartUploadsRequest(String("lake")), rt.reactor())
    assert_false(out.is_truncated.value())
    var uploads = out.uploads.value().copy()
    assert_equal(len(uploads), 1)
    assert_equal(uploads[0].key.value(), "big.bin")
    assert_equal(uploads[0].upload_id.value(), "u1")


def test_upload_part_copy_verb() raises:
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var client = _client(_mk_part_copy, _creds())
    var out = client.upload_part_copy[_Rt](
        S3UploadPartCopyRequest(
            String("lake"),
            s3_copy_source(String("lake"), String("a")),
            String("big.bin"),
            Int32(1),
            String("u1"),
        ),
        rt.reactor(),
    )
    assert_equal(out.copy_part_result.value().e_tag.value(), '"e3"')


comptime _Echo = S3Client[AwsEchoConnector, StaticCredsSource]


def _mk_echo() raises -> AwsEchoConnector:
    return AwsEchoConnector.xml()


def _echo() raises -> _Echo:
    return _Echo(
        _mk_echo, HttpClientConfig.defaults(), _creds(), String("us-east-1"), _config()
    )


def _wire(e: Error) raises -> String:
    """The request head an echo answered with, lower-cased."""
    var text = String(e)
    var marker = String("failed: HTTP 400 ") + AWS_ECHO_CODE + " "
    var at = text.find(marker).or_else(-1)
    if at < 0:
        raise Error("not the echo's answer: " + text)
    return String(text[byte = at + marker.byte_length() : text.byte_length()]).lower()


def _check(wire: String, line: String, *wants: String) raises:
    """`wire` starts with the request line `line` and holds every header
    line of `wants`, and what every S3 request carries: the endpoint's
    Host and a SigV4 signature scoped to us-east-1 and s3."""
    assert_true(wire.startswith(line.lower() + " | "), line + " is not the start of " + wire)
    var all = List[String]()
    for w in wants:
        all.append(w)
    all.append(String("host: 127.0.0.1:9000"))
    all.append(String("/us-east-1/s3/aws4_request, signedheaders="))
    all.append(String("x-amz-content-sha256: "))
    for i in range(len(all)):
        assert_true(wire.find(all[i].lower()).or_else(-1) >= 0, all[i] + " is not in " + wire)


def test_parts_verbs_on_the_wire() raises:
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var client = _echo()
    var parts = S3ListPartsRequest(String("lake"), String("big.bin"), String("u1"))
    parts.set_part_number_marker(Int32(5))
    try:
        _ = client.list_parts[_Rt](parts, rt.reactor())
        raise Error("the echo answered ListParts with a success")
    except e:
        _check(
            _wire(e),
            "GET /lake/big.bin?part-number-marker=5&uploadId=u1 HTTP/1.1",
        )
    try:
        _ = client.list_multipart_uploads[_Rt](S3ListMultipartUploadsRequest(String("lake")), rt.reactor())
        raise Error("the echo answered ListMultipartUploads with a success")
    except e:
        _check(_wire(e), "GET /lake?uploads HTTP/1.1")
    var copy = S3UploadPartCopyRequest(
        String("lake"),
        s3_copy_source(String("lake"), String("a")),
        String("big.bin"),
        Int32(2),
        String("u1"),
    )
    copy.set_copy_source_range(String("bytes=0-5242879"))
    try:
        _ = client.upload_part_copy[_Rt](copy, rt.reactor())
        raise Error("the echo answered UploadPartCopy with a success")
    except e:
        _check(
            _wire(e),
            "PUT /lake/big.bin?partNumber=2&uploadId=u1 HTTP/1.1",
            "x-amz-copy-source: lake/a",
            "x-amz-copy-source-range: bytes=0-5242879",
        )


def main() raises:
    test_list_parts_request()
    test_list_parts_request_bare_and_encoded()
    test_list_parts_request_refuses_an_empty_key()
    test_list_parts_page()
    test_list_parts_of_an_upload_with_no_parts()
    test_list_parts_200_error_is_raised()
    test_list_multipart_uploads_request()
    test_list_multipart_uploads_request_bare()
    test_list_multipart_uploads_page()
    test_list_multipart_uploads_none()
    test_list_multipart_uploads_200_error_is_raised()
    test_upload_part_copy_request()
    test_upload_part_copy_request_whole_source()
    test_upload_part_copy_refuses_an_empty_key()
    test_upload_part_copy_response()
    test_upload_part_copy_200_error_is_raised()
    test_upload_part_copy_errors()
    test_list_parts_two_pages()
    test_list_parts_of_a_gone_upload_is_404()
    test_list_multipart_uploads_verb()
    test_upload_part_copy_verb()
    test_parts_verbs_on_the_wire()
    print("OK")
