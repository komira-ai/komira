# =============================================================================
# serverless_entry.mojo — AwsServerlessEntry, the `ServerlessEntry` for AWS
#   Lambda.
# =============================================================================
# `http_server.serving.ServerlessEntry` names one cloud's serving driver: it
# packages the cloud's `Runtime` type and runs the loop that receives requests
# and routes each through `router.dispatch[Self.RT](reactor, req)`. Cloud Run's
# conformer, `GcpServerlessEntry`, is an inbound accept loop in `http_server`.
# This is Lambda's, and it has no listener: it polls the Lambda Runtime API.
#
#   var api = LambdaRuntimeApiAddress(address)   # the value the platform gives
#   AwsServerlessEntry(api, AuthorizerHeaderPrefix("x-app-authz-")).serve(router)
#
# `serve` builds an `AwsLambdaRuntime[NoopSink]` (one inline reactor; the
# dispatcher's async I/O parks on it), a `LambdaRuntimeApiClient` for the
# address, and runs `run_api_gateway_pump` with no limit on invocations and no
# post-response drain (`NoLambdaFlush`). Each event is an API Gateway
# payload-format-2.0 event; the authorizer's context reaches the dispatcher
# under the prefix the entry was given (`apigw_v2.mojo` §3).
#
# It lives here, not in `http_server` beside `GcpServerlessEntry`, because the
# pump and the converters it runs are this package's, and this package depends
# on `http_server`: the other placement would be a dependency cycle.
#
# `serve` never returns: the loop ends only by raising, and the first failure
# that ends it (a failed poll, a failed post) propagates to the caller, which
# exits; the platform replaces an exited runtime. It reads no environment.
# =============================================================================

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.aws_lambda_runtime import AwsLambdaRuntime
from http_server.dispatch import RequestDispatcher
from http_server.serving.serverless_entry import ServerlessEntry

from .apigw_v2 import AuthorizerHeaderPrefix
from .pump import NoLambdaFlush, run_api_gateway_pump
from .runtime_api_client import LambdaRuntimeApiAddress, LambdaRuntimeApiClient


struct AwsServerlessEntry(ServerlessEntry, Movable, Deinitable):
    """The `ServerlessEntry` conformer for AWS Lambda behind API Gateway.

    Runtime binding: `RT = AwsLambdaRuntime[NoopSink]` (`MODEL_AWS_LAMBDA`,
    one inline reactor, `worker_count() == 1`).

    It holds the Runtime API's address and the authorizer header prefix, both
    values the caller supplies; neither has a default."""

    comptime RT = AwsLambdaRuntime[NoopSink]

    var _api: LambdaRuntimeApiAddress
    var _authorizer_header_prefix: AuthorizerHeaderPrefix

    def __init__(
        out self,
        var api: LambdaRuntimeApiAddress,
        var authorizer_header_prefix: AuthorizerHeaderPrefix,
    ):
        self._api = api^
        self._authorizer_header_prefix = authorizer_header_prefix^

    def serve[
        R: RequestDispatcher,
    ](var self, var router: R) raises:
        """Poll the Runtime API for events and serve each through `router`,
        forever. Raises when the loop ends: a poll or a post that failed."""
        var rt = AwsLambdaRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        var client = LambdaRuntimeApiClient(self._api.copy())
        var flush = NoLambdaFlush()
        _ = run_api_gateway_pump[
            R, Self.RT, LambdaRuntimeApiClient, NoLambdaFlush
        ](
            client,
            router,
            reactor,
            flush,
            self._authorizer_header_prefix,
            -1,
        )
