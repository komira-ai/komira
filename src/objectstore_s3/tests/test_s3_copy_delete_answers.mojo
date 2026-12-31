# CopyObject, UploadPartCopy and DeleteObjects (copy.mojo, delete.mojo)
# against scripted S3 answers: what the store does with an answer S3 should
# not give, and with a source no copy can take. Each request dials a stream
# of its own (every answer closes its connection), so each test's connector
# is armed with one answer per request, in order.

from std.sys.info import CompilationTarget
from std.testing import assert_equal

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import AwsCredential, FixedClock, StaticCredsSource
from http_client.client import HttpClientConfig
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from objectstore.path import Path
from objectstore_s3 import AddressingStyle, S3ConditionalStore, S3Config, S3_MIN_PART_BYTES
from retry import Backoff, Jitter, RetryPolicy


comptime _T0 = 1790000000
comptime _RT = BlockingRuntime[NoopSink]


def _reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_linux():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)


comptime _Cond = S3ConditionalStore[_RT, ScriptedConnector, StaticCredsSource, FixedClock]


def _config() raises -> S3Config:
    return S3Config(
        "us-east-1",
        endpoint="http://127.0.0.1:9000",
        addressing=AddressingStyle.path(),
        retry=RetryPolicy(
            Backoff(initial_ms=1, multiplier=2.0, max_ms=2, jitter=Jitter.full()),
            max_attempts=1,
            deadline_ms=Int64(60_000),
        ),
        copy_part_bytes=S3_MIN_PART_BYTES,
    )


def _creds() -> StaticCredsSource:
    return StaticCredsSource(
        AwsCredential(String("AKIDEXAMPLE"), String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"), String(""))
    )


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _answer(status: Int, reason: String, body: String, headers: String = "") -> ScriptedStream:
    """S3's answer, closing the connection after it."""
    return ScriptedStream.from_read_script(
        _bytes(
            String("HTTP/1.1 ") + String(status) + " " + reason + "\r\nContent-Length: "
            + String(body.byte_length()) + "\r\nConnection: close\r\n" + headers + "\r\n" + body
        )
    )


def _head(size: Int) -> ScriptedStream:
    """A HEAD's answer: no body, the object's length and ETag."""
    return ScriptedStream.from_read_script(
        _bytes(
            String("HTTP/1.1 200 OK\r\nContent-Length: ") + String(size)
            + '\r\nETag: "e"\r\nConnection: close\r\n\r\n'
        )
    )


def _store(mk: def () raises thin -> ScriptedConnector) raises -> _Cond:
    return _Cond.built("b", _config(), mk, _reactor, HttpClientConfig.defaults(), _creds(), FixedClock(_T0))


def _error_of(store: _Cond, source: String) raises -> String:
    try:
        _ = store.copy_object(Path.parse(source), "", Path.parse("dst"))
    except e:
        return String(e)
    raise Error("the copy succeeded")


# ---- copy ---------------------------------------------------------------------------


def _mk_too_large() raises -> ScriptedConnector:
    # One part more than 10000 parts of 5 MiB.
    return ScriptedConnector.with_stream(_head(10000 * S3_MIN_PART_BYTES + 1))


def test_a_source_of_more_than_10000_parts_is_too_large_before_a_copy() raises:
    """Refused after the HEAD alone: no upload is begun (the connector holds
    no answer for one)."""
    assert_equal(
        _error_of(_store(_mk_too_large), "src"),
        "StoreError[TOO_LARGE] CopyObject s3://b/src: a source of 52428800001 bytes is more than 10000 parts"
        + " of 5242880 bytes status=400",
    )


def _mk_copy_without_etag() raises -> ScriptedConnector:
    var c = ScriptedConnector.with_stream(_head(10))
    c.arm_next(_answer(200, "OK", "<CopyObjectResult></CopyObjectResult>"))
    return c^


def test_a_copy_answered_without_an_etag_is_malformed() raises:
    assert_equal(
        _error_of(_store(_mk_copy_without_etag), "src"),
        "StoreError[MALFORMED] CopyObject s3://b/dst: a success without a CopyObjectResult ETag",
    )


def _mk_part_without_etag() raises -> ScriptedConnector:
    var c = ScriptedConnector.with_stream(_head(S3_MIN_PART_BYTES + 1))
    c.arm_next(
        _answer(200, "OK", "<InitiateMultipartUploadResult><UploadId>u1</UploadId></InitiateMultipartUploadResult>")
    )
    c.arm_next(_answer(200, "OK", "<CopyPartResult></CopyPartResult>"))
    c.arm_next(_answer(204, "No Content", ""))
    return c^


def test_a_part_copy_answered_without_an_etag_is_malformed_and_aborts() raises:
    """The part's answer is raised; the abort that follows it is sent (the
    last scripted answer) and its success hides nothing."""
    assert_equal(
        _error_of(_store(_mk_part_without_etag), "src"),
        "StoreError[MALFORMED] UploadPartCopy s3://b/dst: a success without a CopyPartResult ETag",
    )


# ---- batch delete -------------------------------------------------------------------


def _keys() raises -> List[Path]:
    var out = List[Path]()
    out.append(Path.parse("a"))
    out.append(Path.parse("b"))
    return out^


def _mk_names_another_key() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(
        _answer(200, "OK", "<DeleteResult><Error><Key>zzz</Key><Code>AccessDenied</Code></Error></DeleteResult>")
    )


def test_a_batch_answer_naming_a_key_not_asked_for_is_malformed() raises:
    var store = _store(_mk_names_another_key)
    try:
        _ = store.delete_objects(_keys())
        raise Error("an answer about another key was taken")
    except e:
        assert_equal(
            String(e), "StoreError[MALFORMED] DeleteObjects s3://b/a: an answer naming a key not asked for: 'zzz'"
        )


def _mk_bare_error() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(_answer(200, "OK", "<DeleteResult><Error><Key>b</Key></Error></DeleteResult>"))


def test_a_failed_key_without_a_code_or_message_is_reported_with_empty_ones() raises:
    var failed = _store(_mk_bare_error).delete_objects(_keys())
    assert_equal(len(failed), 1)
    assert_equal(String(failed[0]), "b:  ()")


def _mk_refused_request() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(
        _answer(403, "Forbidden", "<Error><Code>AccessDenied</Code><Message>m</Message></Error>")
    )


def test_a_batch_refused_as_a_whole_raises() raises:
    try:
        _ = _store(_mk_refused_request).delete_objects(_keys())
        raise Error("a refused batch returned")
    except e:
        assert_equal(
            String(e), "StoreError[PERMISSION_DENIED] DeleteObjects s3://b/a status=403 s3_code=AccessDenied s3_message=m"
        )


def main() raises:
    test_a_source_of_more_than_10000_parts_is_too_large_before_a_copy()
    test_a_copy_answered_without_an_etag_is_malformed()
    test_a_part_copy_answered_without_an_etag_is_malformed_and_aborts()
    test_a_batch_answer_naming_a_key_not_asked_for_is_malformed()
    test_a_failed_key_without_a_code_or_message_is_reported_with_empty_ones()
    test_a_batch_refused_as_a_whole_raises()
    print("OK")
