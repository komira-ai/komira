# The every-place program's Lambda arm: the router served by aws_lambda_http's
# pump on AwsLambdaRuntime, over a Runtime API transport the caller made.
# every_place.mojo passes one over KernelTcpConnector and no invocation bound;
# test_runs_on_cost.mojo passes one over a ScriptedConnector and a bound.

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.aws_lambda_runtime import AwsLambdaRuntime

from aws_lambda_http.apigw_v2 import AuthorizerHeaderPrefix
from aws_lambda_http.pump import NoLambdaFlush, run_api_gateway_pump
from http_core.transport.io_stream import Connector

from app_router import AppRouterType, build_app_router
from lambda_client import RuntimeApiTransport


# The header prefix an API Gateway authorizer's context arrives under.
comptime AUTHORIZER_PREFIX = "x-app-authz-"


def serve_router_on_lambda[
    C: Connector
](mut transport: RuntimeApiTransport[C], max_invocations: Int) raises -> Int:
    """Serve the router for `max_invocations` invocations (forever when it is
    negative), returning how many were handled."""
    comptime Rt = AwsLambdaRuntime[NoopSink]
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var router = build_app_router()
    var flush = NoLambdaFlush()
    return run_api_gateway_pump[
        AppRouterType, Rt, RuntimeApiTransport[C], NoLambdaFlush
    ](
        transport,
        router,
        reactor,
        flush,
        AuthorizerHeaderPrefix(String(AUTHORIZER_PREFIX)),
        max_invocations,
    )
