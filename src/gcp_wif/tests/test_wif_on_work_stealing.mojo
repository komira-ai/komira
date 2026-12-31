# =============================================================================
# test_wif_on_work_stealing.mojo — gcp_wif's calls from a task on
# WorkStealingRuntime
# =============================================================================
#
# docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime": every worker of `WorkStealingRuntime` marks its thread as one
# that drives a runtime, and building a `BlockingRuntime` on a marked thread
# raises `NestedRuntimeError`. A library that started a private runtime for
# its own I/O would fail by that name when a service calls it from a task.
#
# Each task here makes one gcp_wif call in one step, on a worker:
#
#   - a JWT minted by `WifTokenMinter` over
#     `CachingTokenSource[AwsWifTokenFetcher]`: both legs, the STS exchange
#     and signJwt, each over its own scripted connector;
#   - a token from `ExternalAccountFetcher` that impersonates: a file
#     subject, the exchange and generateAccessToken;
#   - a mint whose signJwt answers 403, which must end with the minter's
#     own refusal and not with a runtime the call started.
#
# Every send goes over a http_core `ScriptedConnector` (canned HTTP/1.1
# answers, no socket), on the reactor the task passes in. The task finishes
# DONE with what the call returned, and says whether its thread was marked,
# so a pass is a call made on a worker and not on the thread that spawned
# it.
#
# The reactor. http_client sends on a `Reactor[RT.Sink]`, and a task holds
# no `Reactor` between steps (the `StealableTask` rule), so each step makes
# one of its own for the call: a BACKEND_MOCK reactor, which opens no
# descriptor, since a ScriptedConnector has no socket to wait on. `RT` is
# the runtime the task runs on, `WorkStealingRuntime`, whose `Sink` is
# `NoopSink`.
#
# No clock and no sleep: each test joins its tasks. No real credential:
# AWS's published documentation key pair, and synthetic answers.
# =============================================================================

from std.memory import ArcPointer
from std.testing import assert_equal, assert_false

from containers.slab import Slab

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.runtime.nested_runtime import thread_drives_runtime
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingJoinHandle,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_DONE,
    OUTCOME_ERR,
    StealableTask,
    TaskStep,
)
from aws_core import AwsCredential, FixedClock, StaticCredsSource
from gcp_core import CachingTokenSource, FixedWallClock, MapFiles, parse_gcp_status
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from retry import ManualClock

from gcp_wif import (
    AwsWifTokenFetcher,
    ExternalAccountFetcher,
    JWT_SUBJECT_TOKEN_TYPE,
    WifTokenMinter,
    parse_external_account,
)


comptime TIMEOUT_US: Int = 5_000_000
comptime REGION = "us-east-1"
comptime NOW_S: Int = 1_790_856_000  # 2026-10-01T12:00:00Z
comptime AWS_AUDIENCE = (
    "//iam.googleapis.com/projects/1234567890/locations/global/"
    "workloadIdentityPools/example-pool/providers/example-aws"
)
comptime FILE_AUDIENCE = (
    "//iam.googleapis.com/projects/1234567890/locations/global/"
    "workloadIdentityPools/ci-pool/providers/ci-oidc"
)
comptime IMP_URL = (
    "https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/"
    "deployer@demo-project.example:generateAccessToken"
)
comptime TOKEN_FILE = "/var/run/ci/oidc-token"
comptime OIDC = "eyJhbGciOiJSUzI1NiJ9.eyJzdWIiOiJjaSJ9.OIDC-FAKE"
comptime SA = "signer@example-project.iam.gserviceaccount.com"
comptime JWT_AUD = "https://ingest.example.com"
comptime FEDERATED = "ya29.FEDERATED-FAKE"
comptime IMPERSONATED = "ya29.IMPERSONATED-FAKE"
comptime SIGNED = "eyJhbGciOiJSUzI1NiJ9.eyJpc3MiOiJmYWtlIn0.SIGNATURE-FAKE"
comptime REFUSAL_BODY = (
    '{"error":{"code":403,"message":"permission denied on sa",'
    '"status":"PERMISSION_DENIED"}}'
)

comptime _MINT: Int = 0  # WifTokenMinter.mint_jwt over the AWS fetcher
comptime _EXTERNAL: Int = 1  # ExternalAccountFetcher.fetch, impersonating
comptime _MINT_REFUSED: Int = 2  # WifTokenMinter.mint_jwt, signJwt answers 403

comptime AwsFetcher = AwsWifTokenFetcher[
    ScriptedConnector, StaticCredsSource, FixedClock
]
comptime Source = CachingTokenSource[AwsFetcher, ManualClock]
comptime Minter = WifTokenMinter[ScriptedConnector, Source, FixedClock]
comptime FileFetcher = ExternalAccountFetcher[
    ScriptedConnector, ScriptedConnector, MapFiles, FixedWallClock
]


# =============================================================================
# Fixtures. Every answer SYNTHETIC, written from the documented schemas.
# =============================================================================


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _http(status_line: String, body: String) -> List[UInt8]:
    """An answer that closes the connection after it."""
    return _bytes(
        String("HTTP/1.1 ")
        + status_line
        + "\r\nContent-Length: "
        + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n"
        + body
    )


def _sts_ok() -> List[UInt8]:
    return _http(
        String("200 OK"),
        String('{"access_token":"') + FEDERATED + '","issued_token_type":'
        + '"urn:ietf:params:oauth:token-type:access_token","token_type":'
        + '"Bearer","expires_in":3600}',
    )


def _signjwt_ok() -> List[UInt8]:
    return _http(
        String("200 OK"), String('{"keyId":"fake-key-id","signedJwt":"') + SIGNED + '"}'
    )


def _iam_ok() -> List[UInt8]:
    # expireTime 1800 s after NOW_S.
    return _http(
        String("200 OK"),
        String('{"accessToken":"') + IMPERSONATED
        + '","expireTime":"2026-10-01T12:30:00Z"}',
    )


def _capture() -> ArcPointer[List[UInt8]]:
    return ArcPointer[List[UInt8]](List[UInt8]())


def _text(cap: ArcPointer[List[UInt8]]) -> String:
    return String(unsafe_from_utf8=Span(cap[]))


def _client(
    var script: List[UInt8], shared: ArcPointer[List[UInt8]]
) -> HttpClient[ScriptedConnector]:
    """One answer, and a write capture. Reports TLS so the client's https
    scheme check passes; no handshake runs."""
    return HttpClient[ScriptedConnector].with_request_timeout_us(
        ScriptedConnector.with_stream_tls(
            ScriptedStream.from_read_script_with_capture(script^, shared)
        ),
        TIMEOUT_US,
    )


def _minter(
    var signjwt: List[UInt8],
    sts_cap: ArcPointer[List[UInt8]],
    iam_cap: ArcPointer[List[UInt8]],
) raises -> Minter:
    var cred = AwsCredential(
        String("AKIAIOSFODNN7EXAMPLE"),
        String("wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"),
        String("FwoGZXIvYXdzEXAMPLE+SESSION/TOKEN=="),
    )
    var fetcher = AwsFetcher(
        _client(_sts_ok(), sts_cap),
        StaticCredsSource(cred^),
        FixedClock(NOW_S),
        String(REGION),
        String(AWS_AUDIENCE),
    )
    return Minter(
        _client(signjwt^, iam_cap),
        Source(fetcher^, ManualClock(0)),
        FixedClock(NOW_S),
    )


def _file_fetcher() raises -> FileFetcher:
    var text = (
        String('{"type":"external_account","audience":"') + FILE_AUDIENCE
        + '","subject_token_type":"' + JWT_SUBJECT_TOKEN_TYPE
        + '","token_url":"https://sts.googleapis.com/v1/token",'
        + '"service_account_impersonation_url":"' + IMP_URL + '",'
        + '"credential_source":{"file":"' + TOKEN_FILE + '"}}'
    )
    var files = MapFiles()
    files.put(String(TOKEN_FILE), String(OIDC))
    return FileFetcher(
        parse_external_account(text),
        _client(List[UInt8](), _capture()),
        _client(_sts_ok(), _capture()),
        _client(_iam_ok(), _capture()),
        files^,
        FixedWallClock(Int64(NOW_S)),
    )


# =============================================================================
# The calls, each made on a reactor of the step's own.
# =============================================================================


def _call(kind: Int) raises -> String:
    """The gcp_wif call of `kind` and what it returned. A mint also names
    the bearer signJwt was sent with, read back from its capture."""
    var reactor = Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK)
    if kind == _EXTERNAL:
        var source = CachingTokenSource(_file_fetcher(), ManualClock(0))
        return source.access_token[_Rt](reactor)
    var sts_cap = _capture()
    var iam_cap = _capture()
    var answer = _signjwt_ok()
    if kind == _MINT_REFUSED:
        answer = _http(String("403 Forbidden"), String(REFUSAL_BODY))
    var m = _minter(answer^, sts_cap, iam_cap)
    var jwt = m.mint_jwt[_Rt](String(SA), String(JWT_AUD), reactor)
    var bearer = String("\r\nauthorization: Bearer ") + FEDERATED + "\r\n"
    return jwt + (
        String(" bearer federated") if bearer in _text(iam_cap) else String(
            " bearer missing"
        )
    )


struct _WifCall(StealableTask):
    """A task whose one step makes the gcp_wif call of `kind`. It finishes
    DONE with "marked " or "unmarked " (whether its thread drives a
    runtime), then what the call returned; ERR with the call's message."""

    comptime Output = String

    var kind: Int

    def __init__(out self, kind: Int):
        self.kind = kind

    def step(mut self, mut io: StepIo) -> TaskStep[String]:
        var mark = String("marked ") if thread_drives_runtime() else String(
            "unmarked "
        )
        try:
            return TaskStep[String].done(mark + _call(self.kind))
        except e:
            return TaskStep[String].error(String(e))


comptime _Rt = WorkStealingRuntime[_WifCall]
"""The runtime the tasks run on, and the `RT` of each gcp_wif call."""


def _runtime(workers: Int, max_tasks: Int) raises -> _Rt:
    return _Rt(
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=max_tasks,
            worker_threads=Optional[Int](workers),
        )
    )


def _join_done(var handle: WorkStealingJoinHandle[_WifCall]) raises -> String:
    """Join a task that must finish DONE; its value. A task that ended ERR
    fails here with its message, so a NestedRuntimeError is named."""
    var outcome = handle^.join()
    if outcome.kind() != OUTCOME_DONE:
        raise Error(
            String("the task did not finish DONE: ") + outcome.message()
        )
    return outcome.take_value()


# =============================================================================
# The tests.
# =============================================================================


def test_mint_from_a_work_stealing_task_needs_no_runtime_of_its_own() raises:
    """A task on a worker mints a JWT through both legs, on every task of a
    batch larger than the worker count: signJwt answers the signed JWT, it
    was sent the federated token from the exchange as its bearer, and each
    call ran on a marked worker thread. The spawning thread is not
    marked."""
    var rt = _runtime(3, 16)
    var handles = Slab[WorkStealingJoinHandle[_WifCall]]()
    for _ in range(9):
        handles.append(rt.spawn(_WifCall(_MINT)))
    for _ in range(len(handles)):
        var last = handles.pop()
        assert_equal(
            _join_done(last.take()),
            String("marked ") + SIGNED + " bearer federated",
        )
    assert_false(thread_drives_runtime())
    _ = rt^


def test_external_account_token_from_a_work_stealing_task() raises:
    """A task on a worker gets an impersonated token from
    `CachingTokenSource` over `ExternalAccountFetcher` (file subject,
    exchange, generateAccessToken) on a marked worker thread."""
    var rt = _runtime(2, 4)
    var done = _join_done(rt.spawn(_WifCall(_EXTERNAL)))
    assert_equal(done, String("marked ") + IMPERSONATED)
    _ = rt^


def test_a_refused_mint_from_a_work_stealing_task_ends_with_its_own_error() raises:
    """A mint from a task whose signJwt answers 403 ends ERR with the
    minter's whole refusal, which quotes no body byte and no token, and
    not with a runtime the call started."""
    var rt = _runtime(2, 4)
    var handle = rt.spawn(_WifCall(_MINT_REFUSED))
    var outcome = handle^.join()
    assert_equal(outcome.kind(), OUTCOME_ERR)
    var msg = outcome.message()
    assert_equal(
        msg,
        String("gcp_wif: signJwt refused: ")
        + parse_gcp_status(
            String("POST"),
            String("IAMCredentials.SignJwt"),
            403,
            _bytes(String(REFUSAL_BODY)),
        ).message(),
    )
    assert_false(FEDERATED in msg, msg)
    assert_false("NestedRuntimeError" in msg, msg)
    _ = rt^


def main() raises:
    test_mint_from_a_work_stealing_task_needs_no_runtime_of_its_own()
    test_external_account_token_from_a_work_stealing_task()
    test_a_refused_mint_from_a_work_stealing_task_ends_with_its_own_error()
    print("PASS gcp_wif calls on WorkStealingRuntime")
