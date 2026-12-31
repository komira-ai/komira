# =============================================================================
# job_supervisor/s3_store.mojo: S3 (or S3-compatible) object stores for
# the supervisor, from flags.
# =============================================================================
#
# The supervisor takes its binary store and log store as any objectstore
# `ConditionalWriteStore`. This file is the ready-made S3 choice: an
# `S3ConditionalStore` (objectstore_s3) per bucket, signed with the AWS
# default credential chain (environment, shared profile, web identity,
# container endpoint, instance metadata), resolved when the store is built so
# a supervisor with no credential is refused before it spawns anything.
#
#   --s3-binary-bucket=NAME  the bucket --binary-key is read from
#   --s3-log-bucket=NAME     the bucket logs and crash reports are written to
#   --s3-endpoint=URL        an S3-compatible endpoint (path-style addressing);
#                            ABSENT means AWS's own regional endpoint, which is
#                            HTTPS-only, so absence selects TLS. A given
#                            endpoint's scheme selects the transport.
#   --s3-region=REGION       the signing region (default us-east-1)
#
# `run_job_supervisor_on_s3` builds the stores the flags name over the
# transport the endpoint selects and runs `run_job_supervisor`, its beats on
# the reactor of the caller's runtime. Each store's own requests are sent on a
# reactor of that runtime's sink, which the store's factory (`_s3_reactor`)
# opens on the host's backend.
#
# The credential chain's own inputs (AWS_ACCESS_KEY_ID and the rest) stay on
# the environment and the filesystem, where the AWS SDKs put them: they are
# secret material, and argv is readable by every user on the host.
#
# No pointer type crosses a boundary; the shared credential cache is an
# ArcPointer field, because every clone of a store must sign with the one
# cached credential.
# =============================================================================

from std.builtin.rebind import rebind_var
from std.memory import ArcPointer
from std.sys.info import CompilationTarget

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.runtime_trait import Runtime

from aws_core.aws_send import AwsConnectorTransport
from aws_core.credential import AwsCredential
from aws_core.credential_chain import AwsCredentialParams
from aws_core.credential_transport import (
    CredentialHttpRequest,
    CredentialHttpResponse,
    CredentialTransport,
)
from aws_core.creds_source import AwsCredsSource, DefaultChainCredsSource
from aws_core.sources import ProcessEnv, ProcessFiles, SystemAwsClock
from http_client.client import HttpClientConfig
from http_client.tls_connector import (
    TlsConnector,
    build_unpinned_public_ca_tls_connector,
)
from http_core.transport.io_stream import Connector
from http_core.transport.kernel_tcp import KernelTcpConnector
from objectstore_s3.conditional_store import S3ConditionalStore
from objectstore_s3.config import S3Config

from job_supervisor.job_supervisor import run_job_supervisor
from job_supervisor.job_supervisor_config import (
    JobSupervisorConfig,
    scan_flags,
)
from job_supervisor.job_supervisor_state import JobSupervisorPhase
from job_supervisor.heartbeat_client import HeartbeatReporter


comptime FLAG_S3_BINARY_BUCKET: StaticString = "--s3-binary-bucket"
comptime FLAG_S3_LOG_BUCKET: StaticString = "--s3-log-bucket"
comptime FLAG_S3_ENDPOINT: StaticString = "--s3-endpoint"
comptime FLAG_S3_REGION: StaticString = "--s3-region"


def s3_store_flag_names() -> List[String]:
    """Every flag `S3StoreFlags.from_args` reads."""
    var out = List[String]()
    out.append(String(FLAG_S3_BINARY_BUCKET))
    out.append(String(FLAG_S3_LOG_BUCKET))
    out.append(String(FLAG_S3_ENDPOINT))
    out.append(String(FLAG_S3_REGION))
    return out^


# =============================================================================
# §1: the credential chain.
# =============================================================================
struct S3CredentialTransport(CredentialTransport, Movable, Deinitable):
    """Sends one credential-provider request (STS, the container endpoint,
    instance metadata): `http` in the clear (those endpoints are link-local
    or loopback), `https` over TLS verified against the system public-CA
    trust store, any other scheme refused."""

    def __init__(out self):
        pass

    def send(
        mut self, req: CredentialHttpRequest
    ) raises -> CredentialHttpResponse:
        """Sends `req` on a runtime the chosen transport builds for it."""
        if req.scheme == "https":
            var tls = AwsConnectorTransport[TlsConnector[KernelTcpConnector]](
                build_unpinned_public_ca_tls_connector()
            )
            var res = tls.send(req)
            return CredentialHttpResponse.of_bytes(res.status, Span(res.body))
        if req.scheme == "http":
            var plain = AwsConnectorTransport[KernelTcpConnector](
                KernelTcpConnector.new()
            )
            var res = plain.send(req)
            return CredentialHttpResponse.of_bytes(res.status, Span(res.body))
        raise Error(_refused_scheme(req.scheme))

    def send[
        RT: Runtime
    ](
        mut self, req: CredentialHttpRequest, mut reactor: Reactor[RT.Sink]
    ) raises -> CredentialHttpResponse:
        """Sends `req` on `reactor`, the reactor of the caller's runtime
        `RT`; it starts no runtime."""
        if req.scheme == "https":
            var tls = AwsConnectorTransport[TlsConnector[KernelTcpConnector]](
                build_unpinned_public_ca_tls_connector()
            )
            var res = tls.send[RT](req, reactor)
            return CredentialHttpResponse.of_bytes(res.status, Span(res.body))
        if req.scheme == "http":
            var plain = AwsConnectorTransport[KernelTcpConnector](
                KernelTcpConnector.new()
            )
            var res = plain.send[RT](req, reactor)
            return CredentialHttpResponse.of_bytes(res.status, Span(res.body))
        raise Error(_refused_scheme(req.scheme))


def _refused_scheme(scheme: String) -> String:
    return (
        "job supervisor credentials: a provider asked for scheme "
        + scheme
        + ", not http or https"
    )


comptime ChainCredsSource = DefaultChainCredsSource[
    ProcessEnv, ProcessFiles, S3CredentialTransport, SystemAwsClock
]


struct SharedChainCreds(AwsCredsSource, Copyable, Movable, Deinitable):
    """The AWS default chain behind a shared handle: every copy (every clone
    of a store) signs with the one cached, refreshed credential."""

    var _chain: ArcPointer[ChainCredsSource]

    def __init__(out self, var chain: ChainCredsSource):
        self._chain = ArcPointer[ChainCredsSource](chain^)

    def credentials(mut self) raises -> AwsCredential:
        return self._chain[].credentials()

    def credentials[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink]) raises -> AwsCredential:
        """The shared chain's credential, a refresh's requests sent on
        `reactor`, the reactor of the caller's runtime `RT`."""
        return self._chain[].credentials[RT](reactor)


def shared_chain_creds(region: String) raises -> SharedChainCreds:
    """The default chain for `region`, resolved once now: raises when no
    credential can be found (the message names the setting, never a
    secret)."""
    var params = AwsCredentialParams()
    params.region = region
    var chain = ChainCredsSource(
        params,
        ProcessEnv(),
        ProcessFiles(),
        S3CredentialTransport(),
        SystemAwsClock(),
    )
    _ = chain.credentials()
    return SharedChainCreds(chain^)


# =============================================================================
# §2: the stores.
# =============================================================================
comptime SupervisorS3Store[RT: Runtime, C: Connector] = S3ConditionalStore[
    RT, C, SharedChainCreds, SystemAwsClock
]
"""A supervisor object store: one S3 bucket over transport `C`, its requests
sent on a reactor of runtime `RT`'s sink."""


def s3_plain_connector() raises -> KernelTcpConnector:
    return KernelTcpConnector.new()


def s3_tls_connector() raises -> TlsConnector[KernelTcpConnector]:
    """The unpinned public-CA TLS connector, verification on. Unpinned
    because AWS addresses a bucket in the HOST name: a connector pinned to
    one server name could reach one bucket. There is no verify-skipping
    variant: this transport carries the binary the supervisor executes."""
    return build_unpinned_public_ca_tls_connector()


def _s3_reactor[RT: Runtime]() raises -> Reactor[RT.Sink]:
    """A reactor of `RT`'s sink, on the host's own backend, for a store to
    send its requests on."""
    comptime assert RT.Sink == NoopSink, (
        "job_supervisor: the runtime's sink must be NoopSink (a store's"
        " reactor is a Reactor[NoopSink])"
    )
    var backend = BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    return rebind_var[Reactor[RT.Sink]](
        Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), backend)
    )


def make_s3_store[
    RT: Runtime,
    C: Connector,
](
    mk_connector: def () raises thin -> C,
    mk_reactor: def () raises thin -> Reactor[RT.Sink],
    bucket: String,
    region: String,
    endpoint: Optional[String],
) raises -> SupervisorS3Store[RT, C]:
    """A store on `bucket`: AWS's regional endpoint when `endpoint` is None,
    else that S3-compatible endpoint. Built now, so a bad endpoint or a
    missing credential raises here."""
    var config: S3Config
    if endpoint:
        config = S3Config.custom_endpoint(region, endpoint.value())
    else:
        config = S3Config.aws(region)
    return SupervisorS3Store[RT, C].built(
        String(bucket),
        config^,
        mk_connector,
        mk_reactor,
        HttpClientConfig.defaults(),
        shared_chain_creds(region),
        SystemAwsClock(),
    )


# =============================================================================
# §3: the flags, and the run.
# =============================================================================
struct S3StoreFlags(Movable):
    """The S3 store flags (module header)."""

    var binary_bucket: Optional[String]
    var log_bucket: Optional[String]
    var endpoint: Optional[String]
    var region: String

    def __init__(
        out self,
        var binary_bucket: Optional[String],
        var log_bucket: Optional[String],
        var endpoint: Optional[String],
        var region: String,
    ):
        self.binary_bucket = binary_bucket^
        self.log_bucket = log_bucket^
        self.endpoint = endpoint^
        self.region = region^

    @staticmethod
    def from_args(
        args: List[String], other_flags: List[String] = List[String]()
    ) raises -> S3StoreFlags:
        """Parse the S3 store flags out of `args` (without the program
        name); `other_flags` (e.g. `job_supervisor_flag_names()`) are
        skipped rather than refused. A flag given empty is refused."""
        var known = s3_store_flag_names()
        for i in range(len(other_flags)):
            known.append(other_flags[i])
        var f = scan_flags(args, known)
        var names = s3_store_flag_names()
        for i in range(len(names)):
            var v = f.get(names[i])
            if v and v.value().byte_length() == 0:
                raise Error(String("job supervisor: ") + names[i] + " is empty")
        var region = f.get(String(FLAG_S3_REGION))
        return S3StoreFlags(
            f.get(String(FLAG_S3_BINARY_BUCKET)),
            f.get(String(FLAG_S3_LOG_BUCKET)),
            f.get(String(FLAG_S3_ENDPOINT)),
            region.value() if region else String("us-east-1"),
        )

    def uses_tls(self) -> Bool:
        """True iff the stores must dial TLS: no endpoint (AWS itself, HTTPS
        only) or an https:// endpoint."""
        if not self.endpoint:
            return True
        return self.endpoint.value().lower().startswith(String("https://"))


def _store_or_none[
    RT: Runtime,
    C: Connector,
](
    mk_connector: def () raises thin -> C,
    bucket: Optional[String],
    s3: S3StoreFlags,
) raises -> Optional[SupervisorS3Store[RT, C]]:
    if not bucket:
        return None
    return Optional[SupervisorS3Store[RT, C]](
        make_s3_store[RT, C](
            mk_connector,
            _s3_reactor[RT],
            bucket.value(),
            s3.region,
            s3.endpoint,
        )
    )


def run_job_supervisor_on_s3[
    RT: Runtime,
    R: HeartbeatReporter,
](
    var config: JobSupervisorConfig,
    var reporter: R,
    s3: S3StoreFlags,
    mut reactor: Reactor[RT.Sink],
) raises -> JobSupervisorPhase:
    """`run_job_supervisor` with the S3 stores `s3` names, over the transport
    its endpoint selects (the branch monomorphises the whole run, so no path
    can mix the two), every beat's I/O on the caller's `reactor` of its
    runtime `RT`."""
    if s3.uses_tls():
        comptime T = TlsConnector[KernelTcpConnector]
        return run_job_supervisor[RT, R, SupervisorS3Store[RT, T]](
            config^,
            reporter^,
            _store_or_none[RT, T](s3_tls_connector, s3.binary_bucket, s3),
            _store_or_none[RT, T](s3_tls_connector, s3.log_bucket, s3),
            reactor,
        )
    comptime P = KernelTcpConnector
    return run_job_supervisor[RT, R, SupervisorS3Store[RT, P]](
        config^,
        reporter^,
        _store_or_none[RT, P](s3_plain_connector, s3.binary_bucket, s3),
        _store_or_none[RT, P](s3_plain_connector, s3.log_bucket, s3),
        reactor,
    )
