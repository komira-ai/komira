# =============================================================================
# test_gcs_grpc_trust.mojo — which server certificates a StorageGrpcBackend
#   accepts: the default trusts public roots only; the trusting connector
#   reaches one private root and still checks the certificate's name.
# =============================================================================
#
# A real `HttpServer[ConnectService]` on 127.0.0.1:0 holds http_core's
# fixture leaf (signed by the fixture root `root_ca.pem`, naming `localhost`
# and `127.0.0.1`; ALPN `h2`, `http/1.1`) and answers
# `/google.storage.v2.Storage/GetObject` with an Object built from the request
# it decoded. On the other thread a real `StorageGrpcBackend` dials it,
# `https://127.0.0.1:<port>`, with the SNI its connector pins.
#
#   1. test_default_connector_refuses_a_private_root: over
#      `build_gcs_tls_connector("localhost")`, the default, GetObject raises
#      the refusal `_assert_refused` checks: a TRANSPORT StoreError whose class is
#      `TlsConnector.connect` (the TLS handshake failed; no public root signs
#      the fixture leaf). Nothing reached the handler (its counter stays 0).
#   2. test_trusting_connector_accepts_its_root: over
#      `build_gcs_tls_connector_trusting(root_ca.pem, "localhost")`, the
#      handshake completes, ALPN selects h2, and one unary GetObject
#      round-trips: the handler saw the bucket's resource name and the key,
#      and the backend maps the handler's Object (generation 7, size 3, etag)
#      onto ObjectMetaRaw. The handler ran once.
#   3. test_trusting_connector_refuses_another_name: the same trusted root,
#      SNI `gcs-emulator.invalid`, a name the leaf does not carry: GetObject
#      raises `_assert_refused`'s refusal and nothing reaches the handler.
#      The chain verifies, so this refusal is the name check's.
#   4. test_trusting_connector_construction: the connector is VERIFY_PEER with
#      SNI pinned to the server name; an empty server name and a root that is
#      not a PEM certificate are refused when it is built, each by its exact
#      message.
#
# The three dialing tests run the same server set-up and differ only in the
# client's connector, so test 2 is the control that the set-up can succeed:
# tests 1 and 3 fail for their trust, not for the harness. The backend keeps
# only the error's class and the length of s2n's text, never the text, and the
# two refusals measured the same length, so they read the same: what tells them apart is the connector, test 2's
# control (same root, the leaf's own name, accepted) and the SNI mutant below.
#
# WHAT IS NOT PROVEN HERE: a server stream (ReadObject) or a client stream
# (WriteObject) over this connection; test_gcs_grpc_backend covers both verbs'
# wire over a scripted connector. That the trusting connector drops the
# public roots: no server here holds a publicly signed certificate.
#
# MUTANTS (product code, each alone, reverted):
#   * build_gcs_tls_connector disables verification: test 1 reds.
#   * build_gcs_tls_connector_trusting disables verification: test 3 reds
#     (the wrong name is accepted).
#   * build_gcs_tls_connector_trusting skips `add_trust_pem`: test 2 reds
#     (and test 4: the non-PEM root is no longer refused).
#   * build_gcs_tls_connector_trusting does not pin SNI: test 3 reds (the
#     client then checks the URL host 127.0.0.1, which the leaf carries).
#   * build_gcs_tls_connector_trusting drops its empty-name check: test 4
#     reds.
#
# THE THREADS: the backend blocks its thread for a call and the server only
# progresses when stepped, so the server is stepped on thread 0 of a
# fork_join pair until thread 1 (the client) sets a stop flag in a
# `finally` (the duet pattern of grpc test_e2e_live_socket, copied).
#
# HERMETIC: in-process server, loopback socket, throwaway certificates staged
# by `test_data`, a static token. No network beyond 127.0.0.1.
# =============================================================================

from std.memory import Pointer
from std.pathlib import Path
from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from atomic_alias import AtomicI64
from fork_join import ForkJoinBody, fork_join

from connect import ConnectService
from gcp_core import StaticTokenSource
from gcp_storage.storage import GetObjectRequest, Object
from http_client.client import HttpClientConfig
from http_client.pool import VERIFY_PEER
from http_core.tls import TlsConfig, tls_init
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig
from proto_codec.proto_binary import PbDecoder, PbEncoder
from retry import SystemClock

from objectstore_gcs import (
    GcsTlsConnector,
    StorageGrpcBackend,
    build_gcs_tls_connector,
    build_gcs_tls_connector_trusting,
)

comptime _RT = BlockingRuntime[NoopSink]
"""The test's runtime, a synchronous caller's: it hands each backend a reactor."""


def _reactor() raises -> Reactor[NoopSink]:
    var backend = BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), backend)


comptime _Backend = StorageGrpcBackend[_RT, GcsTlsConnector, StaticTokenSource, SystemClock]

comptime _GET_OBJECT = "/google.storage.v2.Storage/GetObject"
comptime _BUCKET = "trust-probe"
comptime _KEY = "logs/a.parquet"

comptime _LEAF_CERT = "src/http_core/tests/fixtures/tls/leaf_cert.pem"
comptime _LEAF_KEY = "src/http_core/tests/fixtures/tls/leaf_key.pem"
comptime _ROOT_CA = "src/http_core/tests/fixtures/tls/root_ca.pem"

comptime _SERVER_NAME = "localhost"
comptime _OTHER_NAME = "gcs-emulator.invalid"
# Both refusals: the backend keeps the class of the client's error and the
# length of its text. The length is not fixed: the handshake error carries
# s2n's debug string, which names the source file as the compiler was given
# it, and that path holds the build's output directory name, so the length
# moves with it (an isolation directory named differently changes it). The
# tests pin the class, which is the fixed part, and the byte count's tail.
comptime _REFUSED_PREFIX = (
    "StoreError[TRANSPORT] GetObject gs://trust-probe/logs/a.parquet"
    " status=500 detail=TlsConnector.connect, error text "
)
comptime _REFUSED_SUFFIX = " bytes"


def _assert_refused(raised: String) raises:
    assert_true(
        raised.startswith(String(_REFUSED_PREFIX)),
        "not the TlsConnector.connect refusal: " + raised,
    )
    assert_true(
        raised.endswith(String(_REFUSED_SUFFIX)),
        "the refusal's text does not end in its byte count: " + raised,
    )
    assert_true(
        raised.byte_length()
        > _REFUSED_PREFIX.byte_length() + _REFUSED_SUFFIX.byte_length(),
        "the refusal carries no byte count: " + raised,
    )


# Hang guards, not asserted bounds: ten minutes, so a loaded host cannot trip
# them; no test checks how long a handshake or request took.
comptime _HANDSHAKE_DEADLINE_US: Int64 = 600_000_000
comptime _REQUEST_TIMEOUT_US = 600_000_000
comptime _SERVE_POLL_TIMEOUT_US: Int32 = 5_000


# =============================================================================
# §1 — the stub GetObject handler
# =============================================================================


def _get_object_handler(codec_id: UInt8, req_body: List[UInt8]) raises -> List[UInt8]:
    """Decodes the GetObjectRequest and answers an Object naming what was
    asked for: name = the request's object, generation 7, size 3, and etag
    `CAE=` when the request named the bucket as `projects/_/buckets/<bucket>`
    (else `bucket?<what it named>`, which the test refuses)."""
    var dec = PbDecoder(req_body.copy())
    var req = GetObjectRequest.decode(dec)
    var empty = PbDecoder(List[UInt8]())
    var obj = Object.decode(empty)
    obj.name = req.object
    obj.bucket = req.bucket
    obj.generation = Int64(7)
    obj.size = Int64(3)
    if req.bucket == String("projects/_/buckets/") + _BUCKET:
        obj.etag = String("CAE=")
    else:
        obj.etag = String("bucket?") + req.bucket
    var enc = PbEncoder()
    obj.encode(enc)
    return enc.into_buf()


def _service() -> ConnectService:
    var svc = ConnectService(String("google.storage.v2.Storage"))
    svc.register_method(String(_GET_OBJECT), _get_object_handler)
    return svc^


def _read_fixture(path: StaticString) raises -> String:
    return Path(String(path)).read_text()


def _server_tls_config() raises -> TlsConfig:
    var config = TlsConfig()
    config.set_cipher_preferences(String("default_tls13"))
    config.load_cert(_read_fixture(_LEAF_CERT), _read_fixture(_LEAF_KEY))
    var alpn = List[String]()
    alpn.append(String("h2"))
    alpn.append(String("http/1.1"))
    config.set_alpn_protocols(alpn)
    return config^


def _server() raises -> HttpServer[ConnectService]:
    return HttpServer[ConnectService](
        config=HttpServerConfig.default_ephemeral(),
        router=Router(),
        tls_config=_server_tls_config(),
        grpc=_service(),
    )


def _backend(var connector: GcsTlsConnector, port: UInt16) raises -> _Backend:
    connector.set_handshake_deadline_us(_HANDSHAKE_DEADLINE_US)
    var cfg = HttpClientConfig.defaults()
    cfg.request_timeout_us = _REQUEST_TIMEOUT_US
    return _Backend(
        connector^,
        StaticTokenSource(String("probe-token")),
        SystemClock(),
        _reactor(),
        cfg,
        host=String("127.0.0.1"),
        port=port,
    )


# =============================================================================
# §2 — one server and one client on two threads (the duet pattern, copied)
# =============================================================================


trait _ClientLeg(Movable):
    def run(mut self) raises:
        ...


struct _ServeLoop(Movable):
    """The server, stepped one bounded poll at a time by thread 0 only."""

    var server: HttpServer[ConnectService]

    def __init__(out self, var server: HttpServer[ConnectService]):
        self.server = server^

    def step(mut self) raises:
        _ = self.server.serve_one_iteration(_SERVE_POLL_TIMEOUT_US)


struct _StopFlag(Movable):
    var stop: AtomicI64

    def __init__(out self):
        self.stop = AtomicI64(Int64(0))


struct _Duet[C: _ClientLeg, so: MutOrigin, co: MutOrigin, fo: MutOrigin](ForkJoinBody):
    """The two-thread body of `_serve_while`."""

    # SAFETY: the three fields borrow `_serve_while`'s locals with concrete
    # origins; that frame outlives both threads because `fork_join` joins
    # inside it. `run` mutates through an immutably borrowed `self`, which is
    # sound because tid 0 alone dereferences `server`, tid 1 alone
    # dereferences `client`, and `flag` is only touched through its AtomicI64.
    var server: Pointer[_ServeLoop, Self.so]
    var client: Pointer[Self.C, Self.co]
    var flag: Pointer[_StopFlag, Self.fo]

    def __init__(
        out self,
        server: Pointer[_ServeLoop, Self.so],
        client: Pointer[Self.C, Self.co],
        flag: Pointer[_StopFlag, Self.fo],
    ):
        self.server = server
        self.client = client
        self.flag = flag

    def run(self, tid: Int) raises:
        if tid == 0:
            # Waits on progress only: the client leg sets the flag when it
            # is done. No wall-clock deadline: a hung client is bounded by the
            # handshake and request guards, a wedged server step only by the
            # build's own action limit.
            while self.flag[].stop.load() == Int64(0):
                self.server[].step()
            return
        try:
            self.client[].run()
        finally:
            _ = self.flag[].stop.fetch_add(Int64(1))


def _serve_while[C: _ClientLeg](mut server: _ServeLoop, mut client: C) raises:
    """Step `server` on one thread while `client.run()` runs on another. On a
    failure `fork_join` rethrows the lowest tid's error: the server's if its
    step raised, else the client's."""
    var flag = _StopFlag()
    var duet = _Duet(Pointer(to=server), Pointer(to=client), Pointer(to=flag))
    fork_join(duet, 2)
    _ = duet^
    _ = flag^


# =============================================================================
# §3 — the client legs
# =============================================================================


struct _Refused(_ClientLeg):
    """One GetObject over the connector `run` builds: the default
    (`trusting` False) or the one trusting `root_ca.pem` under `name`."""

    var port: UInt16
    var trusting: Bool
    var name: String
    var raised: String
    var answered: Bool

    def __init__(out self, port: UInt16, trusting: Bool, name: String):
        self.port = port
        self.trusting = trusting
        self.name = name
        self.raised = String("")
        self.answered = False

    def run(mut self) raises:
        var connector: GcsTlsConnector
        if self.trusting:
            connector = build_gcs_tls_connector_trusting(_read_fixture(_ROOT_CA), self.name)
        else:
            connector = build_gcs_tls_connector(self.name)
        var backend = _backend(connector^, self.port)
        try:
            _ = backend.get_object(String(_BUCKET), String(_KEY))
            self.answered = True
        except e:
            self.raised = String(e)


struct _TrustingAccepts(_ClientLeg):
    var port: UInt16
    var key: String
    var size: Int64
    var generation: Int64
    var etag: String

    def __init__(out self, port: UInt16):
        self.port = port
        self.key = String("")
        self.size = Int64(-1)
        self.generation = Int64(-1)
        self.etag = String("")

    def run(mut self) raises:
        var connector = build_gcs_tls_connector_trusting(
            _read_fixture(_ROOT_CA), String(_SERVER_NAME)
        )
        var backend = _backend(connector^, self.port)
        var meta = backend.get_object(String(_BUCKET), String(_KEY))
        self.key = meta.key
        self.size = meta.size
        self.generation = meta.generation
        self.etag = meta.etag


# =============================================================================
# §4 — the tests
# =============================================================================


def test_default_connector_refuses_a_private_root() raises:
    var loop = _ServeLoop(_server())
    var leg = _Refused(loop.server.local_port(), False, String(_SERVER_NAME))
    _serve_while(loop, leg)
    var stats = loop.server.serve_for_iterations(0, Int32(0))
    assert_true(
        not leg.answered,
        "the default connector must refuse a certificate no public root signs",
    )
    _assert_refused(leg.raised)
    assert_equal(Int(stats.reqs_handled), 0, "no RPC may reach the handler")
    print("  default connector refuses the private root PASS")


def test_trusting_connector_accepts_its_root() raises:
    var loop = _ServeLoop(_server())
    var leg = _TrustingAccepts(loop.server.local_port())
    _serve_while(loop, leg)
    var stats = loop.server.serve_for_iterations(0, Int32(0))
    assert_equal(leg.key, String(_KEY), "Object.name: the handler saw the key")
    assert_equal(leg.generation, Int64(7), "Object.generation")
    assert_equal(leg.size, Int64(3), "Object.size")
    assert_equal(leg.etag, String("CAE="), "Object.etag: the handler saw the bucket")
    assert_equal(Int(stats.reqs_handled), 1, "one RPC reached the handler")
    print("  trusting connector: handshake + GetObject round trip PASS")


def test_trusting_connector_refuses_another_name() raises:
    var loop = _ServeLoop(_server())
    var leg = _Refused(loop.server.local_port(), True, String(_OTHER_NAME))
    _serve_while(loop, leg)
    var stats = loop.server.serve_for_iterations(0, Int32(0))
    assert_true(
        not leg.answered,
        "a trusted chain under a name the leaf does not carry must be refused",
    )
    _assert_refused(leg.raised)
    assert_equal(Int(stats.reqs_handled), 0, "no RPC may reach the handler")
    print("  trusting connector refuses another name PASS")


def test_trusting_connector_construction() raises:
    var connector = build_gcs_tls_connector_trusting(
        _read_fixture(_ROOT_CA), String(_SERVER_NAME)
    )
    assert_equal(Int(connector.verify_mode()), Int(VERIFY_PEER), "VERIFY_PEER")
    assert_equal(connector.server_name(), String(_SERVER_NAME), "the SNI")
    assert_true(connector.sni_is_pinned(), "the SNI is pinned")

    var empty_name = String("")
    try:
        _ = build_gcs_tls_connector_trusting(_read_fixture(_ROOT_CA), String(""))
    except e:
        empty_name = String(e)
    assert_equal(
        empty_name,
        String(
            "build_gcs_tls_connector_trusting: server_name is empty; the"
            " peer's certificate is checked against it"
        ),
    )

    var bad_root = String("")
    try:
        _ = build_gcs_tls_connector_trusting(
            String("not a certificate"), String(_SERVER_NAME)
        )
    except e:
        bad_root = String(e)
    assert_equal(
        bad_root,
        String(
            "TlsConfig.add_trust_pem: s2n_config_add_pem_to_trust_store"
            " failed (rc=-1, errno=402653201)"
        ),
    )
    print("  trusting connector construction PASS")


def main() raises:
    tls_init()
    test_default_connector_refuses_a_private_root()
    test_trusting_connector_accepts_its_root()
    test_trusting_connector_refuses_another_name()
    test_trusting_connector_construction()
    print("PASS objectstore_gcs test_gcs_grpc_trust")
