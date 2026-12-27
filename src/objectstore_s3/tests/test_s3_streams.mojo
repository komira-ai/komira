# The streamed GET and PUT (stream.mojo) against komira's fake S3: a body
# larger than the pieces passes through them, and what each verb sends
# and refuses. The fake holds each body to its checksum as S3 does, so a
# body sent with a checksum that is not its own is refused.
#
# The pieces are 1 MiB: a GET is read in 2 of them, a PUT drawn into 5 (a
# part of 5 MiB, S3's smallest). Most tests reach the process's shared fake
# (`FakeS3Connector.shared()`), each in a bucket of its own, so the store's
# buffered verbs and its streamed verbs see the same objects. The tests that
# count the write verbs use a recording fake of the streams' own
# (`record_writes`, read back as `~fake/writes` through `get_stream`).

from std.builtin.swap import swap
from std.testing import assert_equal, assert_true

from aws_core import AwsCredential, FixedClock, StaticCredsSource
from http_client.client import HttpClientConfig
from komira_test_fake_s3 import FakeS3Connector
from objectstore.path import Path
from objectstore.refined_store import ChunkSink, ChunkSource
from objectstore.types import (
    GetRange,
    STORE_ERR_ALREADY_EXISTS,
    STORE_ERR_CONFLICT,
    STORE_ERR_MALFORMED,
    STORE_ERR_NOT_FOUND,
    STORE_ERR_PRECONDITION,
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
)
from retry import Backoff, Jitter, RetryPolicy


comptime _T0 = 1790000000
comptime _MIB = 1024 * 1024
comptime _PART = 5 * _MIB
comptime _Cond = S3ConditionalStore[FakeS3Connector, StaticCredsSource, FixedClock]
comptime _Store = S3Store[FakeS3Connector, StaticCredsSource, FixedClock]
comptime _Streams = S3Streams[FakeS3Connector, FixedClock]


def _retry() raises -> RetryPolicy:
    return RetryPolicy(
        Backoff(initial_ms=1, multiplier=2.0, max_ms=2, jitter=Jitter.full()),
        max_attempts=3,
        deadline_ms=Int64(60_000),
    )


def _config(endpoint: String = "http://127.0.0.1:9000") raises -> S3Config:
    return S3Config(
        "us-east-1",
        endpoint=endpoint,
        addressing=AddressingStyle.path(),
        retry=_retry(),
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


def _mk_conflict() raises -> FakeS3Connector:
    return FakeS3Connector(conflicts=1, record_writes=True)


def _mk_plain() raises -> FakeS3Connector:
    return FakeS3Connector()


def _store(bucket: String, mk: def () raises thin -> FakeS3Connector) raises -> _Cond:
    return _Cond.built(bucket, _config(), mk, HttpClientConfig.defaults(), _creds(), FixedClock(_T0))


def _pattern(n: Int, seed: Int) -> List[UInt8]:
    var out = List[UInt8](capacity=n)
    for i in range(n):
        out.append(UInt8((i * 13 + i // 509 + seed) % 256))
    return out^


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _text(b: List[UInt8]) -> String:
    return String(unsafe_from_utf8=Span(b))


def _kind(e: Error) -> UInt8:
    return StoreError.kind_of(String(e))


struct _Source(ChunkSource, Movable):
    """`data`, read once; it fails after `fail_at` bytes (-1: never). With a
    probe on the fake a store writes to, it keeps the most bytes it had
    handed out beyond what the fake had received."""

    var data: List[UInt8]
    var at: Int
    var fail_at: Int
    var probe: Optional[FakeS3Connector]
    var base: Int
    var most_ahead: Int

    def __init__(out self, var data: List[UInt8], fail_at: Int = -1):
        self.data = data^
        self.at = 0
        self.fail_at = fail_at
        self.probe = None
        self.base = 0
        self.most_ahead = 0

    def watched(var self, var probe: FakeS3Connector) -> Self:
        self.base = probe.put_body_bytes()
        self.probe = Optional[FakeS3Connector](probe^)
        return self^

    def read_chunk[o: Origin[mut=True]](mut self, dst: Span[UInt8, o]) raises -> Int:
        if self.probe:
            var received = self.probe.value().put_body_bytes() - self.base
            self.most_ahead = max(self.most_ahead, self.at - received)
        if self.fail_at >= 0 and self.at >= self.fail_at:
            raise Error(String("the source failed after ") + String(self.at) + " bytes")
        var n = min(len(dst), len(self.data) - self.at)
        for i in range(n):
            dst[i] = self.data[self.at + i]
        self.at += n
        return n


struct _Sink(ChunkSink, Movable):
    """Keeps every chunk; refuses chunk `fail_at` (-1: none)."""

    var bytes: List[UInt8]
    var chunks: Int
    var largest: Int
    var fail_at: Int

    def __init__(out self, fail_at: Int = -1):
        self.bytes = List[UInt8]()
        self.chunks = 0
        self.largest = 0
        self.fail_at = fail_at

    def take_chunk[o: Origin](mut self, chunk: Span[UInt8, o]) raises:
        if self.chunks == self.fail_at:
            raise Error(String("the sink refused chunk ") + String(self.chunks))
        self.chunks += 1
        self.largest = max(self.largest, len(chunk))
        self.bytes.extend(chunk)


def _read(store: _Cond, key: String, byte_range: Optional[GetRange] = None) raises -> List[UInt8]:
    var sink = _Sink()
    _ = store.get_stream(Path.parse(key), byte_range, 4096, sink)
    var out = List[UInt8]()
    swap(out, sink.bytes)
    return out^


def _writes(store: _Cond) raises -> String:
    return _text(_read(store, "~fake/writes"))


def _same(got: List[UInt8], want: List[UInt8]) -> Bool:
    if len(got) != len(want):
        return False
    for i in range(len(got)):
        if got[i] != want[i]:
            return False
    return True


# ---- the pieces --------------------------------------------------------------


def test_a_get_larger_than_the_window_passes_through_its_pieces() raises:
    var store = _Store(_config(), _mk_shared, HttpClientConfig.defaults(), _creds(), FixedClock(_T0))
    var data = _pattern(3 * _MIB + 4321, 1)
    var put = store.conditional_put("window", "big", data, WritePrecondition.none())
    var streams = _Streams(_config(), HttpClientConfig.defaults(), FakeS3Connector.shared(), FixedClock(_T0))
    var sink = _Sink()
    var meta = streams.get(store, "window", "big", None, 65536, sink)
    assert_true(_same(sink.bytes, data), "the body came through changed")
    assert_equal(sink.largest, 65536)
    assert_equal(sink.chunks, (len(data) + 65535) // 65536)
    assert_equal(meta.size, Int64(len(data)))
    assert_equal(meta.etag, put.etag)
    assert_equal(meta.location, "big")
    assert_equal(streams.read_window().pieces(), 2)
    assert_equal(streams.read_window().held(), 0, "a piece was kept after the read")
    assert_equal(streams.put_pieces(), 0, "a GET took the PUT's pieces")


def test_a_put_larger_than_the_pieces_holds_at_most_n_pieces() raises:
    var store = _Store(_config(), _mk_shared, HttpClientConfig.defaults(), _creds(), FixedClock(_T0))
    var streams = _Streams(_config(), HttpClientConfig.defaults(), FakeS3Connector.shared(), FixedClock(_T0))
    var data = _pattern(2 * _PART + 777, 2)
    var body = _Source(data.copy()).watched(FakeS3Connector.shared())
    var meta = streams.put(store, "parts", "big", WritePrecondition.none(), 65536, body)
    assert_true(
        body.most_ahead < _PART,
        String("the source was read ") + String(body.most_ahead) + " bytes ahead of what S3 had",
    )
    assert_true(body.most_ahead >= _PART - 65536, "the parts were not filled before they were sent")
    assert_equal(streams.put_pieces(), 5)
    assert_equal(meta.size, Int64(len(data)))
    assert_equal(meta.etag, store.head("parts", "big").etag)
    var sink = _Sink()
    _ = streams.get(store, "parts", "big", None, _MIB, sink)
    assert_true(_same(sink.bytes, data), "the object read back is not the body")


def test_a_sink_error_is_raised_unchanged_and_its_piece_given_back() raises:
    var store = _Store(_config(), _mk_shared, HttpClientConfig.defaults(), _creds(), FixedClock(_T0))
    var data = _pattern(2 * _MIB + 10, 3)
    _ = store.conditional_put("sink", "obj", data, WritePrecondition.none())
    var streams = _Streams(_config(), HttpClientConfig.defaults(), FakeS3Connector.shared(), FixedClock(_T0))
    var refusing = _Sink(fail_at=20)
    try:
        _ = streams.get(store, "sink", "obj", None, 65536, refusing)
        raise Error("a refused chunk did not end the read")
    except e:
        assert_equal(String(e), "the sink refused chunk 20")
    assert_equal(streams.read_window().held(), 0, "the refused piece was kept")
    var sink = _Sink()
    _ = streams.get(store, "sink", "obj", None, 65536, sink)
    assert_true(_same(sink.bytes, data), "the window did not serve the next read")


# ---- what a PUT sends ----------------------------------------------------------


def test_a_put_of_more_than_one_piece_is_stored_by_a_fake_that_checks_its_checksums() raises:
    # The fake answers a body whose x-amz-checksum-crc32 is not its own 400
    # BadDigest, as S3 does, and an upload made with CRC32 a part or a
    # completion without each part's checksum.
    var store = _store("lake", _mk_recording)
    var whole = _pattern(2 * _MIB + 3, 9)
    var one = _Source(whole.copy())
    var meta = store.put_stream(Path.parse("whole"), WritePrecondition.none(), 70000, one)
    assert_equal(meta.size, Int64(len(whole)))
    assert_true(_same(_read(store, "whole"), whole), "the object is not the body")
    var parted = _pattern(2 * _PART + 3 * _MIB + 1, 10)
    var many = _Source(parted.copy())
    meta = store.put_stream(Path.parse("parted"), WritePrecondition.if_none_match_star(), 70000, many)
    assert_equal(meta.size, Int64(len(parted)))
    assert_true(_same(_read(store, "parted"), parted), "the object is not the body")
    assert_equal(_writes(store), "created=1 open=0 parts_held=0 completed=1 aborted=0 puts=1 deletes=0")


def test_a_body_that_ends_before_the_pieces_fill_is_one_put_object() raises:
    var store = _store("lake", _mk_recording)
    var data = _pattern(_PART - 1, 4)
    var body = _Source(data.copy())
    var meta = store.put_stream(Path.parse("one"), WritePrecondition.none(), 70000, body)
    assert_equal(meta.size, Int64(len(data)))
    assert_equal(_writes(store), "created=0 open=0 parts_held=0 completed=0 aborted=0 puts=1 deletes=0")
    assert_true(_same(_read(store, "one"), data), "the object is not the body")


def test_a_body_as_long_as_the_pieces_is_an_upload_of_one_part() raises:
    var store = _store("lake", _mk_recording)
    var data = _pattern(_PART, 5)
    var body = _Source(data.copy())
    var meta = store.put_stream(Path.parse("exact"), WritePrecondition.none(), 1 << 16, body)
    assert_equal(meta.size, Int64(_PART))
    assert_equal(_writes(store), "created=1 open=0 parts_held=0 completed=1 aborted=0 puts=0 deletes=0")
    assert_true(_same(_read(store, "exact"), data), "the object is not the body")


def test_an_empty_body_is_one_empty_put_object() raises:
    var store = _store("lake", _mk_recording)
    var body = _Source(List[UInt8]())
    var meta = store.put_stream(Path.parse("empty"), WritePrecondition.if_none_match_star(), 16, body)
    assert_equal(meta.size, Int64(0))
    assert_true(meta.etag.byte_length() > 0, "a write answered no ETag")
    assert_equal(len(_read(store, "empty")), 0)


def test_a_body_that_fails_leaves_nothing_and_its_upload_aborted() raises:
    var store = _store("lake", _mk_recording)
    var late = _Source(_pattern(3 * _PART, 6), fail_at=_PART + _MIB)
    try:
        _ = store.put_stream(Path.parse("late"), WritePrecondition.none(), 1 << 16, late)
        raise Error("a failed body was stored")
    except e:
        assert_equal(String(e), String("the source failed after ") + String(_PART + _MIB) + " bytes")
    assert_equal(_writes(store), "created=1 open=0 parts_held=0 completed=0 aborted=1 puts=0 deletes=0")
    var early = _Source(_pattern(3 * _PART, 7), fail_at=_MIB)
    try:
        _ = store.put_stream(Path.parse("early"), WritePrecondition.none(), 1 << 16, early)
        raise Error("a failed body was stored")
    except e:
        assert_equal(String(e), String("the source failed after ") + String(_MIB) + " bytes")
    assert_equal(
        _writes(store), "created=1 open=0 parts_held=0 completed=0 aborted=1 puts=0 deletes=0",
        "a body that failed before its pieces filled sent a request",
    )
    try:
        _ = _read(store, "late")
        raise Error("a failed body left an object")
    except e:
        assert_equal(_kind(e), STORE_ERR_NOT_FOUND, String(e))
    try:
        _ = _read(store, "early")
        raise Error("a failed body left an object")
    except e:
        assert_equal(_kind(e), STORE_ERR_NOT_FOUND, String(e))


def test_a_create_over_a_held_key_is_already_exists_whole_and_in_parts() raises:
    var store = _store("lake", _mk_recording)
    var first = _Source(_bytes("first"))
    _ = store.put_stream(Path.parse("held"), WritePrecondition.if_none_match_star(), 8, first)
    var small = _Source(_bytes("second"))
    try:
        _ = store.put_stream(Path.parse("held"), WritePrecondition.if_none_match_star(), 8, small)
        raise Error("a create over a held key won")
    except e:
        assert_equal(
            String(e),
            "StoreError[ALREADY_EXISTS] PutObject s3://lake/held status=412 s3_code=PreconditionFailed s3_message=fake",
        )
    var large = _Source(_pattern(_PART + 3, 8))
    try:
        _ = store.put_stream(Path.parse("held"), WritePrecondition.if_none_match_star(), 1 << 16, large)
        raise Error("a create in parts over a held key won")
    except e:
        assert_equal(
            String(e),
            "StoreError[ALREADY_EXISTS] CompleteMultipartUpload s3://lake/held status=412 s3_code=PreconditionFailed s3_message=fake",
        )
    assert_equal(_text(_read(store, "held")), "first")
    assert_equal(_writes(store), "created=1 open=0 parts_held=0 completed=0 aborted=1 puts=1 deletes=0")


def test_if_match_replaces_only_the_object_with_that_etag() raises:
    var store = _store("lake", _mk_recording)
    var v1 = _Source(_bytes("v1"))
    var m1 = store.put_stream(Path.parse("cas"), WritePrecondition.if_none_match_star(), 8, v1)
    var data = _pattern(_PART + 9, 9)
    var v2 = _Source(data.copy())
    var m2 = store.put_stream(Path.parse("cas"), WritePrecondition.if_match(m1.etag), 1 << 16, v2)
    assert_true(m2.etag != m1.etag, "the replacement kept the old ETag")
    assert_true(_same(_read(store, "cas"), data), "If-Match with the ETag did not replace the object")
    var stale = _Source(_bytes("v3"))
    try:
        _ = store.put_stream(Path.parse("cas"), WritePrecondition.if_match(m1.etag), 8, stale)
        raise Error("If-Match with a stale ETag won")
    except e:
        assert_equal(_kind(e), STORE_ERR_PRECONDITION, String(e))
    var absent = _Source(_pattern(_PART + 1, 10))
    try:
        _ = store.put_stream(Path.parse("none"), WritePrecondition.if_match(m2.etag), 1 << 16, absent)
        raise Error("If-Match on no object won")
    except e:
        assert_equal(_kind(e), STORE_ERR_NOT_FOUND, String(e))
    assert_true(_same(_read(store, "cas"), data), "a refused If-Match changed the object")
    assert_equal(_writes(store), "created=2 open=0 parts_held=0 completed=1 aborted=1 puts=1 deletes=0")


def test_a_conflicting_conditional_write_is_conflict() raises:
    var store = _store("lake", _mk_conflict)
    var small = _Source(_bytes("x"))
    try:
        _ = store.put_stream(Path.parse("c"), WritePrecondition.if_none_match_star(), 8, small)
        raise Error("a 409 was a success")
    except e:
        assert_equal(
            String(e),
            "StoreError[CONFLICT] PutObject s3://lake/c status=409 s3_code=ConditionalRequestConflict"
            + " s3_message=fake (a concurrent conditional write: nothing was written; retry)",
        )
    var again = _Source(_bytes("x"))
    _ = store.put_stream(Path.parse("c"), WritePrecondition.if_none_match_star(), 8, again)
    var parts = _store("lake", _mk_conflict)
    var large = _Source(_pattern(_PART + 1, 11))
    try:
        _ = parts.put_stream(Path.parse("c"), WritePrecondition.if_none_match_star(), 1 << 16, large)
        raise Error("a 409 completion was a success")
    except e:
        assert_equal(_kind(e), STORE_ERR_CONFLICT, String(e))
    assert_equal(_writes(parts), "created=1 open=0 parts_held=0 completed=0 aborted=1 puts=0 deletes=0")


def test_a_precondition_s3_cannot_take_is_refused_before_sending() raises:
    var store = _store("lake", _mk_recording)
    var body = _Source(_bytes("x"))
    try:
        _ = store.put_stream(Path.parse("k"), WritePrecondition.if_match(""), 8, body)
        raise Error("If-Match with no ETag was sent")
    except e:
        assert_equal(String(e), "StoreError[MALFORMED] PutObject s3://lake/k: If-Match with an empty ETag")
    try:
        _ = store.put_stream(Path.parse("k"), WritePrecondition.if_none_match(""), 8, body)
        raise Error("If-None-Match with no ETag was sent")
    except e:
        assert_equal(String(e), "StoreError[MALFORMED] PutObject s3://lake/k: If-None-Match with an empty ETag")
    var aws = _Cond(
        "lake", S3Config.aws("us-east-1"), _mk_recording, HttpClientConfig.defaults(), _creds(), FixedClock(_T0)
    )
    try:
        _ = aws.put_stream(Path.parse("k"), WritePrecondition.if_none_match('"e1"'), 8, body)
        raise Error("If-None-Match with an ETag was sent to AWS")
    except e:
        assert_equal(
            String(e), "StoreError[MALFORMED] PutObject s3://lake/k: S3 takes If-None-Match only as *, not an ETag"
        )
    assert_equal(body.at, 0, "a refused write read its body")
    # A custom endpoint is sent the ETag form: no object holds that ETag.
    _ = store.put_stream(Path.parse("k"), WritePrecondition.if_none_match('"e1"'), 8, body)
    assert_equal(_text(_read(store, "k")), "x")


def test_a_chunk_size_below_one_is_malformed() raises:
    var store = _store("lake", _mk_plain)
    var body = _Source(_bytes("x"))
    try:
        _ = store.put_stream(Path.parse("k"), WritePrecondition.none(), 0, body)
        raise Error("a put with chunks of 0 bytes ran")
    except e:
        assert_equal(_kind(e), STORE_ERR_MALFORMED, String(e))
    var sink = _Sink()
    try:
        _ = store.get_stream(Path.parse("k"), None, 0, sink)
        raise Error("a get with chunks of 0 bytes ran")
    except e:
        assert_equal(_kind(e), STORE_ERR_MALFORMED, String(e))


# ---- what a GET reads ----------------------------------------------------------


def _window(store: _Cond, key: String, r: Optional[GetRange], chunk: Int = 3) raises -> String:
    var sink = _Sink()
    var meta = store.get_stream(Path.parse(key), r, chunk, sink)
    assert_true(sink.largest <= chunk, "a chunk was larger than asked")
    assert_equal(meta.size, Int64(10) if key == "ten" else Int64(0))
    return _text(sink.bytes)


def test_every_range_reads_its_window_and_the_end_answers_by_size() raises:
    var store = _store("ranges", _mk_shared)
    _ = store.conditional_put(Path.parse("ten"), _bytes("0123456789"), WritePrecondition.none())
    _ = store.conditional_put(Path.parse("zero"), List[UInt8](), WritePrecondition.none())
    assert_equal(_window(store, "ten", None), "0123456789")
    assert_equal(_window(store, "ten", GetRange.bounded(2, 5)), "234")
    assert_equal(_window(store, "ten", GetRange.bounded(4, 4)), "")
    assert_equal(_window(store, "ten", GetRange.bounded(8, 20)), "89")
    assert_equal(_window(store, "ten", GetRange.offset(7)), "789")
    assert_equal(_window(store, "ten", GetRange.suffix(3)), "789")
    assert_equal(_window(store, "ten", GetRange.suffix(30)), "0123456789")
    assert_equal(_window(store, "ten", GetRange.offset(10)), "", "a range at the end is not empty")
    assert_equal(_window(store, "ten", GetRange.bounded(10, 12)), "")
    assert_equal(_window(store, "zero", None), "")
    assert_equal(_window(store, "zero", GetRange.suffix(1)), "")
    try:
        _ = _window(store, "ten", GetRange.offset(11))
        raise Error("a range past the end read")
    except e:
        assert_equal(_kind(e), STORE_ERR_MALFORMED, String(e))
        assert_true(String(e).find("range starts at 11") >= 0, String(e))
    try:
        _ = _window(store, "absent", GetRange.offset(3))
        raise Error("an absent key read")
    except e:
        assert_equal(String(e), "StoreError[NOT_FOUND] GetObject s3://ranges/absent status=404 s3_code=NoSuchKey s3_message=fake")


def test_a_directory_bucket_streams_with_its_session() raises:
    var store = _store("lake--use1-az4--x-s3", _mk_plain)
    var data = _pattern(_PART + 5, 12)
    var body = _Source(data.copy())
    _ = store.put_stream(Path.parse("d/k"), WritePrecondition.none(), 1 << 16, body)
    assert_true(_same(_read(store, "d/k"), data), "the directory bucket's object is not the body")


# ---- the configuration -----------------------------------------------------------


def _refused(piece_bytes: Int, read_pieces: Int, part_pieces: Int) -> String:
    try:
        _ = S3StreamConfig(piece_bytes=piece_bytes, read_pieces=read_pieces, part_pieces=part_pieces)
    except e:
        return String(e)
    return String("accepted")


def test_the_stream_config_refuses_what_s3_cannot_take() raises:
    var d = S3StreamConfig.defaults()
    assert_equal(d.piece_bytes, _MIB)
    assert_equal(d.read_pieces, 2)
    assert_equal(d.part_pieces, 8)
    assert_equal(d.part_bytes(), 8 * _MIB)
    assert_equal(S3StreamConfig().part_bytes(), 8 * _MIB)
    assert_equal(_refused(0, 2, 8), "S3StreamConfig: piece_bytes must be >= 1, got 0")
    assert_equal(_refused(_MIB, 0, 8), "S3StreamConfig: read_pieces must be >= 1, got 0")
    assert_equal(_refused(_MIB, 2, 0), "S3StreamConfig: part_pieces must be >= 1, got 0")
    assert_equal(
        _refused(_MIB, 2, 4),
        "S3StreamConfig: part_pieces * piece_bytes must be 5242880 to 5368709120 bytes, got 4 * 1048576",
    )
    assert_equal(
        _refused(1 << 30, 2, 6),
        "S3StreamConfig: part_pieces * piece_bytes must be 5242880 to 5368709120 bytes, got 6 * 1073741824",
    )
    assert_equal(_refused(_MIB, 1, 5), "accepted")


def test_list_page_refuses_a_page_of_no_keys() raises:
    var store = _store("lake", _mk_plain)
    try:
        _ = store.list_page(Path.parse("p/"), None, 0)
        raise Error("a page of 0 keys was asked for")
    except e:
        assert_equal(
            String(e), "StoreError[MALFORMED] S3ConditionalStore.list_page: max_keys must be at least 1, got 0"
        )


def main() raises:
    test_a_get_larger_than_the_window_passes_through_its_pieces()
    test_a_put_larger_than_the_pieces_holds_at_most_n_pieces()
    test_a_sink_error_is_raised_unchanged_and_its_piece_given_back()
    test_a_put_of_more_than_one_piece_is_stored_by_a_fake_that_checks_its_checksums()
    test_a_body_that_ends_before_the_pieces_fill_is_one_put_object()
    test_a_body_as_long_as_the_pieces_is_an_upload_of_one_part()
    test_an_empty_body_is_one_empty_put_object()
    test_a_body_that_fails_leaves_nothing_and_its_upload_aborted()
    test_a_create_over_a_held_key_is_already_exists_whole_and_in_parts()
    test_if_match_replaces_only_the_object_with_that_etag()
    test_a_conflicting_conditional_write_is_conflict()
    test_a_precondition_s3_cannot_take_is_refused_before_sending()
    test_a_chunk_size_below_one_is_malformed()
    test_every_range_reads_its_window_and_the_end_answers_by_size()
    test_a_directory_bucket_streams_with_its_session()
    test_the_stream_config_refuses_what_s3_cannot_take()
    test_list_page_refuses_a_page_of_no_keys()
    print("OK")
