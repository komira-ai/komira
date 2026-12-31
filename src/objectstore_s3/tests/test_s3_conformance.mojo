# The object-store conformance suite (komira_objectstore_conformance) on
# `S3ConditionalStore` over komira's fake S3.
#
# The store reaches the process's shared fake (`FakeS3Connector.shared()`):
# its buffered verbs, its streamed verbs and the clones the race case makes
# on threads of their own each dial a connector of their own, and all of
# them must reach one bucket. S3 refuses a create of the bytes a key already
# holds (412), so the suite runs with `IdenticalPut.refused()`; run as if it
# accepted one, it fails exactly the two cases that judge it, which shows
# the run judges what S3 answers.

from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import AwsCredential, FixedClock, StaticCredsSource
from http_client.client import HttpClientConfig
from komira_objectstore_conformance import IdenticalPut, run_suite
from komira_test_fake_s3 import FakeS3Connector
from objectstore.path import Path
from objectstore_s3 import AddressingStyle, S3ConditionalStore, S3Config
from retry import Backoff, Jitter, RetryPolicy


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

comptime _RT = BlockingRuntime[NoopSink]
comptime _Cond = S3ConditionalStore[_RT, FakeS3Connector, StaticCredsSource, FixedClock]


def _mk_shared() raises -> FakeS3Connector:
    return FakeS3Connector.shared()


def _reactor() raises -> Reactor[NoopSink]:
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK)


def _store(bucket: String) raises -> _Cond:
    var config = S3Config(
        "us-east-1",
        endpoint="http://127.0.0.1:9000",
        addressing=AddressingStyle.path(),
        retry=RetryPolicy(
            Backoff(initial_ms=1, multiplier=2.0, max_ms=2, jitter=Jitter.full()),
            max_attempts=3,
            deadline_ms=Int64(60_000),
        ),
    )
    var creds = StaticCredsSource(
        AwsCredential(String("AKIDEXAMPLE"), String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"), String(""))
    )
    return _Cond.built(
        bucket, config^, _mk_shared, _reactor, HttpClientConfig.defaults(), creds^, FixedClock(1790000000)
    )


def test_s3_passes_every_case_on_the_fake() raises:
    """Every case passes, in the suite's order, and the run leaves nothing
    under its root."""
    var store = _store("conformance")
    var report = run_suite(store, String("suite/"), IdenticalPut.refused())
    assert_equal(String(report), String(ALL_PASS))
    assert_true(report.passed())
    var left = store.list_page(Path.parse("suite/"), None, 1000)
    assert_equal(len(left.objects), 0, "the run left objects behind")


def test_s3_run_as_accepting_identical_creates_fails_those_cases() raises:
    """S3 refuses an identical create, so a run that wants it accepted
    fails the identical-put and create-race cases, and only those."""
    var store = _store("conformance-identical")
    var report = run_suite(store, String("suite/"), IdenticalPut.accepted())
    assert_true(not report.passed())
    var failed = report.failed_cases()
    assert_equal(len(failed), 2, String(report))
    assert_equal(failed[0], String("identical-put"))
    assert_equal(failed[1], String("create-race"))


def main() raises:
    test_s3_passes_every_case_on_the_fake()
    test_s3_run_as_accepting_identical_creates_fails_those_cases()
    print("OK")
