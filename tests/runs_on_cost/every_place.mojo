# The router with every place compiled in: one `main` that looks where it is
# when it starts and serves the same router there.
#
#   every_place [--port <n>] [--host shared|owned]
#
#   AWS_LAMBDA_RUNTIME_API set  -> the Lambda pump (aws_lambda_http) on
#                                  AwsLambdaRuntime, over the Runtime API
#   K_SERVICE set               -> GcpServerlessEntry (GcpCloudRunRuntime)
#   neither, --host owned       -> an HTTP listener with PerCoreAsyncRuntime
#   neither, otherwise          -> an HTTP listener with BlockingRuntime
#
# The two variables are set by the place itself (a marker of where the
# program runs, and the address the Lambda client dials); the port and the
# host kind are flags.

from std.sys import num_physical_cores

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL
from async_rt.runtime.aws_lambda_runtime import AwsLambdaRuntime
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime import PerCoreAsyncRuntime, PLACEMENT_FIXED
from async_rt.runtime.runtime_trait import Runtime

from aws_lambda_http.apigw_v2 import AuthorizerHeaderPrefix
from aws_lambda_http.pump import NoLambdaFlush, run_api_gateway_pump
from http_core.tls import tls_init
from http_server.routing.router import Router
from http_server.server import HttpServer, HttpServerConfig
from http_server.serving.serverless_entry import (
    GcpServerlessEntry,
    parse_serve_port,
    serve_one_iteration_over,
)
from libc.posix import _read_env

from app_router import AppRouterType, build_app_router, flag_value
from lambda_client import RuntimeApiTransport


# The idle poll of a listener's loop (µs), as GcpServerlessEntry's.
comptime _POLL_US: Int32 = 50_000

# The header prefix an API Gateway authorizer's context arrives under.
comptime _AUTHORIZER_PREFIX = "x-app-authz-"


def _noop_sink() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


def _serve_lambda(api_address: String) raises:
    """Poll the Runtime API forever, dispatching each API Gateway event."""
    comptime Rt = AwsLambdaRuntime[NoopSink]
    var rt = Rt.new(_noop_sink())
    ref reactor = rt.reactor()
    var transport = RuntimeApiTransport(api_address)
    var router = build_app_router()
    var flush = NoLambdaFlush()
    _ = run_api_gateway_pump[AppRouterType, Rt, RuntimeApiTransport, NoLambdaFlush](
        transport,
        router,
        reactor,
        flush,
        AuthorizerHeaderPrefix(String(_AUTHORIZER_PREFIX)),
        -1,
    )


def _serve_listener[RT: Runtime](port: UInt16, runtime_name: String) raises:
    """An HTTP listener on `port` (0.0.0.0) that dispatches every request with
    the runtime type `RT`, forever."""
    tls_init()
    var server = HttpServer(
        config=HttpServerConfig.with_port_bind_any(port), router=Router()
    )
    var router = build_app_router()
    print(
        String("LISTENING port=")
        + String(Int(server.local_port()))
        + " bind=0.0.0.0 runtime="
        + runtime_name
    )
    while True:
        _ = serve_one_iteration_over[AppRouterType, RT](
            server, router, _POLL_US
        )


def main() raises:
    var lambda_api = _read_env("AWS_LAMBDA_RUNTIME_API")
    if lambda_api.byte_length() > 0:
        _serve_lambda(lambda_api)
        return
    var port = parse_serve_port(flag_value("--port"))
    if _read_env("K_SERVICE").byte_length() > 0:
        GcpServerlessEntry(port=port).serve(build_app_router())
        return
    if flag_value("--host") == "owned":
        # The machine is the program's own: one pinned worker per core. The
        # workers run while the listener serves on this thread.
        var rt = PerCoreAsyncRuntime[NoopSink](
            num_workers=num_physical_cores(),
            sink_factory=_noop_sink,
            backend=BACKEND_EPOLL,
            placement=PLACEMENT_FIXED,
        )
        _serve_listener[PerCoreAsyncRuntime[NoopSink]](
            port, String("PerCoreAsyncRuntime")
        )
        _ = rt^
        return
    _serve_listener[BlockingRuntime[NoopSink]](port, String("BlockingRuntime"))
