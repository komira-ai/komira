# The SHA-256 checksum of the streamed PUT (stream.mojo, THE CHECKSUM): on
# the wire against scripted answers, and against komira's fake S3, which
# refuses a body whose `x-amz-checksum-sha256` or `x-amz-checksum-crc32` is
# not the body's own (400 BadDigest), as S3 does.
#
# The pieces are 1 MiB and a part 5 of them (5 MiB, S3's smallest). The
# checksums the tests compare against are the fake's own base64 SHA-256 and
# CRC-32 (komira_test_fake_s3), computed apart from the store's.

from std.memory import ArcPointer
from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import AwsCredential, FixedClock, StaticCredsSource
from crypto import hex_lower_array_32, sha256
from http_client.client import HttpClientConfig
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from komira_test_fake_s3 import FakeS3Connector, base64_crc32, base64_sha256
from objectstore.path import Path
from objectstore.refined_store import ChunkSink, ChunkSource
from objectstore.types import (
    STORE_ERR_BAD_DIGEST,
    STORE_ERR_INVALID_PART,
    STORE_ERR_MALFORMED,
    STORE_ERR_NOT_FOUND,
    STORE_ERR_PERMISSION_DENIED,
    StoreError,
    WritePrecondition,
)
from objectstore_s3 import (
    AddressingStyle,
    S3ConditionalStore,
    S3Config,
    S3StreamConfig,
    S3Store,
    S3Streams,
    s3_store_error,
    store_error_kind_from_message,
    store_error_kind_name,
)
from retry import Backoff, Jitter, RetryPolicy


comptime _T0 = 1790000000
comptime _MIB = 1024 * 1024
comptime _PART = 5 * _MIB
comptime _RT = BlockingRuntime[NoopSink]


def _reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_linux():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)


comptime _Cond = S3ConditionalStore[_RT, FakeS3Connector, StaticCredsSource, FixedClock]
comptime _Scripted = S3Store[_RT, ScriptedConnector, StaticCredsSource, FixedClock]
comptime _Streams = S3Streams[_RT, ScriptedConnector, FixedClock]
comptime _CREATED = "<InitiateMultipartUploadResult><UploadId>u1</UploadId></InitiateMultipartUploadResult>"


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
        streams=S3StreamConfig(piece_bytes=_MIB, read_pieces=2, part_pieces=5),
    )


def _creds() -> StaticCredsSource:
    return StaticCredsSource(
        AwsCredential(String("AKIDEXAMPLE"), String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"), String(""))
    )


def _mk_shared() raises -> FakeS3Connector:
    return FakeS3Connector.shared()


def _mk_recording() raises -> FakeS3Connector:
    return FakeS3Connector(record_writes=True)


def _mk_idle() raises -> ScriptedConnector:
    return ScriptedConnector()


def _store(bucket: String, mk: def () raises thin -> FakeS3Connector) raises -> _Cond:
    return _Cond.built(bucket, _config(), mk, _reactor(), HttpClientConfig.defaults(), _creds(), FixedClock(_T0))


def _pattern(n: Int, seed: Int) -> List[UInt8]:
    var out = List[UInt8](capacity=n)
    for i in range(n):
        out.append(UInt8((i * 7 + i // 1021 + seed) % 256))
    return out^


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _text(b: List[UInt8]) -> String:
    return String(unsafe_from_utf8=Span(b))


def _kind(e: Error) -> UInt8:
    return StoreError.kind_of(String(e))


def _same(got: List[UInt8], want: List[UInt8]) -> Bool:
    if len(got) != len(want):
        return False
    for i in range(len(got)):
        if got[i] != want[i]:
            return False
    return True


struct _Source(ChunkSource, Movable):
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


struct _Sink(ChunkSink, Movable):
    var bytes: List[UInt8]

    def __init__(out self):
        self.bytes = List[UInt8]()

    def take_chunk[o: Origin](mut self, chunk: Span[UInt8, o]) raises:
        self.bytes.extend(chunk)


def _read(store: _Cond, key: String) raises -> List[UInt8]:
    var sink = _Sink()
    _ = store.get_stream(Path.parse(key), None, 65536, sink)
    return sink.bytes.copy()


def _sha(data: List[UInt8]) -> Array[UInt8, 32]:
    return sha256(Span(data))


# ---- on the wire ------------------------------------------------------------


def _answer(status: Int, reason: String, body: String, headers: String = "") -> List[UInt8]:
    return _bytes(
        String("HTTP/1.1 ") + String(status) + " " + reason + "\r\nContent-Length: "
        + String(body.byte_length()) + "\r\nConnection: close\r\n" + headers + "\r\n" + body
    )


def _captured(var answer: List[UInt8], wire: ArcPointer[List[UInt8]]) -> ScriptedStream:
    return ScriptedStream.from_read_script_with_capture(answer^, wire)


def _header(wire: ArcPointer[List[UInt8]], name: String) -> String:
    """The value of the request header `name` (lower case) in `wire`, ""
    when the request does not carry it."""
    var sent = _text(wire[])
    var head = sent[byte = 0 : sent.find("\r\n\r\n").or_else(-1)]
    var lines = head.split("\r\n")
    for i in range(1, len(lines)):
        var line = String(lines[i])
        var colon = line.find(":").or_else(-1)
        if colon > 0 and String(line[byte=0:colon]).lower() == name:
            return String(String(line[byte = colon + 1 :]).strip())
    return String("")


def test_a_streamed_put_object_carries_the_sha256_of_its_body_and_no_crc32() raises:
    """One PutObject carries `x-amz-checksum-sha256` of the bytes it sends,
    and no CRC-32 of a body the request was built without."""
    var wire = ArcPointer(List[UInt8]())
    var c = ScriptedConnector.with_stream(_captured(_answer(200, "OK", "", 'ETag: "e1"\r\n'), wire))
    var store = _Scripted(_config(), _mk_idle, _reactor(), HttpClientConfig.defaults(), _creds(), FixedClock(_T0))
    var streams = _Streams(_config(), HttpClientConfig.defaults(), c^, _reactor(), FixedClock(_T0))
    var data = _pattern(_MIB + 17, 1)
    var body = _Source(data.copy())
    _ = streams.put(store, "b", "k", WritePrecondition.none(), 65536, body)
    assert_equal(_header(wire, "x-amz-checksum-sha256"), base64_sha256(data))
    assert_equal(_header(wire, "x-amz-checksum-crc32"), "")
    assert_equal(_header(wire, "x-amz-sdk-checksum-algorithm"), "")


def test_a_streamed_upload_names_sha256_and_each_part_carries_its_own() raises:
    """CreateMultipartUpload asks for SHA256, each UploadPart carries the
    SHA-256 of its bytes, and the completion names each part's."""
    var created = ArcPointer(List[UInt8]())
    var first = ArcPointer(List[UInt8]())
    var second = ArcPointer(List[UInt8]())
    var completed = ArcPointer(List[UInt8]())
    var c = ScriptedConnector.with_stream(_captured(_answer(200, "OK", _CREATED), created))
    c.arm_next(_captured(_answer(200, "OK", "", 'ETag: "p1"\r\n'), first))
    c.arm_next(_captured(_answer(200, "OK", "", 'ETag: "p2"\r\n'), second))
    c.arm_next(
        _captured(
            _answer(200, "OK", '<CompleteMultipartUploadResult><ETag>"m"</ETag></CompleteMultipartUploadResult>'),
            completed,
        )
    )
    var store = _Scripted(_config(), _mk_idle, _reactor(), HttpClientConfig.defaults(), _creds(), FixedClock(_T0))
    var streams = _Streams(_config(), HttpClientConfig.defaults(), c^, _reactor(), FixedClock(_T0))
    var data = _pattern(_PART + 3, 2)
    var body = _Source(data.copy())
    _ = streams.put(store, "b", "k", WritePrecondition.none(), 65536, body)
    assert_equal(_header(created, "x-amz-checksum-algorithm"), "SHA256")
    var head_bytes = List[UInt8]()
    head_bytes.extend(Span(data)[0:_PART])
    var tail_bytes = List[UInt8]()
    tail_bytes.extend(Span(data)[_PART:])
    assert_equal(_header(first, "x-amz-checksum-sha256"), base64_sha256(head_bytes))
    assert_equal(_header(second, "x-amz-checksum-sha256"), base64_sha256(tail_bytes))
    assert_equal(_header(first, "x-amz-checksum-crc32"), "")
    var doc = _text(completed[])
    assert_true(
        doc.find(String("<ChecksumSHA256>") + base64_sha256(head_bytes) + "</ChecksumSHA256>").or_else(-1) >= 0, doc
    )
    assert_true(
        doc.find(String("<ChecksumSHA256>") + base64_sha256(tail_bytes) + "</ChecksumSHA256>").or_else(-1) >= 0, doc
    )


def test_a_trait_upload_part_carries_no_checksum_header() raises:
    """`MultipartStore.upload_part` names its part by number and ETag only:
    it sends no checksum header, so none can name bytes it does not send."""
    var wire = ArcPointer(List[UInt8]())
    var c = ScriptedConnector.with_stream(_captured(_answer(200, "OK", "", 'ETag: "p1"\r\n'), wire))
    var store = _Scripted(_config(), _mk_idle, _reactor(), HttpClientConfig.defaults(), _creds(), FixedClock(_T0))
    var streams = _Streams(_config(), HttpClientConfig.defaults(), c^, _reactor(), FixedClock(_T0))
    var body = _Source(_pattern(1000, 3))
    assert_equal(streams.upload_part(store, "b", "k", "u1", 1, 4096, body), '"p1"')
    assert_equal(_header(wire, "x-amz-checksum-crc32"), "")
    assert_equal(_header(wire, "x-amz-checksum-sha256"), "")
    assert_equal(_header(wire, "x-amz-sdk-checksum-algorithm"), "")


# ---- against the fake ----------------------------------------------------------


def test_a_streamed_body_is_stored_whole_and_in_parts_under_its_checksums() raises:
    """The fake checks every checksum a request names against its bytes:
    one PutObject and a multipart upload of two parts both pass, and read
    back as the body."""
    var store = _store("sums", _mk_shared)
    var small = _pattern(70_000, 4)
    var body = _Source(small.copy())
    _ = store.put_stream(Path.parse("one"), WritePrecondition.none(), 4096, body)
    assert_true(_same(_read(store, "one"), small), "the PutObject's object is not the body")
    var large = _pattern(_PART + 5000, 5)
    var body2 = _Source(large.copy())
    _ = store.put_stream(Path.parse("two"), WritePrecondition.none(), 65536, body2)
    assert_true(_same(_read(store, "two"), large), "the upload's object is not the body")


def test_the_named_sha256_of_the_body_stores_it_whole_and_in_parts() raises:
    var store = _store("sums-named", _mk_shared)
    var small = _pattern(9000, 6)
    var body = _Source(small.copy())
    var meta = store.put_stream_sha256(Path.parse("one"), WritePrecondition.none(), 4096, body, _sha(small))
    assert_equal(meta.size, Int64(len(small)))
    assert_true(_same(_read(store, "one"), small), "the object is not the body")
    var large = _pattern(_PART + 1, 7)
    var body2 = _Source(large.copy())
    _ = store.put_stream_sha256(Path.parse("two"), WritePrecondition.none(), 65536, body2, _sha(large))
    assert_true(_same(_read(store, "two"), large), "the object is not the body")


def test_a_wrong_sha256_on_one_put_object_is_bad_digest_and_nothing_is_stored() raises:
    """S3 refuses the PutObject (400 BadDigest): BAD_DIGEST, no object."""
    var store = _store("sums-wrong", _mk_shared)
    var data = _pattern(5000, 8)
    var other = _pattern(5000, 9)
    var body = _Source(data.copy())
    try:
        _ = store.put_stream_sha256(Path.parse("k"), WritePrecondition.none(), 4096, body, _sha(other))
        raise Error("a body of another SHA-256 was stored")
    except e:
        assert_equal(
            String(e), "StoreError[BAD_DIGEST] PutObject s3://sums-wrong/k status=400 s3_code=BadDigest s3_message=fake"
        )
    try:
        _ = _read(store, "k")
        raise Error("a refused body left an object")
    except e:
        assert_equal(_kind(e), STORE_ERR_NOT_FOUND)


def test_a_wrong_sha256_on_an_upload_is_bad_digest_and_the_upload_aborted() raises:
    """S3 keeps no SHA-256 of an object of parts: the store hashes the body
    as it passes, refuses it before the completion and aborts the upload."""
    var store = _store("lake", _mk_recording)
    var data = _pattern(_PART + 100, 10)
    var named = _sha(_pattern(_PART + 100, 11))
    var body = _Source(data.copy())
    try:
        _ = store.put_stream_sha256(Path.parse("k"), WritePrecondition.none(), 65536, body, named)
        raise Error("a body of another SHA-256 was completed")
    except e:
        var hex_got = hex_lower_array_32(_sha(data))
        var hex_named = hex_lower_array_32(named)
        assert_equal(
            String(e),
            String("StoreError[BAD_DIGEST] PutObject s3://lake/k: the body's SHA-256 is ") + hex_got
            + ", not the " + hex_named + " it was named by; nothing was stored status=400",
        )
    var writes = _text(_read(store, "~fake/writes"))
    assert_true(writes.find("completed=0 aborted=1").or_else(-1) >= 0, writes)
    try:
        _ = _read(store, "k")
        raise Error("a refused body left an object")
    except e:
        assert_equal(_kind(e), STORE_ERR_NOT_FOUND)


# ---- the classification ------------------------------------------------------------


def test_bad_digest_and_invalid_part_answers_are_named_kinds() raises:
    assert_equal(
        String(s3_store_error("UploadPart", "b", "k", 400, "BadDigest", "m")),
        "StoreError[BAD_DIGEST] UploadPart s3://b/k status=400 s3_code=BadDigest s3_message=m",
    )
    assert_equal(
        _kind(s3_store_error("PutObject", "b", "k", 400, "XAmzContentChecksumMismatch", "m")),
        STORE_ERR_BAD_DIGEST,
    )
    assert_equal(
        String(s3_store_error("CompleteMultipartUpload", "b", "k", 400, "InvalidPart", "m")),
        "StoreError[INVALID_PART] CompleteMultipartUpload s3://b/k status=400 s3_code=InvalidPart s3_message=m",
    )
    assert_equal(
        _kind(s3_store_error("CompleteMultipartUpload", "b", "k", 400, "InvalidPartOrder", "m")),
        STORE_ERR_INVALID_PART,
    )
    # The same codes under another status, and another 400, keep their kinds.
    assert_equal(_kind(s3_store_error("PutObject", "b", "k", 400, "InvalidRequest", "m")), STORE_ERR_MALFORMED)
    assert_equal(_kind(s3_store_error("PutObject", "b", "k", 403, "BadDigest", "m")), STORE_ERR_PERMISSION_DENIED)
    assert_equal(store_error_kind_name(STORE_ERR_BAD_DIGEST), "BAD_DIGEST")
    assert_equal(store_error_kind_name(STORE_ERR_INVALID_PART), "INVALID_PART")
    assert_equal(store_error_kind_from_message("StoreError[BAD_DIGEST] x"), STORE_ERR_BAD_DIGEST)
    assert_equal(store_error_kind_from_message("StoreError[INVALID_PART] x"), STORE_ERR_INVALID_PART)


def test_the_fakes_checksums_are_the_published_values() raises:
    """The fake's CRC-32 and SHA-256 against their published values for
    "123456789" (CRC-32 0xCBF43926) and "abc" (SHA-256 ba7816bf...), so
    the fake's refusals are against the right sums."""
    assert_equal(base64_crc32(_bytes("123456789")), "y/Q5Jg==")
    assert_equal(base64_sha256(_bytes("abc")), "ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=")
    assert_equal(base64_crc32(List[UInt8]()), "AAAAAA==")


def main() raises:
    test_a_streamed_put_object_carries_the_sha256_of_its_body_and_no_crc32()
    test_a_streamed_upload_names_sha256_and_each_part_carries_its_own()
    test_a_trait_upload_part_carries_no_checksum_header()
    test_a_streamed_body_is_stored_whole_and_in_parts_under_its_checksums()
    test_the_named_sha256_of_the_body_stores_it_whole_and_in_parts()
    test_a_wrong_sha256_on_one_put_object_is_bad_digest_and_nothing_is_stored()
    test_a_wrong_sha256_on_an_upload_is_bad_digest_and_the_upload_aborted()
    test_bad_digest_and_invalid_part_answers_are_named_kinds()
    test_the_fakes_checksums_are_the_published_values()
    print("OK")
