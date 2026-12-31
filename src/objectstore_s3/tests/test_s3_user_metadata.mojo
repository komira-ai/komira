# User metadata and the content type on S3ConditionalStore against komira's
# fake S3: the user metadata a write names in its PutOptions rides as
# `x-amz-meta-*` on the PutObject or the CreateMultipartUpload, lower-case,
# and HeadObject answers it; the content type rides on the same request as
# its `Content-Type`, and a write that names none sends none.
#
# Every test reaches the process's shared fake (`FakeS3Connector.shared()`),
# each in a bucket of its own, and reads what a write sent with the fake's
# `meta_headers` and `content_type`. The streamed PUT draws into 5 pieces of 1 MiB, so a body
# past 5 MiB is a multipart upload.

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import AwsCredential, FixedClock, StaticCredsSource
from crypto import sha256
from http_client.client import HttpClientConfig
from komira_test_fake_s3 import FakeS3Connector
from objectstore.path import Path
from objectstore.refined_store import ChunkSource, CompletedPart
from objectstore.types import WritePrecondition
from objectstore.user_metadata import ContentType, PutOptions, UserMetadata
from objectstore_s3 import AddressingStyle, S3ConditionalStore, S3Config, S3StreamConfig
from objectstore_s3.s3_metadata import s3_content_type_field, s3_metadata_field, s3_user_metadata
from retry import Backoff, Jitter, RetryPolicy


comptime _T0 = 1790000000
comptime _MIB = 1024 * 1024
comptime _PART = 5 * _MIB
comptime _RT = BlockingRuntime[NoopSink]


def _reactor() raises -> Reactor[NoopSink]:
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK)


comptime _Cond = S3ConditionalStore[_RT, FakeS3Connector, StaticCredsSource, FixedClock]


def _config(copy_part_bytes: Int = 5 * 1024 * 1024 * 1024) raises -> S3Config:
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
        copy_part_bytes=copy_part_bytes,
    )


def _creds() -> StaticCredsSource:
    return StaticCredsSource(
        AwsCredential(String("AKIDEXAMPLE"), String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"), String(""))
    )


def _mk_shared() raises -> FakeS3Connector:
    return FakeS3Connector.shared()


def _store(bucket: String, copy_part_bytes: Int = 5 * 1024 * 1024 * 1024) raises -> _Cond:
    return _Cond.built(
        bucket, _config(copy_part_bytes), _mk_shared, _reactor, HttpClientConfig.defaults(), _creds(), FixedClock(_T0)
    )


struct _Source(ChunkSource, Movable):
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


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _pattern(n: Int, seed: Int) -> List[UInt8]:
    var out = List[UInt8](capacity=n)
    for i in range(n):
        out.append(UInt8((i * 7 + seed) % 251))
    return out^


def _token(value: String) raises -> UserMetadata:
    """A write token under a mixed-case key, and an origin."""
    var m = UserMetadata()
    m.set("Write-Token", value)
    m.set("origin", "upstream")
    return m^


def _opts(value: String) raises -> PutOptions:
    return PutOptions(user_metadata=_token(value))


def _wire(value: String) -> String:
    """The `x-amz-meta-*` lines `_token(value)` is sent as, in key order."""
    return String("x-amz-meta-origin: upstream\r\nx-amz-meta-write-token: ") + value + "\r\n"


def _put(store: _Cond, key: String, var data: List[UInt8], opts: PutOptions = PutOptions()) raises:
    var body = _Source(data^)
    _ = store.put_stream(Path.parse(key), WritePrecondition.none(), 65536, body, opts)


# ---- writes carry it, HEAD answers it ----------------------------------------


def test_a_put_object_carries_the_metadata_lower_case_and_head_answers_it() raises:
    """A body that fits the pieces is one PutObject: it carries each entry as
    `x-amz-meta-<key>`, the key lower-case, and HEAD answers the same
    metadata."""
    var store = _store("meta-put")
    _put(store, "obj", _bytes("hello"), _opts("w-1"))
    assert_equal(FakeS3Connector.shared().meta_headers("meta-put", "obj"), _wire("w-1"))
    var meta = store.head(Path.parse("obj"))
    assert_true(meta.user_metadata == _token("w-1"))
    assert_equal(meta.user_metadata.key_at(1), String("write-token"))
    assert_equal(meta.size, Int64(5))


def test_a_put_stream_in_parts_carries_the_metadata_on_its_upload() raises:
    """A body past the pieces is a multipart upload: its
    CreateMultipartUpload carries the metadata, and the object the
    completion makes has it."""
    var store = _store("meta-parts")
    _put(store, "big", _pattern(_PART + 1000, 1), _opts("w-2"))
    assert_equal(FakeS3Connector.shared().meta_headers("meta-parts", "big"), _wire("w-2"))
    var meta = store.head(Path.parse("big"))
    assert_true(meta.user_metadata == _token("w-2"))
    assert_equal(meta.size, Int64(_PART + 1000))


def test_put_stream_sha256_carries_the_metadata() raises:
    var store = _store("meta-sha")
    var data = _bytes("checked body")
    var body = _Source(data.copy())
    _ = store.put_stream_sha256(
        Path.parse("obj"), WritePrecondition.none(), 65536, body, sha256(Span(data)), _opts("w-3")
    )
    assert_true(store.head(Path.parse("obj")).user_metadata == _token("w-3"))


def test_create_upload_carries_the_metadata_to_the_completed_object() raises:
    var store = _store("meta-upload")
    var path = Path.parse("obj")
    var upload = store.create_upload(path, _opts("w-4"))
    var body = _Source(_bytes("one part"))
    var etag = store.upload_part(path, upload, 1, 65536, body)
    var parts = List[CompletedPart]()
    parts.append(CompletedPart(1, etag))
    _ = store.complete_upload(path, upload, parts, WritePrecondition.none())
    assert_equal(FakeS3Connector.shared().meta_headers("meta-upload", "obj"), _wire("w-4"))
    assert_true(store.head(path).user_metadata == _token("w-4"))


def test_a_write_that_names_none_sends_none_and_leaves_none() raises:
    var store = _store("meta-none")
    _put(store, "obj", _bytes("first"), _opts("w-5"))
    _put(store, "obj", _bytes("second"))
    assert_equal(FakeS3Connector.shared().meta_headers("meta-none", "obj"), String(""))
    assert_true(store.head(Path.parse("obj")).user_metadata.is_empty())
    var upload = store.create_upload(Path.parse("parts"))
    var body = _Source(_bytes("p"))
    var etag = store.upload_part(Path.parse("parts"), upload, 1, 65536, body)
    var parts = List[CompletedPart]()
    parts.append(CompletedPart(1, etag))
    _ = store.complete_upload(Path.parse("parts"), upload, parts, WritePrecondition.none())
    assert_true(store.head(Path.parse("parts")).user_metadata.is_empty())


def test_a_copy_keeps_the_metadata_whole_and_in_parts() raises:
    """CopyObject copies the source's metadata; a copy in UploadPartCopy
    parts creates its upload with the metadata the HEAD of the source
    answered."""
    var store = _store("meta-copy", _PART)
    _put(store, "small", _bytes("small"), _opts("w-6"))
    var small = store.head(Path.parse("small"))
    _ = store.copy_object(Path.parse("small"), small.etag, Path.parse("small-copy"))
    assert_true(store.head(Path.parse("small-copy")).user_metadata == _token("w-6"))
    _put(store, "big", _pattern(2 * _PART + _MIB, 2), _opts("w-7"))
    var big = store.head(Path.parse("big"))
    _ = store.copy_object(Path.parse("big"), big.etag, Path.parse("big-copy"))
    assert_equal(FakeS3Connector.shared().meta_headers("meta-copy", "big-copy"), _wire("w-7"))
    assert_true(store.head(Path.parse("big-copy")).user_metadata == _token("w-7"))


def test_a_refused_entry_never_reaches_the_wire() raises:
    """An entry S3 would refuse is refused when it is set, naming its key,
    and the metadata keeps only what it took: the write sends that and
    nothing of the refused entry."""
    var store = _store("meta-refused")
    var m = UserMetadata()
    m.set("kept", "1")
    var refused = String("")
    try:
        m.set("Bad Key", "2")
    except e:
        refused = String(e)
    assert_equal(
        refused,
        String("StoreError[MALFORMED] user metadata key 'Bad Key': the byte 0x20 at 3 cannot be in a header name"),
    )
    _put(store, "obj", _bytes("body"), PutOptions(user_metadata=m^))
    assert_equal(FakeS3Connector.shared().meta_headers("meta-refused", "obj"), String("x-amz-meta-kept: 1\r\n"))


# ---- the content type --------------------------------------------------------

comptime _OCTETS = "application/octet-stream"


def _typed(type_text: String = _OCTETS) raises -> PutOptions:
    return PutOptions(content_type=ContentType(type_text))


def test_a_put_object_carries_the_content_type() raises:
    var store = _store("type-put")
    _put(store, "obj", _bytes("hello"), _typed())
    assert_equal(FakeS3Connector.shared().content_type("type-put", "obj"), String(_OCTETS))
    assert_equal(FakeS3Connector.shared().meta_headers("type-put", "obj"), String(""))


def test_a_put_stream_in_parts_carries_the_content_type_on_its_upload() raises:
    """A body past the pieces is a multipart upload: its
    CreateMultipartUpload carries the content type beside the metadata."""
    var store = _store("type-parts")
    var opts = PutOptions(user_metadata=_token("w-ct"), content_type=ContentType("text/csv"))
    _put(store, "big", _pattern(_PART + 1000, 3), opts)
    assert_equal(FakeS3Connector.shared().content_type("type-parts", "big"), String("text/csv"))
    assert_equal(FakeS3Connector.shared().meta_headers("type-parts", "big"), _wire("w-ct"))
    assert_equal(store.head(Path.parse("big")).size, Int64(_PART + 1000))


def test_put_stream_sha256_carries_the_content_type() raises:
    var store = _store("type-sha")
    var data = _bytes("checked body")
    var body = _Source(data.copy())
    _ = store.put_stream_sha256(
        Path.parse("obj"), WritePrecondition.if_none_match_star(), 65536, body, sha256(Span(data)), _typed()
    )
    assert_equal(FakeS3Connector.shared().content_type("type-sha", "obj"), String(_OCTETS))


def test_create_upload_carries_the_content_type_to_the_completed_object() raises:
    var store = _store("type-upload")
    var path = Path.parse("obj")
    var upload = store.create_upload(path, _typed("text/plain; charset=utf-8"))
    var body = _Source(_bytes("one part"))
    var etag = store.upload_part(path, upload, 1, 65536, body)
    var parts = List[CompletedPart]()
    parts.append(CompletedPart(1, etag))
    _ = store.complete_upload(path, upload, parts, WritePrecondition.none())
    assert_equal(FakeS3Connector.shared().content_type("type-upload", "obj"), String("text/plain; charset=utf-8"))


def test_a_write_that_names_no_content_type_sends_none() raises:
    """No Content-Type goes out unless the write names one: a PutObject,
    a multipart upload of a long body and an upload of create_upload."""
    var store = _store("type-none")
    _put(store, "obj", _bytes("first"), _typed())
    _put(store, "obj", _bytes("second"))
    assert_equal(FakeS3Connector.shared().content_type("type-none", "obj"), String(""))
    _put(store, "big", _pattern(_PART + 1, 4), _opts("w-n"))
    assert_equal(FakeS3Connector.shared().content_type("type-none", "big"), String(""))
    var upload = store.create_upload(Path.parse("parts"))
    var body = _Source(_bytes("p"))
    var etag = store.upload_part(Path.parse("parts"), upload, 1, 65536, body)
    var parts = List[CompletedPart]()
    parts.append(CompletedPart(1, etag))
    _ = store.complete_upload(Path.parse("parts"), upload, parts, WritePrecondition.none())
    assert_equal(FakeS3Connector.shared().content_type("type-none", "parts"), String(""))


def test_the_content_type_field_is_none_for_none() raises:
    assert_false(Bool(s3_content_type_field(None)))
    assert_equal(s3_content_type_field(ContentType(_OCTETS)).value(), String(_OCTETS))


# ---- what HEAD reads back ----------------------------------------------------


def _raw_put(bucket: String, key: String, header: String) raises:
    """A PutObject of an empty body carrying `header`, sent to the shared
    fake as another client would send it."""
    var fake = FakeS3Connector.shared()
    _ = fake.serve(
        _bytes(
            String("PUT /") + bucket + "/" + key + " HTTP/1.1\r\nHost: 127.0.0.1\r\n" + header
            + "\r\nContent-Length: 0\r\n\r\n"
        )
    )


def test_head_lower_cases_a_key_another_writer_sent_mixed_case() raises:
    _raw_put("meta-mixed", "obj", "X-Amz-Meta-Color: red")
    assert_equal(FakeS3Connector.shared().meta_headers("meta-mixed", "obj"), String("X-Amz-Meta-Color: red\r\n"))
    var meta = _store("meta-mixed").head(Path.parse("obj"))
    assert_equal(len(meta.user_metadata), 1)
    assert_equal(meta.user_metadata.key_at(0), String("color"))
    assert_equal(meta.user_metadata.get("COLOR").value(), String("red"))


def test_head_answers_metadata_objectstore_would_not_write_as_it_came() raises:
    """An object another writer gave metadata past S3's 2 KiB (an
    S3-compatible server may take it) still answers HEAD, its metadata as
    it came: a read neither fails nor drops an entry."""
    var big = String("v") * 3000
    _raw_put("meta-over", "obj", String("X-Amz-Meta-Big: ") + big)
    var meta = _store("meta-over").head(Path.parse("obj"))
    assert_equal(meta.size, Int64(0))
    assert_equal(len(meta.user_metadata), 1)
    assert_equal(meta.user_metadata.get("big").value(), big)
    assert_equal(meta.user_metadata.byte_size(), 3003)


def test_the_request_field_is_none_for_none_and_an_absent_map_is_none() raises:
    assert_false(Bool(s3_metadata_field(UserMetadata())))
    var field = s3_metadata_field(_token("w"))
    assert_equal(len(field.value()), 2)
    assert_equal(field.value()["write-token"], String("w"))
    assert_true(s3_user_metadata(None).is_empty())


def main() raises:
    test_a_put_object_carries_the_metadata_lower_case_and_head_answers_it()
    test_a_put_stream_in_parts_carries_the_metadata_on_its_upload()
    test_put_stream_sha256_carries_the_metadata()
    test_create_upload_carries_the_metadata_to_the_completed_object()
    test_a_write_that_names_none_sends_none_and_leaves_none()
    test_a_copy_keeps_the_metadata_whole_and_in_parts()
    test_a_refused_entry_never_reaches_the_wire()
    test_head_lower_cases_a_key_another_writer_sent_mixed_case()
    test_head_answers_metadata_objectstore_would_not_write_as_it_came()
    test_the_request_field_is_none_for_none_and_an_absent_map_is_none()
    test_a_put_object_carries_the_content_type()
    test_a_put_stream_in_parts_carries_the_content_type_on_its_upload()
    test_put_stream_sha256_carries_the_content_type()
    test_create_upload_carries_the_content_type_to_the_completed_object()
    test_a_write_that_names_no_content_type_sends_none()
    test_the_content_type_field_is_none_for_none()
    print("OK")
