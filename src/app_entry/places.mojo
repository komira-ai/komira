# =============================================================================
# places.mojo — the places a program runs in, and what each one builds.
# =============================================================================
# One struct per value of the build setting, each a `PlaceEntry`: the runtime
# type of the place, the names that `built_choice` and the start line print,
# how `run` builds the runtime it hands a `Program`, and how `serve` serves a
# request router there. setting.mojo picks one of them from the setting, and
# only the one it picks is generated into the program.
#
#   place               runs-on, host        runtime               request entry
#   AwsLambdaPlace      aws-lambda           AwsLambdaRuntime      AwsServerlessEntry
#   CloudRunPlace       cloud-run            GcpCloudRunRuntime    GcpServerlessEntry
#   OwnedMachinePlace   machine, owned       PerCoreAsyncRuntime   HttpServer
#   SharedMachinePlace  machine, shared      BlockingRuntime       HttpServer
#
# - Lambda has no listener: AwsServerlessEntry polls the Runtime API at the
#   address the start check read (AWS_LAMBDA_RUNTIME_API), and the API
#   Gateway authorizer's context reaches the router under
#   AUTHORIZER_HEADER_PREFIX.
# - Cloud Run and a machine listen on 0.0.0.0 at the program's `--port`
#   (entry.mojo's port_flag; 8080 when it is not given).
# - A machine the program owns builds PerCoreAsyncRuntime, one pinned worker
#   per physical core, for the program's own work; the listener serves on the
#   calling thread with that runtime's type, as http_server serves today.
# - A shared machine builds BlockingRuntime, one thread, until the
#   work-stealing runtime (MODEL_WORK_STEALING) lands.
# =============================================================================

from std.sys import num_physical_cores
from std.sys.info import CompilationTarget

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE
from async_rt.runtime.aws_lambda_runtime import AwsLambdaRuntime
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.gcp_cloud_run_runtime import GcpCloudRunRuntime
from async_rt.runtime.runtime import PerCoreAsyncRuntime, PLACEMENT_FIXED
from async_rt.runtime.runtime_trait import Runtime
from aws_lambda_http.apigw_v2 import AuthorizerHeaderPrefix
from aws_lambda_http.runtime_api_client import LambdaRuntimeApiAddress
from aws_lambda_http.serverless_entry import AwsServerlessEntry
from http_core.tls import tls_init
from http_server.dispatch import RequestDispatcher
from http_server.routing.router import Router
from http_server.server import HttpServer, HttpServerConfig
from http_server.serving.serverless_entry import (
    GcpServerlessEntry,
    serve_one_iteration_over,
)


# The places, as the start check and the tests name them. A comptime UInt8
# code, as async_rt's RUNTIME_MODEL is: the comptime value space takes POD
# scalars.
comptime PLACE_AWS_LAMBDA: UInt8 = 0
"""Built with runs-on = "aws-lambda"."""
comptime PLACE_CLOUD_RUN: UInt8 = 1
"""Built with runs-on = "cloud-run"."""
comptime PLACE_MACHINE_OWNED: UInt8 = 2
"""Built with runs-on = "machine" and host = "owned"."""
comptime PLACE_MACHINE_SHARED: UInt8 = 3
"""Built with runs-on = "machine" and host = "shared"."""

comptime AUTHORIZER_HEADER_PREFIX = "x-app-authz-"
"""The header prefix under which a Lambda program's router sees the API
Gateway authorizer's context (aws_lambda_http's AuthorizerHeaderPrefix, which
has no default). A gateway in front of a program built by `serve` writes its
authorizer context under this prefix."""

comptime _POLL_US: Int32 = 50_000
"""The idle poll of a machine listener's loop (µs), as GcpServerlessEntry's."""


def noop_sink() -> NoopSink:
    """The waker sink of every runtime a place builds."""
    return NoopSink(_placeholder=UInt8(0))


def machine_backend() -> UInt8:
    """The reactor backend of a machine's per-core runtime: kqueue on macOS,
    epoll elsewhere."""
    comptime if CompilationTarget.is_macos():
        return BACKEND_KQUEUE
    else:
        return BACKEND_EPOLL


trait PlaceEntry(Movable, Deinitable):
    """One place a program runs in: its runtime, and its request entry.

    Associated members
    ------------------------------------------------------------------
    `PLACE`: the place's code (`PLACE_*`), which the start check reads.
    `RUNS_ON`, `HOST`: the setting that builds it (`HOST` is "" off a
    machine). `RT`: the runtime type. `RUNTIME_NAME`, `ENTRY_NAME`: the
    names of the runtime and the request entry, as the start line and
    `built_choice` print them.
    """

    comptime PLACE: UInt8
    comptime RUNS_ON: StaticString
    comptime HOST: StaticString
    comptime RT: Runtime
    comptime RUNTIME_NAME: StaticString
    comptime ENTRY_NAME: StaticString

    def new_runtime(self) raises -> Self.RT:
        """The runtime `run` hands a program in this place."""
        ...

    def serve[
        R: RequestDispatcher
    ](mut self, var router: R, lambda_runtime_api: String, port: UInt16) raises:
        """Serve `router` with this place's request entry, forever.
        `lambda_runtime_api` is the Runtime API's address the start check
        read (Lambda only); `port` is the program's `--port` (a listener
        only). Raises when the entry ends: it cannot start, or its loop
        failed."""
        ...


struct AwsLambdaPlace(PlaceEntry, Movable, Deinitable):
    """Built for runs-on = "aws-lambda": AwsServerlessEntry on AwsLambdaRuntime."""

    comptime PLACE: UInt8 = PLACE_AWS_LAMBDA
    comptime RUNS_ON: StaticString = "aws-lambda"
    comptime HOST: StaticString = ""
    comptime RT = AwsLambdaRuntime[NoopSink]
    comptime RUNTIME_NAME: StaticString = "AwsLambdaRuntime"
    comptime ENTRY_NAME: StaticString = "AwsServerlessEntry"

    def __init__(out self):
        pass

    def new_runtime(self) raises -> Self.RT:
        return AwsLambdaRuntime[NoopSink].new(noop_sink())

    def runtime_api_address(
        self, lambda_runtime_api: String
    ) raises -> LambdaRuntimeApiAddress:
        """The address the entry dials: `lambda_runtime_api`, the value the
        start check read. Raises when it is not host:port."""
        return LambdaRuntimeApiAddress(lambda_runtime_api)

    def authorizer_prefix(self) raises -> AuthorizerHeaderPrefix:
        """The header prefix the entry forwards a Lambda authorizer's
        context under: AUTHORIZER_HEADER_PREFIX."""
        return AuthorizerHeaderPrefix(String(AUTHORIZER_HEADER_PREFIX))

    def entry(self, lambda_runtime_api: String) raises -> AwsServerlessEntry:
        """The request entry for the Runtime API at `lambda_runtime_api`
        (host:port), with the fixed authorizer header prefix. Raises when
        the address is not host:port."""
        return AwsServerlessEntry(
            self.runtime_api_address(lambda_runtime_api),
            self.authorizer_prefix(),
        )

    def serve[
        R: RequestDispatcher
    ](mut self, var router: R, lambda_runtime_api: String, port: UInt16) raises:
        """Serve `router` through the Runtime API; a Lambda listens on no
        port, so `port` is not read."""
        self.entry(lambda_runtime_api).serve(router^)


struct CloudRunPlace(PlaceEntry, Movable, Deinitable):
    """Built for runs-on = "cloud-run": GcpServerlessEntry on GcpCloudRunRuntime."""

    comptime PLACE: UInt8 = PLACE_CLOUD_RUN
    comptime RUNS_ON: StaticString = "cloud-run"
    comptime HOST: StaticString = ""
    comptime RT = GcpCloudRunRuntime[NoopSink]
    comptime RUNTIME_NAME: StaticString = "GcpCloudRunRuntime"
    comptime ENTRY_NAME: StaticString = "GcpServerlessEntry"

    def __init__(out self):
        pass

    def new_runtime(self) raises -> Self.RT:
        return GcpCloudRunRuntime[NoopSink].new(noop_sink())

    def serve[
        R: RequestDispatcher
    ](mut self, var router: R, lambda_runtime_api: String, port: UInt16) raises:
        _ = lambda_runtime_api
        GcpServerlessEntry(port=port).serve(router^)


struct OwnedMachinePlace(PlaceEntry, Movable, Deinitable):
    """Built for runs-on = "machine", host = "owned": an HTTP listener with
    PerCoreAsyncRuntime, one pinned worker per physical core."""

    comptime PLACE: UInt8 = PLACE_MACHINE_OWNED
    comptime RUNS_ON: StaticString = "machine"
    comptime HOST: StaticString = "owned"
    comptime RT = PerCoreAsyncRuntime[NoopSink]
    comptime RUNTIME_NAME: StaticString = "PerCoreAsyncRuntime"
    comptime ENTRY_NAME: StaticString = "HttpServer"

    def __init__(out self):
        pass

    def new_runtime(self) raises -> Self.RT:
        return PerCoreAsyncRuntime[NoopSink](
            num_workers=num_physical_cores(),
            sink_factory=noop_sink,
            backend=machine_backend(),
            placement=PLACEMENT_FIXED,
        )

    def serve[
        R: RequestDispatcher
    ](mut self, var router: R, lambda_runtime_api: String, port: UInt16) raises:
        _ = lambda_runtime_api
        # The workers run while the listener serves on this thread.
        var rt = self.new_runtime()
        serve_listener[R, Self.RT](router^, port, Self.RUNTIME_NAME)
        _ = rt^


struct SharedMachinePlace(PlaceEntry, Movable, Deinitable):
    """Built for runs-on = "machine", host = "shared": an HTTP listener with
    BlockingRuntime, one thread, until the work-stealing runtime lands."""

    comptime PLACE: UInt8 = PLACE_MACHINE_SHARED
    comptime RUNS_ON: StaticString = "machine"
    comptime HOST: StaticString = "shared"
    comptime RT = BlockingRuntime[NoopSink]
    comptime RUNTIME_NAME: StaticString = "BlockingRuntime"
    comptime ENTRY_NAME: StaticString = "HttpServer"

    def __init__(out self):
        pass

    def new_runtime(self) raises -> Self.RT:
        return BlockingRuntime[NoopSink].new(noop_sink())

    def serve[
        R: RequestDispatcher
    ](mut self, var router: R, lambda_runtime_api: String, port: UInt16) raises:
        _ = lambda_runtime_api
        serve_listener[R, Self.RT](router^, port, Self.RUNTIME_NAME)


def serve_listener[
    R: RequestDispatcher, RT: Runtime
](var router: R, port: UInt16, runtime_name: StaticString) raises:
    """An HTTP listener on `port` (0.0.0.0) that dispatches every request
    through `router` with the runtime type `RT`, forever. Raises when the
    listener cannot be bound."""
    tls_init()
    var server = HttpServer(
        config=HttpServerConfig.with_port_bind_any(port), router=Router()
    )
    print(
        String("LISTENING port=")
        + String(Int(server.local_port()))
        + " bind=0.0.0.0 runtime="
        + runtime_name,
        flush=True,
    )
    while True:
        _ = serve_one_iteration_over[R, RT](server, router, _POLL_US)
