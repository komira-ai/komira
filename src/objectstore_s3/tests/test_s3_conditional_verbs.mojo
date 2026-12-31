# The verbs of S3ConditionalStore that hold under an ETag, and the
# multipart steps of objectstore's MultipartStore, against komira's fake
# S3: a GET and a DELETE under If-Match, a completion under If-Match or
# If-None-Match: *, and each refusal as its named StoreError. Each test
# writes a bucket of its own on the process's shared fake.

from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import AwsCredential, FixedClock, StaticCredsSource
from http_client.client import HttpClientConfig
from komira_test_fake_s3 import FakeS3Connector
from objectstore.path import Path
from objectstore.refined_store import ChunkSink, ChunkSource, CompletedPart, UploadId
from objectstore.types import (
    STORE_ERR_ALREADY_EXISTS,
    STORE_ERR_INVALID_PART,
    STORE_ERR_MALFORMED,
    STORE_ERR_NOT_FOUND,
    STORE_ERR_PRECONDITION,
    STORE_ERR_TOO_LARGE,
    StoreError,
    WritePrecondition,
)
from objectstore_s3 import AddressingStyle, S3ConditionalStore, S3Config, S3StreamConfig
from retry import Backoff, Jitter, RetryPolicy


comptime _T0 = 1790000000
comptime _MIB = 1024 * 1024
comptime _RT = BlockingRuntime[NoopSink]


def _reactor() raises -> Reactor[NoopSink]:
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK)


comptime _Cond = S3ConditionalStore[_RT, FakeS3Connector, StaticCredsSource, FixedClock]
comptime _STALE = '"not-its-etag"'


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


def _store(bucket: String) raises -> _Cond:
    return _Cond.built(bucket, _config(), _mk_shared, _reactor, HttpClientConfig.defaults(), _creds(), FixedClock(_T0))


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _text(b: List[UInt8]) -> String:
    return String(unsafe_from_utf8=Span(b))


def _kind(e: Error) -> UInt8:
    return StoreError.kind_of(String(e))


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


def _part(store: _Cond, key: String, upload: UploadId, number: Int, text: String) raises -> CompletedPart:
    var body = _Source(_bytes(text))
    return CompletedPart(number, store.upload_part(Path.parse(key), upload, number, 4096, body))


def _one(var part: CompletedPart) -> List[CompletedPart]:
    var parts = List[CompletedPart]()
    parts.append(part^)
    return parts^


# ---- GET under If-Match --------------------------------------------------------


def test_a_get_under_if_match_reads_only_the_object_with_that_etag() raises:
    var store = _store("cond-get")
    var meta = store.put(Path.parse("k"), _bytes("version one"))
    assert_equal(_text(store.get_if_match(Path.parse("k"), meta.etag)), "version one")
    try:
        _ = store.get_if_match(Path.parse("k"), _STALE)
        raise Error("a GET under a stale ETag was answered")
    except e:
        assert_equal(
            String(e),
            "StoreError[PRECONDITION] GetObject s3://cond-get/k status=412 s3_code=PreconditionFailed s3_message=fake",
        )
    _ = store.put(Path.parse("k"), _bytes("version two"))
    try:
        _ = store.get_if_match(Path.parse("k"), meta.etag)
        raise Error("a GET under the replaced object's ETag was answered")
    except e:
        assert_equal(_kind(e), STORE_ERR_PRECONDITION)
    try:
        _ = store.get_if_match(Path.parse("none"), meta.etag)
        raise Error("a GET of no object was answered")
    except e:
        assert_equal(_kind(e), STORE_ERR_NOT_FOUND)


# ---- DELETE under If-Match -------------------------------------------------------


def test_a_delete_under_a_stale_etag_is_precondition_and_keeps_the_object() raises:
    var store = _store("cond-del")
    var meta = store.put(Path.parse("k"), _bytes("kept"))
    try:
        store.delete_if_match(Path.parse("k"), _STALE)
        raise Error("a DELETE under a stale ETag deleted")
    except e:
        assert_equal(
            String(e),
            "StoreError[PRECONDITION] DeleteObject s3://cond-del/k status=412 s3_code=PreconditionFailed"
            + " s3_message=fake",
        )
    assert_equal(_text(store.get(Path.parse("k"))), "kept")
    store.delete_if_match(Path.parse("k"), meta.etag)
    try:
        _ = store.head(Path.parse("k"))
        raise Error("a DELETE under the object's ETag left it")
    except e:
        assert_equal(_kind(e), STORE_ERR_NOT_FOUND)


def test_a_delete_under_if_match_of_no_object_is_not_found() raises:
    """Unlike a plain delete, a conditional one of no object is refused."""
    var store = _store("cond-del-absent")
    try:
        store.delete_if_match(Path.parse("none"), '"e"')
        raise Error("a conditional DELETE of no object succeeded")
    except e:
        assert_equal(
            String(e),
            "StoreError[NOT_FOUND] DeleteObject s3://cond-del-absent/none status=404 s3_code=NoSuchKey"
            + " s3_message=fake",
        )


def test_a_delete_under_the_empty_etag_answers_as_no_object_has_it() raises:
    """No object has the empty ETag: PRECONDITION for an object, NOT_FOUND
    for none, as objectstore's in-memory store answers."""
    var store = _store("cond-del-empty")
    _ = store.put(Path.parse("k"), _bytes("kept"))
    try:
        store.delete_if_match(Path.parse("k"), "")
        raise Error("a DELETE under the empty ETag deleted")
    except e:
        assert_equal(
            String(e),
            "StoreError[PRECONDITION] DeleteObject s3://cond-del-empty/k: no object has the empty ETag status=412",
        )
    assert_equal(_text(store.get(Path.parse("k"))), "kept")
    try:
        store.delete_if_match(Path.parse("none"), "")
        raise Error("a DELETE under the empty ETag of no object succeeded")
    except e:
        assert_equal(_kind(e), STORE_ERR_NOT_FOUND)


# ---- the multipart steps ------------------------------------------------------------


def test_an_upload_of_parts_completes_into_the_object() raises:
    var store = _store("mp-basic")
    var upload = store.create_upload(Path.parse("k"))
    var parts = List[CompletedPart]()
    parts.append(_part(store, "k", upload, 1, "first "))
    parts.append(_part(store, "k", upload, 2, "second"))
    var meta = store.complete_upload(Path.parse("k"), upload, parts, WritePrecondition.none())
    assert_equal(meta.etag, store.head(Path.parse("k")).etag)
    assert_equal(meta.size, Int64(-1))
    assert_equal(_text(store.get(Path.parse("k"))), "first second")


def test_a_completion_under_a_stale_etag_is_precondition_and_leaves_the_upload_open() raises:
    var store = _store("mp-ifmatch")
    var held = store.put(Path.parse("k"), _bytes("held"))
    var upload = store.create_upload(Path.parse("k"))
    var parts = _one(_part(store, "k", upload, 1, "replacement"))
    try:
        _ = store.complete_upload(Path.parse("k"), upload, parts, WritePrecondition.if_match(_STALE))
        raise Error("a completion under a stale ETag completed")
    except e:
        assert_equal(
            String(e),
            "StoreError[PRECONDITION] CompleteMultipartUpload s3://mp-ifmatch/k status=412"
            + " s3_code=PreconditionFailed s3_message=fake",
        )
    assert_equal(_text(store.get(Path.parse("k"))), "held")
    _ = store.complete_upload(Path.parse("k"), upload, parts, WritePrecondition.if_match(held.etag))
    assert_equal(_text(store.get(Path.parse("k"))), "replacement")


def test_a_completion_creating_a_held_key_is_already_exists() raises:
    var store = _store("mp-create")
    _ = store.put(Path.parse("k"), _bytes("held"))
    var upload = store.create_upload(Path.parse("k"))
    var parts = _one(_part(store, "k", upload, 1, "new"))
    try:
        _ = store.complete_upload(Path.parse("k"), upload, parts, WritePrecondition.if_none_match_star())
        raise Error("a create over a held key completed")
    except e:
        assert_equal(_kind(e), STORE_ERR_ALREADY_EXISTS)
    assert_equal(_text(store.get(Path.parse("k"))), "held")


def test_a_completion_under_if_match_of_no_object_is_not_found() raises:
    var store = _store("mp-absent")
    var upload = store.create_upload(Path.parse("k"))
    var parts = _one(_part(store, "k", upload, 1, "new"))
    try:
        _ = store.complete_upload(Path.parse("k"), upload, parts, WritePrecondition.if_match('"e"'))
        raise Error("an If-Match completion of no object completed")
    except e:
        assert_equal(_kind(e), STORE_ERR_NOT_FOUND)


def test_a_completion_naming_a_part_not_held_is_invalid_part() raises:
    var store = _store("mp-invalid")
    var upload = store.create_upload(Path.parse("k"))
    _ = _part(store, "k", upload, 1, "one")
    try:
        _ = store.complete_upload(
            Path.parse("k"), upload, _one(CompletedPart(1, '"another-etag"')), WritePrecondition.none()
        )
        raise Error("a part of another ETag completed")
    except e:
        assert_equal(
            String(e),
            "StoreError[INVALID_PART] CompleteMultipartUpload s3://mp-invalid/k status=400 s3_code=InvalidPart"
            + " s3_message=fake",
        )
    try:
        _ = store.complete_upload(Path.parse("k"), upload, List[CompletedPart](), WritePrecondition.none())
        raise Error("a completion of no part was sent")
    except e:
        assert_equal(String(e), "StoreError[INVALID_PART] completion of k names no part status=400")
    var parts = List[CompletedPart]()
    parts.append(CompletedPart(2, '"b"'))
    parts.append(CompletedPart(1, '"a"'))
    try:
        _ = store.complete_upload(Path.parse("k"), upload, parts, WritePrecondition.none())
        raise Error("a completion out of order was sent")
    except e:
        assert_equal(_kind(e), STORE_ERR_INVALID_PART)


def test_an_upload_s3_does_not_hold_open_is_not_found_at_every_step() raises:
    var store = _store("mp-gone")
    var upload = store.create_upload(Path.parse("k"))
    var parts = _one(_part(store, "k", upload, 1, "one"))
    store.abort_upload(Path.parse("k"), upload)
    try:
        _ = store.complete_upload(Path.parse("k"), upload, parts, WritePrecondition.none())
        raise Error("an aborted upload completed")
    except e:
        assert_equal(_kind(e), STORE_ERR_NOT_FOUND)
    try:
        store.abort_upload(Path.parse("k"), upload)
        raise Error("an aborted upload was aborted again")
    except e:
        assert_equal(
            String(e),
            "StoreError[NOT_FOUND] AbortMultipartUpload s3://mp-gone/k status=404 s3_code=NoSuchUpload"
            + " s3_message=fake",
        )
    try:
        _ = _part(store, "k", UploadId("up-999999"), 1, "x")
        raise Error("a part of no upload was stored")
    except e:
        assert_equal(_kind(e), STORE_ERR_NOT_FOUND)
    try:
        _ = store.head(Path.parse("k"))
        raise Error("an aborted upload made an object")
    except e:
        assert_equal(_kind(e), STORE_ERR_NOT_FOUND)


def test_a_part_longer_than_the_pieces_is_too_large_and_not_sent() raises:
    var store = _store("mp-large")
    var upload = store.create_upload(Path.parse("k"))
    var data = List[UInt8](length=5 * _MIB + 1, fill=7)
    var body = _Source(data^)
    try:
        _ = store.upload_part(Path.parse("k"), upload, 1, 65536, body)
        raise Error("a part longer than the pieces was sent")
    except e:
        assert_equal(
            String(e),
            "StoreError[TOO_LARGE] UploadPart s3://mp-large/k: a part longer than the 5242880 bytes of the"
            + " pieces it is drawn into status=400",
        )
    try:
        _ = store.complete_upload(Path.parse("k"), upload, _one(CompletedPart(1, '"p"')), WritePrecondition.none())
        raise Error("the refused part was stored")
    except e:
        assert_equal(_kind(e), STORE_ERR_INVALID_PART)
    # A part exactly as long as the pieces is taken.
    var exact = _Source(List[UInt8](length=5 * _MIB, fill=8))
    var etag = store.upload_part(Path.parse("k"), upload, 1, 65536, exact)
    _ = store.complete_upload(Path.parse("k"), upload, _one(CompletedPart(1, etag)), WritePrecondition.none())
    assert_equal(store.head(Path.parse("k")).size, Int64(5 * _MIB))


def test_a_part_number_outside_s3s_range_is_malformed() raises:
    var store = _store("mp-number")
    var upload = store.create_upload(Path.parse("k"))
    for number in [0, 10001]:
        try:
            _ = _part(store, "k", upload, number, "x")
            raise Error("part " + String(number) + " was sent")
        except e:
            assert_equal(_kind(e), STORE_ERR_MALFORMED)
    _ = _part(store, "k", upload, 10000, "last")


def main() raises:
    test_a_get_under_if_match_reads_only_the_object_with_that_etag()
    test_a_delete_under_a_stale_etag_is_precondition_and_keeps_the_object()
    test_a_delete_under_if_match_of_no_object_is_not_found()
    test_a_delete_under_the_empty_etag_answers_as_no_object_has_it()
    test_an_upload_of_parts_completes_into_the_object()
    test_a_completion_under_a_stale_etag_is_precondition_and_leaves_the_upload_open()
    test_a_completion_creating_a_held_key_is_already_exists()
    test_a_completion_under_if_match_of_no_object_is_not_found()
    test_a_completion_naming_a_part_not_held_is_invalid_part()
    test_an_upload_s3_does_not_hold_open_is_not_found_at_every_step()
    test_a_part_longer_than_the_pieces_is_too_large_and_not_sent()
    test_a_part_number_outside_s3s_range_is_malformed()
    print("OK")
