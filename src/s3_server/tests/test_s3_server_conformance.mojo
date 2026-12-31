# The object-store conformance suite (komira_objectstore_conformance) on
# objectstore_s3's `S3ConditionalStore`, over real TCP to `FakeS3`: s3_server
# answering on a loopback port, with every request's signature checked.
#
# The store dials the fake with http_core's KernelTcpConnector, so each of
# its verbs, its streamed verbs and the clones the race case makes on threads
# of their own reach the one server over a connection of their own. S3
# refuses a create of the bytes a key already holds (412), so the suite runs
# with `IdenticalPut.refused()`; run as if the server accepted one, it fails
# exactly the two cases that judge it, which shows the run judges what the
# server answers.

from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import AwsCredential, FixedClock, StaticCredsSource
from http_client.client import HttpClientConfig
from http_core.transport.kernel_tcp import KernelTcpConnector
from komira_objectstore_conformance import IdenticalPut, run_suite
from objectstore.path import Path
from objectstore_s3 import AddressingStyle, S3ConditionalStore, S3Config
from retry import Backoff, Jitter, RetryPolicy
from s3_server import FakeS3, S3AccessKey, S3ServerConfig

# The runtime type the fake serves under: a test program picks it.
comptime _Fake = FakeS3[BlockingRuntime[NoopSink]]


comptime ALL_PASS = (
    "PASS claims\n"
    + "PASS create-only\n"
    + "PASS identical-put\n"
    + "PASS create-race\n"
    + "PASS streamed\n"
    + "PASS range\n"
    + "PASS head\n"
    + "PASS delete\n"
    + "PASS list\n"
    + "PASS pages\n"
)

comptime _KEY_ID = "AKIDEXAMPLE"
comptime _SECRET = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"
# The time both sides read: 2026-09-21T14:13:20Z.
comptime _NOW = 1790000000

comptime _Cond = S3ConditionalStore[
    BlockingRuntime[NoopSink], KernelTcpConnector, StaticCredsSource, FixedClock
]


def _mk_tcp() raises -> KernelTcpConnector:
    return KernelTcpConnector.new()


def _reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_linux():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)


def _fake(bucket: String) raises -> _Fake:
    var keys = List[S3AccessKey]()
    keys.append(S3AccessKey(String(_KEY_ID), String(_SECRET)))
    return _Fake.start(S3ServerConfig(String("us-east-1"), bucket, keys^), _NOW)


def _store(fake: _Fake, bucket: String) raises -> _Cond:
    var config = S3Config(
        "us-east-1",
        endpoint=fake.endpoint(),
        addressing=AddressingStyle.path(),
        retry=RetryPolicy(
            Backoff(initial_ms=1, multiplier=2.0, max_ms=2, jitter=Jitter.full()),
            max_attempts=1,
            deadline_ms=Int64(60_000),
        ),
    )
    var creds = StaticCredsSource(AwsCredential(String(_KEY_ID), String(_SECRET), String("")))
    return _Cond.built(bucket, config^, _mk_tcp, _reactor, HttpClientConfig.defaults(), creds^, FixedClock(_NOW))


def test_s3_on_the_server_passes_every_case() raises:
    """Every case passes, in the suite's order; the run leaves nothing under
    its root, as the client lists it and as the server's own store holds it."""
    var fake = _fake("conformance")
    var store = _store(fake, "conformance")
    var report = run_suite(store, String("suite/"), IdenticalPut.refused())
    var left = store.list_page(Path.parse("suite/"), None, 1000)
    var held = fake.store().list_with_delimiter(Path.parse("suite/"))
    var answered = fake^.stop()
    assert_equal(String(report), String(ALL_PASS))
    assert_true(report.passed())
    assert_equal(len(left.objects), 0, "the run left objects behind")
    assert_equal(len(held.objects), 0, "the server's store kept objects")
    assert_true(answered > 0)


def test_s3_on_the_server_run_as_accepting_identical_creates_fails_those_cases() raises:
    """The server refuses an identical create, so a run that wants it
    accepted fails the identical-put and create-race cases, and only those."""
    var fake = _fake("conformance-identical")
    var store = _store(fake, "conformance-identical")
    var report = run_suite(store, String("suite/"), IdenticalPut.accepted())
    _ = fake^.stop()
    assert_true(not report.passed())
    var failed = report.failed_cases()
    assert_equal(len(failed), 2, String(report))
    assert_equal(failed[0], String("identical-put"))
    assert_equal(failed[1], String("create-race"))


def main() raises:
    test_s3_on_the_server_passes_every_case()
    test_s3_on_the_server_run_as_accepting_identical_creates_fails_those_cases()
    print("OK")
