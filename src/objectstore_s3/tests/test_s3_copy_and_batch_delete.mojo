# CopyObject, UploadPartCopy (copy.mojo) and DeleteObjects (delete.mojo)
# against komira's fake S3, which copies as S3 does (the source's ETag
# tested in the same step, a copy larger than `copy_limit` refused) and
# answers a batch delete with one `<Error>` per key it did not delete (its
# `delete_refused` key).

from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import AwsCredential, FixedClock, StaticCredsSource
from http_client.client import HttpClientConfig
from komira_test_fake_s3 import FakeS3Connector
from objectstore.path import Path
from objectstore.types import STORE_ERR_NOT_FOUND, STORE_ERR_PRECONDITION, StoreError
from objectstore_s3 import (
    AddressingStyle,
    S3ConditionalStore,
    S3Config,
    S3DeleteFailure,
    S3StreamConfig,
    S3_DELETE_OBJECTS_MAX_KEYS,
    S3_MIN_PART_BYTES,
)
from retry import Backoff, Jitter, RetryPolicy


comptime _T0 = 1790000000
comptime _MIB = 1024 * 1024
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


def _mk_copy_limited() raises -> FakeS3Connector:
    """A fake that copies at most one minimum part per request."""
    return FakeS3Connector(copy_limit=S3_MIN_PART_BYTES, record_writes=True)


def _mk_refusing_b() raises -> FakeS3Connector:
    """A fake whose batch delete refuses the key `b`."""
    return FakeS3Connector(delete_refused="b", record_writes=True)


def _mk_recording() raises -> FakeS3Connector:
    return FakeS3Connector(record_writes=True)


def _store(
    bucket: String, mk: def () raises thin -> FakeS3Connector, copy_part_bytes: Int = 5 * 1024 * 1024 * 1024
) raises -> _Cond:
    return _Cond.built(
        bucket, _config(copy_part_bytes), mk, _reactor, HttpClientConfig.defaults(), _creds(), FixedClock(_T0)
    )


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _text(b: List[UInt8]) -> String:
    return String(unsafe_from_utf8=Span(b))


def _kind(e: Error) -> UInt8:
    return StoreError.kind_of(String(e))


def _pattern(n: Int, seed: Int) -> List[UInt8]:
    var out = List[UInt8](capacity=n)
    for i in range(n):
        out.append(UInt8((i * 11 + i // 997 + seed) % 256))
    return out^


def _same(got: List[UInt8], want: List[UInt8]) -> Bool:
    if len(got) != len(want):
        return False
    for i in range(len(got)):
        if got[i] != want[i]:
            return False
    return True


def _writes(store: _Cond) raises -> String:
    """What a recording fake's write verbs did (`~fake/writes` of `lake`),
    read through the store's buffered verbs, whose fake it is."""
    return _text(store.get(Path.parse("~fake/writes")))


def _paths(keys: List[String]) raises -> List[Path]:
    var out = List[Path]()
    for i in range(len(keys)):
        out.append(Path.parse(keys[i]))
    return out^


# ---- copy -------------------------------------------------------------------------


def test_a_copy_is_the_source_under_the_new_key() raises:
    var store = _store("copy", _mk_shared)
    var src = store.put(Path.parse("src/a b+c"), _bytes("copied bytes"))
    var meta = store.copy_object(Path.parse("src/a b+c"), src.etag, Path.parse("dst/one"))
    assert_equal(_text(store.get(Path.parse("dst/one"))), "copied bytes")
    assert_equal(meta.location, "dst/one")
    assert_equal(meta.size, Int64(12))
    assert_equal(meta.etag, store.head(Path.parse("dst/one")).etag)
    # Unconditional, over an object the destination already holds.
    _ = store.put(Path.parse("dst/two"), _bytes("old"))
    _ = store.copy_object(Path.parse("src/a b+c"), "", Path.parse("dst/two"))
    assert_equal(_text(store.get(Path.parse("dst/two"))), "copied bytes")


def test_a_copy_of_a_source_of_another_etag_is_precondition_and_writes_nothing() raises:
    var store = _store("copy-stale", _mk_shared)
    var old = store.put(Path.parse("src"), _bytes("one"))
    _ = store.put(Path.parse("src"), _bytes("two"))
    try:
        _ = store.copy_object(Path.parse("src"), old.etag, Path.parse("dst"))
        raise Error("a copy under a stale ETag was made")
    except e:
        assert_equal(_kind(e), STORE_ERR_PRECONDITION)
        assert_true(String(e).find("CopyObject s3://copy-stale/src").or_else(-1) >= 0, String(e))
    try:
        _ = store.head(Path.parse("dst"))
        raise Error("a refused copy wrote its destination")
    except e:
        assert_equal(_kind(e), STORE_ERR_NOT_FOUND)


def test_a_copy_of_no_source_is_not_found_naming_the_source() raises:
    var store = _store("copy-absent", _mk_shared)
    try:
        _ = store.copy_object(Path.parse("nothing/here"), "", Path.parse("dst"))
        raise Error("a copy of no source was made")
    except e:
        assert_equal(_kind(e), STORE_ERR_NOT_FOUND)
        assert_true(String(e).find("s3://copy-absent/nothing/here").or_else(-1) >= 0, String(e))


def test_a_source_larger_than_one_copy_request_is_copied_in_parts() raises:
    """The fake copies at most 5 MiB a request, as S3 copies at most
    `copy_part_bytes`: a source of 11 MiB is copied as one multipart upload
    of UploadPartCopy parts, completed and none aborted, and arrives
    whole."""
    var store = _store("lake", _mk_copy_limited, S3_MIN_PART_BYTES)
    var data = _pattern(2 * S3_MIN_PART_BYTES + _MIB, 3)
    var src = store.put(Path.parse("big"), data)
    var meta = store.copy_object(Path.parse("big"), src.etag, Path.parse("copy"))
    assert_equal(meta.size, Int64(len(data)))
    assert_equal(meta.etag, store.head(Path.parse("copy")).etag)
    assert_true(_same(store.get(Path.parse("copy")), data), "the copy is not the source")
    var writes = _writes(store)
    assert_true(writes.startswith("created=1 open=0 "), writes)
    assert_true(writes.find(" completed=1 aborted=0 ").or_else(-1) >= 0, writes)


def test_a_source_of_one_copy_request_past_the_fakes_limit_is_refused() raises:
    """With `copy_part_bytes` at S3's 5 GiB the store does not split a
    source of 11 MiB: it sends one CopyObject, which this fake (5 MiB a
    request) refuses, and nothing is written."""
    var store = _store("lake", _mk_copy_limited)
    _ = store.put(Path.parse("big"), _pattern(2 * S3_MIN_PART_BYTES + _MIB, 4))
    try:
        _ = store.copy_object(Path.parse("big"), "", Path.parse("copy"))
        raise Error("the fake copied past its limit")
    except e:
        assert_equal(
            String(e), "StoreError[MALFORMED] CopyObject s3://lake/big status=400 s3_code=InvalidRequest s3_message=fake"
        )
    try:
        _ = store.head(Path.parse("copy"))
        raise Error("a refused copy wrote its destination")
    except e:
        assert_equal(_kind(e), STORE_ERR_NOT_FOUND)


def _mk_replaced_after_head() raises -> FakeS3Connector:
    """A fake that replaces an object right after its first read (the
    copy's HEAD)."""
    return FakeS3Connector(overwrite_after_reads=1, record_writes=True)


def test_a_source_replaced_after_its_head_is_precondition_with_nothing_written() raises:
    """The copy is pinned to the ETag its HEAD read, so a source replaced
    before the CopyObject is refused (412), though the caller named no
    ETag."""
    var store = _store("lake", _mk_replaced_after_head)
    _ = store.put(Path.parse("src"), _bytes("first version"))
    try:
        _ = store.copy_object(Path.parse("src"), "", Path.parse("dst"))
        raise Error("a copy of a replaced source was made")
    except e:
        assert_equal(
            String(e),
            "StoreError[PRECONDITION] CopyObject s3://lake/src status=412 s3_code=PreconditionFailed s3_message=fake",
        )
    try:
        _ = store.head(Path.parse("dst"))
        raise Error("a refused copy wrote its destination")
    except e:
        assert_equal(_kind(e), STORE_ERR_NOT_FOUND)


def test_a_source_replaced_during_a_copy_in_parts_aborts_the_upload() raises:
    """The same, on the multipart path: the first UploadPartCopy is refused,
    the upload is aborted, and that refusal is what is raised."""
    var store = _store("lake", _mk_replaced_after_head, S3_MIN_PART_BYTES)
    _ = store.put(Path.parse("big"), _pattern(S3_MIN_PART_BYTES + _MIB, 5))
    try:
        _ = store.copy_object(Path.parse("big"), "", Path.parse("copy"))
        raise Error("a copy of a replaced source was made")
    except e:
        assert_equal(
            String(e),
            "StoreError[PRECONDITION] UploadPartCopy s3://lake/big status=412 s3_code=PreconditionFailed"
            + " s3_message=fake",
        )
    var writes = _writes(store)
    assert_true(writes.startswith("created=1 open=0 "), writes)
    assert_true(writes.find(" completed=0 aborted=1 ").or_else(-1) >= 0, writes)
    try:
        _ = store.head(Path.parse("copy"))
        raise Error("an aborted copy wrote its destination")
    except e:
        assert_equal(_kind(e), STORE_ERR_NOT_FOUND)


def test_copy_part_bytes_outside_s3s_part_sizes_is_refused() raises:
    for bad in [S3_MIN_PART_BYTES - 1, 5 * 1024 * 1024 * 1024 + 1]:
        try:
            _ = _config(bad)
            raise Error("copy_part_bytes " + String(bad) + " was taken")
        except e:
            assert_equal(
                String(e),
                "S3Config: copy_part_bytes must be 5242880 to 5368709120, got " + String(bad),
            )


# ---- batch delete -------------------------------------------------------------


def test_a_batch_delete_that_fails_one_key_reports_that_key_alone() raises:
    var store = _store("lake", _mk_refusing_b)
    var keys: List[String] = ["a", "b", "c"]
    for i in range(len(keys)):
        _ = store.put(Path.parse(keys[i]), _bytes(keys[i]))
    var failed = store.delete_objects(_paths(keys))
    assert_equal(len(failed), 1)
    assert_equal(failed[0].key, "b")
    assert_equal(failed[0].code, "AccessDenied")
    assert_equal(failed[0].message, "fake")
    assert_equal(String(failed[0]), "b: AccessDenied (fake)")
    assert_equal(_text(store.get(Path.parse("b"))), "b")
    for k in ["a", "c"]:
        try:
            _ = store.head(Path.parse(k))
            raise Error("key " + k + " was not deleted")
        except e:
            assert_equal(_kind(e), STORE_ERR_NOT_FOUND)


def test_a_batch_delete_of_absent_and_escaped_keys_deletes_them_all() raises:
    """A key S3 does not have counts as deleted; a key with XML's special
    characters reaches S3 as itself."""
    var store = _store("batch-escape", _mk_shared)
    var odd = String("a&b<c>'\"d")
    _ = store.put(Path.parse(odd), _bytes("x"))
    var keys: List[String] = [odd, "never-written"]
    var failed = store.delete_objects(_paths(keys))
    assert_equal(len(failed), 0)
    try:
        _ = store.head(Path.parse(odd))
        raise Error("the escaped key was not deleted")
    except e:
        assert_equal(_kind(e), STORE_ERR_NOT_FOUND)


def test_a_batch_delete_past_s3s_limit_is_split_into_requests() raises:
    """S3 takes at most 1000 keys a request (the fake refuses more as
    MalformedXML): one more than that is two requests, every key deleted."""
    var store = _store("batch-split", _mk_shared)
    var keys = List[String]()
    for i in range(S3_DELETE_OBJECTS_MAX_KEYS + 1):
        keys.append(String("k/") + String(i))
    _ = store.put(Path.parse(keys[0]), _bytes("first"))
    _ = store.put(Path.parse(keys[len(keys) - 1]), _bytes("last"))
    var failed = store.delete_objects(_paths(keys))
    assert_equal(len(failed), 0)
    for k in [keys[0], keys[len(keys) - 1]]:
        try:
            _ = store.head(Path.parse(k))
            raise Error("key " + k + " was not deleted")
        except e:
            assert_equal(_kind(e), STORE_ERR_NOT_FOUND)


def test_a_batch_delete_of_no_key_sends_nothing() raises:
    var store = _store("lake", _mk_recording)
    _ = store.put(Path.parse("k"), _bytes("x"))
    var before = _writes(store)
    var failed = store.delete_objects(List[Path]())
    assert_equal(len(failed), 0)
    assert_equal(_writes(store), before)
    assert_true(before.endswith(" deletes=0"), before)


def main() raises:
    test_a_copy_is_the_source_under_the_new_key()
    test_a_copy_of_a_source_of_another_etag_is_precondition_and_writes_nothing()
    test_a_copy_of_no_source_is_not_found_naming_the_source()
    test_a_source_larger_than_one_copy_request_is_copied_in_parts()
    test_a_source_of_one_copy_request_past_the_fakes_limit_is_refused()
    test_a_source_replaced_after_its_head_is_precondition_with_nothing_written()
    test_a_source_replaced_during_a_copy_in_parts_aborts_the_upload()
    test_copy_part_bytes_outside_s3s_part_sizes_is_refused()
    test_a_batch_delete_that_fails_one_key_reports_that_key_alone()
    test_a_batch_delete_of_absent_and_escaped_keys_deletes_them_all()
    test_a_batch_delete_past_s3s_limit_is_split_into_requests()
    test_a_batch_delete_of_no_key_sends_nothing()
    print("OK")
