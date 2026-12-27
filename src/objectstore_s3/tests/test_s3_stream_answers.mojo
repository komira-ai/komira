# The streamed GET and PUT (stream.mojo) against scripted S3 answers: what
# each verb does with an answer S3 should not give, a failure to reach S3,
# the abort of an upload that fails after it was created, and the CRC-32
# each body carries on the wire (a PutObject's and each part's, the
# algorithm the upload is created with, and each part's in the completion).
# Each request
# dials a stream of its own (every answer closes its connection), so a test
# arms one answer per request, in order.

from std.memory import ArcPointer
from std.testing import assert_equal, assert_true

from aws_core import AwsCredential, FixedClock, StaticCredsSource, s3_checksum_crc32
from http_client.client import HttpClientConfig
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from objectstore.path import Path
from objectstore.refined_store import ChunkSink, ChunkSource
from objectstore.types import (
    GetRange,
    STORE_ERR_MALFORMED,
    STORE_ERR_TRANSPORT,
    StoreError,
    WritePrecondition,
)
from objectstore_s3 import AddressingStyle, S3ConditionalStore, S3Config, S3StreamConfig, S3Store, S3Streams
from objectstore_s3.stream import _PiecesBody
from retry import Backoff, Jitter, RetryPolicy


comptime _T0 = 1790000000
comptime _MIB = 1024 * 1024
comptime _PART = 5 * _MIB
comptime _Store = S3Store[ScriptedConnector, StaticCredsSource, FixedClock]
comptime _Streams = S3Streams[ScriptedConnector, FixedClock]


def _config() raises -> S3Config:
    return S3Config(
        "us-east-1",
        endpoint="http://127.0.0.1:9000",
        addressing=AddressingStyle.path(),
        retry=RetryPolicy(
            Backoff(initial_ms=1, multiplier=2.0, max_ms=2, jitter=Jitter.full()),
            max_attempts=3,
            deadline_ms=Int64(60_000),
        ),
        list_page_size=2,
        streams=S3StreamConfig(piece_bytes=_MIB, read_pieces=2, part_pieces=5),
    )


def _creds() -> StaticCredsSource:
    return StaticCredsSource(
        AwsCredential(String("AKIDEXAMPLE"), String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"), String(""))
    )


def _mk_idle() raises -> ScriptedConnector:
    """The store's own connector: the streamed verbs only sign through it."""
    return ScriptedConnector()


def _signer() raises -> _Store:
    return _Store(_config(), _mk_idle, HttpClientConfig.defaults(), _creds(), FixedClock(_T0))


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _text(b: List[UInt8]) -> String:
    return String(unsafe_from_utf8=Span(b))


def _raw(text: String) -> ScriptedStream:
    return ScriptedStream.from_read_script(_bytes(text))


def _answer(status: Int, reason: String, body: String, headers: String = "") -> ScriptedStream:
    """S3's answer, closing the connection after it."""
    return _raw(_answer_text(status, reason, body, headers))


def _answer_text(status: Int, reason: String, body: String, headers: String = "") -> String:
    return (
        String("HTTP/1.1 ")
        + String(status)
        + " "
        + reason
        + "\r\nContent-Length: "
        + String(body.byte_length())
        + "\r\nConnection: close\r\n"
        + headers
        + "\r\n"
        + body
    )


def _error(status: Int, reason: String, code: String) -> ScriptedStream:
    return _answer(
        status,
        reason,
        String("<Error><Code>") + code + "</Code><Message>m</Message></Error>",
        "Content-Type: application/xml\r\n",
    )


def _streams(var c: ScriptedConnector, cap: Int = -1) raises -> _Streams:
    var http = HttpClientConfig.defaults()
    if cap > 0:
        http.max_response_body_bytes = cap
    return _Streams(_config(), http, c^, FixedClock(_T0))


def _one(var s: ScriptedStream) -> ScriptedConnector:
    return ScriptedConnector.with_stream(s^)


struct _Sink(ChunkSink, Movable):
    var bytes: List[UInt8]

    def __init__(out self):
        self.bytes = List[UInt8]()

    def take_chunk[o: Origin](mut self, chunk: Span[UInt8, o]) raises:
        self.bytes.extend(chunk)


struct _Zeros(ChunkSource, Movable):
    """`n` zero bytes."""

    var left: Int

    def __init__(out self, n: Int):
        self.left = n

    def read_chunk[o: Origin[mut=True]](mut self, dst: Span[UInt8, o]) raises -> Int:
        var n = min(len(dst), self.left)
        for i in range(n):
            dst[i] = 0
        self.left -= n
        return n


def _get_error(var c: ScriptedConnector, r: Optional[GetRange]) raises -> String:
    var store = _signer()
    var streams = _streams(c^)
    var sink = _Sink()
    try:
        _ = streams.get(store, "b", "k", r, 4096, sink)
    except e:
        assert_equal(streams.read_window().held(), 0, "a failed read kept a piece")
        return String(e)
    return String("read: ") + _text(sink.bytes)


def _put_error(var c: ScriptedConnector, n: Int, cap: Int = -1) raises -> String:
    var store = _signer()
    var streams = _streams(c^, cap)
    var body = _Zeros(n)
    try:
        _ = streams.put(store, "b", "k", WritePrecondition.none(), 1 << 16, body)
    except e:
        return String(e)
    return String("written")


# ---- GET --------------------------------------------------------------------


def test_a_206_that_does_not_state_its_range_is_malformed() raises:
    var bad = _get_error(_one(_answer(206, "Partial Content", "012", "Content-Range: bytes x\r\n")), GetRange.bounded(0, 3))
    assert_equal(StoreError.kind_of(bad), STORE_ERR_MALFORMED, bad)
    assert_true(bad.startswith("StoreError[MALFORMED] GetObject s3://b/k: a 206 with a bad Content-Range: "), bad)
    var unknown = _get_error(
        _one(_answer(206, "Partial Content", "012", "Content-Range: bytes 0-2/*\r\n")), GetRange.bounded(0, 3)
    )
    assert_equal(unknown, "StoreError[MALFORMED] GetObject s3://b/k: a 206 that does not state the object's length")


def test_a_206_of_other_bytes_than_asked_is_malformed() raises:
    var e = _get_error(
        _one(_answer(206, "Partial Content", "012", "Content-Range: bytes 0-2/10\r\n")), GetRange.bounded(2, 5)
    )
    assert_equal(e, "StoreError[MALFORMED] GetObject s3://b/k: a 206 of bytes 0-2 for the window 2-5")


def test_a_body_shorter_than_its_range_is_malformed() raises:
    var e = _get_error(
        _one(_answer(206, "Partial Content", "01234", "Content-Range: bytes 0-9/10\r\n")), GetRange.bounded(0, 10)
    )
    assert_equal(e, "StoreError[MALFORMED] GetObject s3://b/k: the body ended after 5 of 10 bytes")


def test_a_200_to_a_ranged_get_is_cut_to_the_window() raises:
    var store = _signer()
    var streams = _streams(_one(_answer(200, "OK", "0123456789", 'ETag: "e"\r\n')))
    var sink = _Sink()
    var meta = streams.get(store, "b", "k", GetRange.bounded(2, 5), 2, sink)
    assert_equal(_text(sink.bytes), "234")
    assert_equal(meta.size, Int64(10))
    assert_equal(meta.etag, '"e"')


def test_a_200_without_a_length_is_malformed() raises:
    var e = _get_error(_one(_raw("HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n0123")), None)
    assert_equal(e, "StoreError[MALFORMED] GetObject s3://b/k: a 200 without a Content-Length")


def test_a_failure_to_reach_s3_or_read_its_body_is_transport() raises:
    var unsent = _get_error(ScriptedConnector(), None)
    assert_equal(StoreError.kind_of(unsent), STORE_ERR_TRANSPORT, unsent)
    assert_true(unsent.startswith("StoreError[TRANSPORT] GetObject s3://b/k: "), unsent)
    var cut = _get_error(_one(_raw("HTTP/1.1 200 OK\r\nContent-Length: 10\r\nConnection: close\r\n\r\n0123")), None)
    assert_equal(StoreError.kind_of(cut), STORE_ERR_TRANSPORT, cut)
    var unsent_put = _put_error(ScriptedConnector(), 3)
    assert_true(unsent_put.startswith("StoreError[TRANSPORT] PutObject s3://b/k: "), unsent_put)


def test_an_error_answer_is_raised_with_its_kind() raises:
    var e = _get_error(_one(_error(403, "Forbidden", "AccessDenied")), None)
    assert_equal(e, "StoreError[PERMISSION_DENIED] GetObject s3://b/k status=403 s3_code=AccessDenied s3_message=m")


# ---- PUT --------------------------------------------------------------------


def test_a_put_object_answered_without_an_etag_is_malformed() raises:
    var e = _put_error(_one(_answer(200, "OK", "")), 3)
    assert_equal(e, "StoreError[MALFORMED] PutObject s3://b/k: a success without an ETag")


def _upload(var first: ScriptedStream) -> ScriptedConnector:
    """A connector whose first answer is `first` (the CreateMultipartUpload
    of an upload of more than one part)."""
    return ScriptedConnector.with_stream(first^)


comptime _CREATED = "<InitiateMultipartUploadResult><UploadId>u1</UploadId></InitiateMultipartUploadResult>"


def test_a_create_answer_without_an_upload_id_or_too_long_is_malformed() raises:
    var none = _put_error(_upload(_answer(200, "OK", "<InitiateMultipartUploadResult/>")), _PART + 1)
    assert_equal(none, "StoreError[MALFORMED] CreateMultipartUpload s3://b/k: a success without an UploadId")
    var long = _put_error(_upload(_answer(200, "OK", _CREATED)), _PART + 1, cap=32)
    assert_equal(long, "StoreError[MALFORMED] CreateMultipartUpload s3://b/k: an answer longer than 32 bytes")
    var refused = _put_error(_upload(_error(403, "Forbidden", "AccessDenied")), _PART + 1)
    assert_equal(
        refused,
        "StoreError[PERMISSION_DENIED] CreateMultipartUpload s3://b/k status=403 s3_code=AccessDenied s3_message=m",
    )


def _aborted(wire: ArcPointer[List[UInt8]]) -> Bool:
    var sent = _text(wire[]).lower()
    return sent.startswith("delete /b/k?") and sent.find("uploadid=u1") >= 0


def test_a_failed_part_aborts_its_upload() raises:
    var wire = ArcPointer(List[UInt8]())
    var c = _upload(_answer(200, "OK", _CREATED))
    c.arm_next(_answer(200, "OK", ""))
    c.arm_next(ScriptedStream.from_read_script_with_capture(_bytes("HTTP/1.1 204 No Content\r\n\r\n"), wire))
    var e = _put_error(c^, _PART + 1)
    assert_equal(e, "StoreError[MALFORMED] UploadPart s3://b/k: a success without an ETag")
    assert_true(_aborted(wire), _text(wire[]))
    var wire2 = ArcPointer(List[UInt8]())
    var c2 = _upload(_answer(200, "OK", _CREATED))
    c2.arm_next(_error(403, "Forbidden", "AccessDenied"))
    c2.arm_next(ScriptedStream.from_read_script_with_capture(_bytes("HTTP/1.1 204 No Content\r\n\r\n"), wire2))
    var e2 = _put_error(c2^, _PART + 1)
    assert_equal(e2, "StoreError[PERMISSION_DENIED] UploadPart s3://b/k status=403 s3_code=AccessDenied s3_message=m")
    assert_true(_aborted(wire2), _text(wire2[]))


def test_a_completion_that_fails_after_its_200_aborts_its_upload() raises:
    var wire = ArcPointer(List[UInt8]())
    var c = _upload(_answer(200, "OK", _CREATED))
    c.arm_next(_answer(200, "OK", "", 'ETag: "p1"\r\n'))
    c.arm_next(_answer(200, "OK", "", 'ETag: "p2"\r\n'))
    c.arm_next(_answer(200, "OK", "<Error><Code>InternalError</Code><Message>m</Message></Error>"))
    c.arm_next(ScriptedStream.from_read_script_with_capture(_bytes("HTTP/1.1 204 No Content\r\n\r\n"), wire))
    var e = _put_error(c^, _PART + 1)
    assert_equal(
        e, "StoreError[TRANSPORT] CompleteMultipartUpload s3://b/k status=500 s3_code=InternalError s3_message=m"
    )
    assert_true(_aborted(wire), _text(wire[]))
    var c2 = _upload(_answer(200, "OK", _CREATED))
    c2.arm_next(_answer(200, "OK", "", 'ETag: "p1"\r\n'))
    c2.arm_next(_answer(200, "OK", "", 'ETag: "p2"\r\n'))
    c2.arm_next(_answer(200, "OK", "<CompleteMultipartUploadResult/>"))
    var e2 = _put_error(c2^, _PART + 1)
    assert_equal(e2, "StoreError[MALFORMED] CompleteMultipartUpload s3://b/k: a success without an ETag")


def test_an_abort_that_fails_does_not_hide_the_error() raises:
    var c = _upload(_answer(200, "OK", _CREATED))
    c.arm_next(_error(403, "Forbidden", "AccessDenied"))
    var e = _put_error(c^, _PART + 1)
    assert_equal(e, "StoreError[PERMISSION_DENIED] UploadPart s3://b/k status=403 s3_code=AccessDenied s3_message=m")


# ---- the checksum of each body sent ----------------------------------------------


struct _Held(ChunkSource, Movable):
    """`data`, read once."""

    var data: List[UInt8]
    var at: Int

    def __init__(out self, var data: List[UInt8]):
        self.data = data^
        self.at = 0

    def read_chunk[o: Origin[mut=True]](mut self, dst: Span[UInt8, o]) raises -> Int:
        var n = min(len(dst), len(self.data) - self.at)
        for i in range(n):
            dst[i] = self.data[self.at + i]
        self.at += n
        return n


def _pattern(n: Int) -> List[UInt8]:
    var out = List[UInt8](capacity=n)
    for i in range(n):
        out.append(UInt8((i * 31 + i // 257) % 256))
    return out^


def _captured(text: String, wire: ArcPointer[List[UInt8]]) -> ScriptedStream:
    """An answer whose request is kept in `wire`."""
    return ScriptedStream.from_read_script_with_capture(_bytes(text), wire)


def _header(wire: ArcPointer[List[UInt8]], name: String) -> String:
    """The value of the header `name` (lower-case) of the request in
    `wire`, "" when it has none."""
    ref sent = wire[]
    var end = len(sent)
    for i in range(len(sent) - 3):
        if sent[i] == 13 and sent[i + 1] == 10 and sent[i + 2] == 13 and sent[i + 3] == 10:
            end = i
            break
    var head = String(unsafe_from_utf8=Span(sent)[0:end])
    var at = head.lower().find(String("\r\n") + name + ":")
    if at < 0:
        return String("")
    var start = at + 3 + name.byte_length()
    var stop = head.find("\r\n", start)
    if stop < 0:
        stop = head.byte_length()
    return String(String(head[byte=start:stop]).strip())


def test_a_put_object_sends_the_crc32_of_its_body() raises:
    var wire = ArcPointer(List[UInt8]())
    var c = _one(_captured(_answer_text(200, "OK", "", 'ETag: "e"\r\n'), wire))
    var data = _pattern(2 * _MIB + 3)
    var body = _Held(data.copy())
    var store = _signer()
    var streams = _streams(c^)
    var meta = streams.put(store, "b", "k", WritePrecondition.none(), 1 << 16, body)
    assert_equal(meta.etag, '"e"')
    assert_equal(_header(wire, "x-amz-checksum-crc32"), s3_checksum_crc32(Span(data)))


def test_an_upload_is_made_with_crc32_and_its_completion_lists_each_parts() raises:
    var create = ArcPointer(List[UInt8]())
    var first = ArcPointer(List[UInt8]())
    var last = ArcPointer(List[UInt8]())
    var complete = ArcPointer(List[UInt8]())
    var c = ScriptedConnector.with_stream(_captured(_answer_text(200, "OK", _CREATED), create))
    c.arm_next(_captured(_answer_text(200, "OK", "", 'ETag: "p1"\r\n'), first))
    c.arm_next(_captured(_answer_text(200, "OK", "", 'ETag: "p2"\r\n'), last))
    c.arm_next(
        _captured(
            _answer_text(200, "OK", "<CompleteMultipartUploadResult><ETag>w</ETag></CompleteMultipartUploadResult>"),
            complete,
        )
    )
    var data = _pattern(_PART + 5)
    var body = _Held(data.copy())
    var store = _signer()
    var streams = _streams(c^)
    var meta = streams.put(store, "b", "k", WritePrecondition.none(), 1 << 16, body)
    assert_equal(meta.etag, "w")
    assert_equal(_header(create, "x-amz-checksum-algorithm"), "CRC32")
    var crc1 = s3_checksum_crc32(Span(data)[0:_PART])
    var crc2 = s3_checksum_crc32(Span(data)[_PART : _PART + 5])
    assert_equal(_header(first, "x-amz-checksum-crc32"), crc1)
    assert_equal(_header(last, "x-amz-checksum-crc32"), crc2)
    var doc = _text(complete[])
    assert_true(
        doc.find(String("</ETag><ChecksumCRC32>") + crc1 + "</ChecksumCRC32><PartNumber>1</PartNumber>") >= 0, doc
    )
    assert_true(
        doc.find(String("</ETag><ChecksumCRC32>") + crc2 + "</ChecksumCRC32><PartNumber>2</PartNumber>") >= 0, doc
    )


# ---- the listing and the pieces body ---------------------------------------------


def _mk_truncated() raises -> ScriptedConnector:
    return _one(
        _answer(
            200,
            "OK",
            "<ListBucketResult><IsTruncated>true</IsTruncated><Contents><Key>p/a</Key>"
            + "<Size>1</Size><ETag>&quot;e&quot;</ETag></Contents></ListBucketResult>",
        )
    )


def test_a_truncated_page_without_a_token_is_malformed() raises:
    var store = S3ConditionalStore[ScriptedConnector, StaticCredsSource, FixedClock](
        "b", _config(), _mk_truncated, HttpClientConfig.defaults(), _creds(), FixedClock(_T0)
    )
    try:
        _ = store.list_page(Path.parse("p/"), None, 5)
        raise Error("a truncated page without a token was a page")
    except e:
        assert_equal(
            String(e),
            "StoreError[MALFORMED] ListObjectsV2 s3://b/p/: a truncated page without a NextContinuationToken",
        )


def test_the_pieces_body_draws_the_held_bytes_and_rewinds() raises:
    var pieces = List[List[UInt8]]()
    pieces.append(_bytes("abcd"))
    pieces.append(_bytes("efgh"))
    var body = _PiecesBody(Span(pieces), 6)
    assert_equal(body.content_length(), 6)
    assert_true(body.replayable())
    var dst = List[UInt8](length=4, fill=0)
    assert_equal(body.read_chunk(Span(dst)), 4)
    assert_equal(_text(dst), "abcd")
    assert_equal(body.read_chunk(Span(dst)), 2)
    assert_equal(_text(dst), "efcd")
    assert_equal(body.read_chunk(Span(dst)), 0)
    body.rewind()
    assert_equal(body.read_chunk(Span(dst)), 4)
    assert_equal(_text(dst), "abcd")


def main() raises:
    test_a_206_that_does_not_state_its_range_is_malformed()
    test_a_206_of_other_bytes_than_asked_is_malformed()
    test_a_body_shorter_than_its_range_is_malformed()
    test_a_200_to_a_ranged_get_is_cut_to_the_window()
    test_a_200_without_a_length_is_malformed()
    test_a_failure_to_reach_s3_or_read_its_body_is_transport()
    test_an_error_answer_is_raised_with_its_kind()
    test_a_put_object_answered_without_an_etag_is_malformed()
    test_a_create_answer_without_an_upload_id_or_too_long_is_malformed()
    test_a_failed_part_aborts_its_upload()
    test_a_completion_that_fails_after_its_200_aborts_its_upload()
    test_an_abort_that_fails_does_not_hide_the_error()
    test_a_put_object_sends_the_crc32_of_its_body()
    test_an_upload_is_made_with_crc32_and_its_completion_lists_each_parts()
    test_a_truncated_page_without_a_token_is_malformed()
    test_the_pieces_body_draws_the_held_bytes_and_rewinds()
    print("OK")
