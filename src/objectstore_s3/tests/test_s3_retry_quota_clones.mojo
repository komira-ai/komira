# A clone of S3Fs or of S3ConditionalStore pays for its retries from its
# OWN AwsRetryQuota. A store is one client and botocore keeps one quota per
# client; a clone builds its own store, so a clone whose original has spent
# its quota still retries, and a clone that shared the original's quota
# would not.
#
# Each store dials one ScriptedConnector from the factory, armed with:
#   a 500 then the 206: the first read is retried and succeeds, and the
#     success puts back what its retry cost (the quota is full again);
#   QUOTA / COST pairs of 500s: each read is retried once and fails, and a
#     failed call puts nothing back, so the quota is spent;
#   a 500 then the 206: with the quota spent, the read meets the 500, is
#     not retried, and raises; the original's next read takes the 206,
#     which shows the read before made one attempt (a retried one would
#     have taken it and returned). Succeeding first time, it puts back 1,
#     less than a retry costs;
#   a 500 then the 206: never reached by the original.
# Every pair must be met in step: a spending read that was not retried, or a
# quota that allowed one retry more or fewer, leaves a 500 where the script
# expects the 206, or the 206 where it expects a 500. A store with no quota
# retries the spent read and returns. The clone, taken after, reads once and
# must be retried past a 500 to the 206 (from its own connector's first two
# answers). A clone sharing the original's store, and so its quota, would
# meet the last pair with 1 left: its 500 would not be retried. Retries
# wait 1 ms.
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import (
    AWS_RETRY_COST,
    AWS_RETRY_QUOTA_CAPACITY,
    AwsCredential,
    FixedClock,
    StaticCredsSource,
)
from byte_buffer.shared_aligned_buffer import SharedAlignedBuffer
from byte_buffer.heap_region import HeapRegion
from http_client.client import HttpClientConfig
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from objectstore.path import Path
from objectstore_s3 import (
    AddressingStyle,
    S3ConditionalStore,
    S3Config,
    S3Fs,
)
from retry import Backoff, Jitter, RetryPolicy


comptime _RT = BlockingRuntime[NoopSink]
comptime _Fs = S3Fs[_RT, ScriptedConnector, StaticCredsSource, FixedClock]
comptime _Cond = S3ConditionalStore[_RT, ScriptedConnector, StaticCredsSource, FixedClock]


def _reactor() raises -> Reactor[NoopSink]:
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK)

comptime _SPENDING_READS = AWS_RETRY_QUOTA_CAPACITY // AWS_RETRY_COST
"""The failed reads, each retried once, that spend a full quota."""


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _text(b: List[UInt8]) -> String:
    return String(unsafe_from_utf8=Span(b))


def _buf_text(b: SharedAlignedBuffer[HeapRegion]) -> String:
    var view = b.view_range_ro(0, b.len())
    return String(unsafe_from_utf8=view.into_span())


def _config() raises -> S3Config:
    return S3Config(
        "us-east-1",
        endpoint="http://127.0.0.1:9000",
        addressing=AddressingStyle.path(),
        retry=RetryPolicy(
            Backoff(initial_ms=1, multiplier=2.0, max_ms=2, jitter=Jitter.full()),
            max_attempts=2,
            deadline_ms=Int64(60_000),
        ),
    )


def _creds() -> StaticCredsSource:
    return StaticCredsSource(
        AwsCredential(
            String("AKIDEXAMPLE"),
            String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"),
            String(""),
        )
    )


def _internal_error() -> ScriptedStream:
    var body = String(
        "<Error><Code>InternalError</Code><Message>We encountered an internal"
        " error. Please try again.</Message></Error>"
    )
    return ScriptedStream.from_read_script(
        _bytes(
            String("HTTP/1.1 500 Internal Server Error\r\nContent-Length: ")
            + String(body.byte_length())
            + "\r\nConnection: close\r\nContent-Type: application/xml\r\n\r\n"
            + body
        )
    )


def _range_0_3() -> ScriptedStream:
    """The 206 for `bytes=0-3` of a 10-byte object."""
    return ScriptedStream.from_read_script(
        _bytes(
            "HTTP/1.1 206 Partial Content\r\nContent-Length: 4\r\nConnection: close\r\n"
            'ETag: "e1"\r\nContent-Range: bytes 0-3/10\r\n\r\nabcd'
        )
    )


def _mk_quota_script() raises -> ScriptedConnector:
    var c = ScriptedConnector.with_stream(_internal_error())
    c.arm_next(_range_0_3())
    for _ in range(_SPENDING_READS):
        c.arm_next(_internal_error())
        c.arm_next(_internal_error())
    c.arm_next(_internal_error())
    c.arm_next(_range_0_3())
    c.arm_next(_internal_error())
    c.arm_next(_range_0_3())
    return c^


def test_an_s3fs_clone_retries_after_the_original_spent_its_quota() raises:
    var fs = _Fs(
        "lake",
        _config(),
        _mk_quota_script,
        _reactor,
        HttpClientConfig.defaults(),
        _creds(),
        FixedClock(1790000000),
    )
    var file = fs.open("data/a.parquet")
    # A full quota: the 500 is retried.
    assert_equal(_buf_text(fs.read_at(file, 0, 4)), "abcd")
    # Spend it.
    for i in range(_SPENDING_READS):
        var raised = String("")
        try:
            _ = fs.read_at(file, 0, 4)
        except e:
            raised = String(e)
        assert_true(raised.find("status=500").or_else(-1) >= 0, "read " + String(i) + " got: " + raised)
    # Spent: the next 500 is not retried.
    var raised = String("")
    try:
        _ = fs.read_at(file, 0, 4)
    except e:
        raised = String(e)
    assert_true(raised.find("status=500").or_else(-1) >= 0, "the spent read got: " + raised)
    # It made one attempt: the 206 after its 500 is still there.
    assert_equal(_buf_text(fs.read_at(file, 0, 4)), "abcd")
    # The clone's own quota is full: its 500 is retried.
    var clone_fs = fs.clone()
    var clone_file = clone_fs.open("data/a.parquet")
    assert_equal(_buf_text(clone_fs.read_at(clone_file, 0, 4)), "abcd")


def test_an_s3_conditional_store_clone_retries_after_the_original_spent_its_quota() raises:
    var store = _Cond(
        "lake",
        _config(),
        _mk_quota_script,
        _reactor,
        HttpClientConfig.defaults(),
        _creds(),
        FixedClock(1790000000),
    )
    var path = Path.parse("data/a.parquet")
    assert_equal(_text(store.get_range(path, 0, 4)), "abcd")
    for i in range(_SPENDING_READS):
        var raised = String("")
        try:
            _ = store.get_range(path, 0, 4)
        except e:
            raised = String(e)
        assert_true(raised.find("status=500").or_else(-1) >= 0, "read " + String(i) + " got: " + raised)
    var raised = String("")
    try:
        _ = store.get_range(path, 0, 4)
    except e:
        raised = String(e)
    assert_true(raised.find("status=500").or_else(-1) >= 0, "the spent read got: " + raised)
    assert_equal(_text(store.get_range(path, 0, 4)), "abcd")
    var clone_store = store.clone()
    assert_equal(_text(clone_store.get_range(path, 0, 4)), "abcd")


def main() raises:
    test_an_s3fs_clone_retries_after_the_original_spent_its_quota()
    test_an_s3_conditional_store_clone_retries_after_the_original_spent_its_quota()
    print("OK")
