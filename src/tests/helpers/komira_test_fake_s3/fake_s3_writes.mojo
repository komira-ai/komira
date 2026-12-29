# The write verbs of komira_test_fake_s3's fake S3 that check what a
# request says of its bytes or of another object (fake_s3.mojo routes to
# them):
#
#   * Checksums. A request that carries `x-amz-checksum-sha256` or
#     `x-amz-checksum-crc32` is refused 400 BadDigest unless the base64 SHA-256
#     (the big-endian CRC-32) of its body is that value, and nothing is kept,
#     as S3 refuses it. An upload begun with `x-amz-checksum-algorithm:
#     SHA256` takes only parts that carry `x-amz-checksum-sha256` (400
#     InvalidRequest without one), and its completion must name each part's
#     checksum as `<ChecksumSHA256>` (400 InvalidPart otherwise). The CRC-32
#     here is the fake's own, not the client's.
#   * CopyObject (a PUT with `x-amz-copy-source`, `/<bucket>/<key>` or
#     `<bucket>/<key>`, URL-encoded) and UploadPartCopy (the same on a part,
#     with `x-amz-copy-source-range: bytes=a-b`): 404 NoSuchKey for no
#     source, 412 when `x-amz-copy-source-if-match` names another ETag, 400
#     InvalidRequest past `copy_limit` bytes, 400 InvalidRange for a range
#     outside the source. The answer is S3's XML: `CopyObjectResult` or
#     `CopyPartResult`, the ETag in the body.
#   * DeleteObjects (`POST /<bucket>?delete`): a `<Delete>` document of at
#     most 1000 keys (400 MalformedXML past that), which must carry a
#     checksum (400 InvalidRequest without one, as S3 asks for Content-MD5 or
#     an `x-amz-checksum-*`). Every key is deleted but `delete_refused`, which
#     the result names as an `<Error>` AccessDenied; `<Quiet>true</Quiet>`
#     leaves the deleted keys out of the result.
#   * DeleteObject with `If-Match`: 404 NoSuchKey for no object, 412 for
#     another ETag; the object is deleted only when it has that ETag.
from crypto import sha256
from encoding import base64_encode

from .fake_s3_state import (
    FakeS3State,
    _bytes,
    _error,
    _response,
    _sub,
    _xml_escape,
    _xml_text,
    unquote_plus,
)


comptime _MAX_DELETE_KEYS = 1000
"""The most keys one DeleteObjects names, S3's limit."""


@fieldwise_init
struct FakeS3Sums(Copyable, Movable):
    """What a request's headers say of the checksums of its body:
    `x-amz-checksum-sha256`, `x-amz-checksum-crc32` and
    `x-amz-checksum-algorithm`, "" for a header it does not carry."""

    var sha256: String
    var crc32: String
    var algorithm: String

    @staticmethod
    def none() -> FakeS3Sums:
        return FakeS3Sums(String(""), String(""), String(""))


def base64_sha256(bytes: List[UInt8]) -> String:
    """The base64 SHA-256 of `bytes`, as `x-amz-checksum-sha256` carries it."""
    var digest = sha256(Span(bytes))
    return base64_encode(Span(digest))


def _crc32(bytes: List[UInt8]) -> UInt32:
    """The CRC-32 (IEEE 802.3, reflected) of `bytes`, bit by bit."""
    var crc = UInt32(0xFFFFFFFF)
    for i in range(len(bytes)):
        crc ^= UInt32(bytes[i])
        for _ in range(8):
            if (crc & UInt32(1)) != UInt32(0):
                crc = (crc >> UInt32(1)) ^ UInt32(0xEDB88320)
            else:
                crc = crc >> UInt32(1)
    return crc ^ UInt32(0xFFFFFFFF)


def base64_crc32(bytes: List[UInt8]) -> String:
    """The base64 of the big-endian CRC-32 of `bytes`, as
    `x-amz-checksum-crc32` carries it."""
    var crc = _crc32(bytes)
    var be = List[UInt8]()
    be.append(UInt8((crc >> UInt32(24)) & UInt32(0xFF)))
    be.append(UInt8((crc >> UInt32(16)) & UInt32(0xFF)))
    be.append(UInt8((crc >> UInt32(8)) & UInt32(0xFF)))
    be.append(UInt8(crc & UInt32(0xFF)))
    return base64_encode(Span(be))


def refused_checksum(sums: FakeS3Sums, body: List[UInt8]) -> Optional[List[UInt8]]:
    """400 BadDigest when a checksum `sums` names is not the body's, None
    when every one named is (or none is)."""
    if sums.sha256.byte_length() > 0 and sums.sha256 != base64_sha256(body):
        return _error(400, "Bad Request", "BadDigest", False)
    if sums.crc32.byte_length() > 0 and sums.crc32 != base64_crc32(body):
        return _error(400, "Bad Request", "BadDigest", False)
    return None


def _source_name(source: String) raises -> String:
    """The `<bucket>/<key>` an `x-amz-copy-source` names: a leading `/`
    dropped, the rest URL-decoded, a `?versionId=` cut off."""
    var s = source
    if s.startswith("/"):
        s = _sub(s, 1, s.byte_length())
    var q = s.find("?").or_else(-1)
    if q >= 0:
        s = _sub(s, 0, q)
    return unquote_plus(s.replace("+", "%2B"))


def _copied_source(
    st: FakeS3State, source: String, source_if_match: String
) raises -> Tuple[Int, Optional[List[UInt8]]]:
    """The index of the source a copy names, or the answer that refuses
    the copy for it."""
    var at = st.find(_source_name(source))
    if at < 0:
        return (-1, Optional[List[UInt8]](_error(404, "Not Found", "NoSuchKey", False)))
    if source_if_match.byte_length() > 0 and st.etags[at] != source_if_match:
        return (-1, Optional[List[UInt8]](_error(412, "Precondition Failed", "PreconditionFailed", False)))
    return (at, Optional[List[UInt8]](None))


def copy_object(
    mut st: FakeS3State, name: String, source: String, source_if_match: String
) raises -> List[UInt8]:
    """CopyObject of `source` to `name` (module header)."""
    var found = _copied_source(st, source, source_if_match)
    if found[1]:
        return found[1].value().copy()
    var at = found[0]
    if st.copy_limit >= 0 and len(st.bodies[at]) > st.copy_limit:
        return _error(400, "Bad Request", "InvalidRequest", False)
    var body = st.bodies[at].copy()
    var meta = st.metas[at]
    var content_type = st.types[at]
    var etag = st.put(name, body^, meta, content_type)
    st.puts += 1
    st.note_writes()
    return _response(
        200,
        "OK",
        "Content-Type: application/xml\r\n",
        _bytes(String("<CopyObjectResult><ETag>") + _xml_escape(etag) + "</ETag></CopyObjectResult>"),
        False,
    )


def upload_part_copy(
    mut st: FakeS3State,
    name: String,
    query: String,
    source: String,
    source_if_match: String,
    source_range: String,
) raises -> List[UInt8]:
    """UploadPartCopy of `source` (the bytes `source_range` names, all of
    it for "") as a part of the upload of `name` (module header)."""
    var id = st.open_upload(name, query)
    if id < 0:
        return _error(404, "Not Found", "NoSuchUpload", False)
    var found = _copied_source(st, source, source_if_match)
    if found[1]:
        return found[1].value().copy()
    var obj = st.bodies[found[0]].copy()
    var first = 0
    var last = len(obj) - 1
    if source_range.byte_length() > 0:
        var spec = _sub(source_range, 6, source_range.byte_length())
        var dash = spec.find("-").or_else(-1)
        first = Int(_sub(spec, 0, dash))
        last = Int(_sub(spec, dash + 1, spec.byte_length()))
        if first > last or last >= len(obj):
            return _error(400, "Bad Request", "InvalidRange", False)
    if st.copy_limit >= 0 and last + 1 - first > st.copy_limit:
        return _error(400, "Bad Request", "InvalidRequest", False)
    var part = List[UInt8]()
    part.extend(Span(obj)[first : last + 1])
    var number = Int(_query_number(query))
    var etag = String('"pc-') + String(id) + "-" + String(number) + '"'
    var sum = base64_sha256(part) if st.upload_sha256[id] else String("")
    st.part_upload.append(id)
    st.part_number.append(number)
    st.part_bodies.append(part^)
    st.part_etags.append(etag)
    st.part_sums.append(sum)
    var doc = String("<CopyPartResult><ETag>") + _xml_escape(etag) + "</ETag>"
    if sum.byte_length() > 0:
        doc += "<ChecksumSHA256>" + sum + "</ChecksumSHA256>"
    doc += "</CopyPartResult>"
    return _response(200, "OK", "Content-Type: application/xml\r\n", _bytes(doc), False)


def _query_number(query: String) -> String:
    """The `partNumber` of `query`, "" when it has none."""
    var parts = query.split("&")
    for i in range(len(parts)):
        var p = String(parts[i])
        if p.startswith("partNumber="):
            return _sub(p, 11, p.byte_length())
    return String("")


def _xml_unescape(s: String) -> String:
    """`s` with XML's five predefined entities decoded."""
    return (
        s.replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", '"')
        .replace("&apos;", "'")
        .replace("&amp;", "&")
    )


def delete_objects(
    mut st: FakeS3State, bucket: String, body: List[UInt8], sums: FakeS3Sums
) raises -> List[UInt8]:
    """DeleteObjects of the keys of `bucket` the `<Delete>` document in
    `body` names (module header)."""
    if sums.sha256.byte_length() == 0 and sums.crc32.byte_length() == 0:
        return _error(400, "Bad Request", "InvalidRequest", False)
    var refused = refused_checksum(sums, body)
    if refused:
        return refused.take()
    var doc = String(unsafe_from_utf8=Span(body))
    var quiet = _xml_text(doc, "Quiet") == "true"
    var listed = doc.split("<Object>")
    if len(listed) - 1 > _MAX_DELETE_KEYS:
        return _error(400, "Bad Request", "MalformedXML", False)
    var result = String('<DeleteResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">')
    for i in range(1, len(listed)):
        var key = _xml_unescape(_xml_text(String(listed[i]), "Key"))
        if key == st.delete_refused:
            result += (
                "<Error><Key>" + _xml_escape(key) + "</Key><Code>AccessDenied</Code>"
                + "<Message>fake</Message></Error>"
            )
            continue
        st.remove(bucket + "/" + key)
        st.deletes += 1
        if not quiet:
            result += "<Deleted><Key>" + _xml_escape(key) + "</Key></Deleted>"
    result += "</DeleteResult>"
    st.note_writes()
    return _response(200, "OK", "Content-Type: application/xml\r\n", _bytes(result), False)


def delete_object(mut st: FakeS3State, name: String, if_match: String) -> List[UInt8]:
    """DeleteObject of `name`, under `if_match` when it is set (module
    header). An absent object with no `if_match` is a success, as S3's."""
    var at = st.find(name)
    if if_match.byte_length() > 0:
        if at < 0:
            return _error(404, "Not Found", "NoSuchKey", False)
        if st.etags[at] != if_match:
            return _error(412, "Precondition Failed", "PreconditionFailed", False)
    st.remove(name)
    st.deletes += 1
    st.note_writes()
    return _response(204, "No Content", "", List[UInt8](), False)
