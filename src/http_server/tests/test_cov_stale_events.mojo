# =============================================================================
# test_cov_stale_events.mojo: a readiness event for an fd the server has no
# connection for, in each serve loop
# =============================================================================
#
# An fd that is not the listener and not in the connection table is put on the
# server's reactor, and its peer is written to, so every poll cycle reports one
# readiness event for it. That is the event of a connection the server already
# dropped.
#
# Groups (and the defect each would catch):
#   E  each of the five loops (`serve_one_iteration`, and the dispatch,
#      chained, suspendable and erased loops): the event dispatched as a
#      connection (a crash or a read of an fd the server does not own),
#      the connection table changing, or the cycle not counting the event.
# =============================================================================

from std.ffi import external_call
from std.testing import TestSuite, assert_equal

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.completion_queue import INTEREST_READ
from async_rt.reactor.reactor import Reactor
from async_rt.reactor.reactor_handle import ReactorHandle
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.runtime.shared_erasure import (
    ErasedHandlerDriver,
    ErasedHandlerFrame,
    make_erased_handler_frame,
)
from async_rt.runtime.suspendable_handler import (
    HandlerStepResult,
    SuspendableHandler,
    SuspendableHandlerDriver,
    SuspendedFrame,
)
from http_core.codec import HttpRequest, HttpResponse
from http_core.transport.grpc_emit import NoopGrpcDispatch
from http_server.dispatch import (
    CtxRequestDispatcher,
    ErasedDispatcher,
    RequestDispatcher,
    SuspendableDispatcher,
)
from http_server.middleware import MiddlewareChain
from http_server.middleware.middleware import RequestContext
from http_server.middleware.passthrough import PassthroughMiddleware
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig

comptime _Rt = BlockingRuntime[NoopSink]


struct _Plain(CtxRequestDispatcher, RequestDispatcher):
    var calls: Int

    def __init__(out self):
        self.calls = 0

    def dispatch[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        self.calls += 1
        return HttpResponse.ok(String("plain"))

    def dispatch_with_ctx[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        mut req: HttpRequest,
        ctx: RequestContext,
    ) raises -> HttpResponse:
        self.calls += 1
        return HttpResponse.ok(String("plain"))


struct _AnswerSM(SuspendableHandler):
    comptime Resp = HttpResponse

    def __init__(out self):
        pass

    def step[RH: ReactorHandle](
        mut self, mut reactor: RH
    ) raises -> HandlerStepResult[Self.Resp]:
        return HandlerStepResult[Self.Resp].done(HttpResponse.ok(String("sm")))


struct _Susp(SuspendableDispatcher):
    comptime Handler = _AnswerSM
    var calls: Int

    def __init__(out self):
        self.calls = 0

    def make_frame[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        var req: HttpRequest,
        request_id: Int64,
    ) raises -> SuspendedFrame[Self.Handler]:
        self.calls += 1
        return SuspendedFrame[Self.Handler](_AnswerSM(), request_id)


struct _Erased(ErasedDispatcher):
    comptime Sink = NoopSink
    comptime Resp = HttpResponse
    var calls: Int

    def __init__(out self):
        self.calls = 0

    def make_erased_frame[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        var req: HttpRequest,
        request_id: Int64,
    ) raises -> ErasedHandlerFrame[Self.Sink]:
        self.calls += 1
        return make_erased_handler_frame[_AnswerSM, Self.Sink](
            _AnswerSM(), request_id
        )


def _server_with_stale_event(
    mut fds: Array[Int32, 2],
) raises -> HttpServer[NoopGrpcDispatch]:
    """A server whose reactor also watches `fds[0]`, readable from now on."""
    var pair = Array[Int32, 2](fill=Int32(-1))
    # SAFETY: `pair` is a stack local that outlives the call; socketpair(2)
    # writes two ints into it and retains nothing.
    if external_call["socketpair", Int32](
        Int32(1), Int32(1), Int32(0), pair.unsafe_ptr()
    ) < 0:
        raise Error("socketpair(AF_UNIX, SOCK_STREAM) failed")
    fds[0] = pair[0]
    fds[1] = pair[1]
    var server = HttpServer(
        config=HttpServerConfig.default_ephemeral(), router=Router()
    )
    _ = server._reactor.register_long_lived(pair[0], INTEREST_READ)
    var one = Array[UInt8, 1](fill=UInt8(65))
    # SAFETY: `one` is a stack local read synchronously by send(2).
    var rc = external_call["send", Int64](
        pair[1], one.unsafe_ptr(), UInt64(1), Int32(0)
    )
    if rc != 1:
        raise Error("send() failed")
    return server^


def _close(fds: Array[Int32, 2]):
    _ = external_call["close", Int32](fds[0])
    _ = external_call["close", Int32](fds[1])


def test_serve_one_iteration_counts_an_event_for_an_unknown_fd() raises:
    var fds = Array[Int32, 2](fill=Int32(-1))
    var server = _server_with_stale_event(fds)
    assert_equal(server.serve_one_iteration(Int32(20_000)), 1)
    assert_equal(server.live_conn_count(), 0)
    _close(fds)


def test_dispatch_loop_counts_an_event_for_an_unknown_fd() raises:
    var fds = Array[Int32, 2](fill=Int32(-1))
    var server = _server_with_stale_event(fds)
    var d = _Plain()
    assert_equal(
        server.serve_one_iteration_dispatch[_Plain, _Rt](d, Int32(20_000)), 1
    )
    assert_equal(server.live_conn_count(), 0)
    assert_equal(d.calls, 0)
    _close(fds)


def test_chained_loop_counts_an_event_for_an_unknown_fd() raises:
    var fds = Array[Int32, 2](fill=Int32(-1))
    var server = _server_with_stale_event(fds)
    var d = _Plain()
    var chain = MiddlewareChain.default()
    var mw = PassthroughMiddleware()
    assert_equal(
        server.serve_one_iteration_dispatch_chained[
            _Plain, PassthroughMiddleware, _Rt
        ](chain, mw, d, Int32(20_000)),
        1,
    )
    assert_equal(server.live_conn_count(), 0)
    assert_equal(d.calls, 0)
    _close(fds)


def test_suspendable_loop_counts_an_event_for_an_unknown_fd() raises:
    var fds = Array[Int32, 2](fill=Int32(-1))
    var server = _server_with_stale_event(fds)
    var d = _Susp()
    var drv = SuspendableHandlerDriver[NoopSink, _AnswerSM]()
    assert_equal(
        server.serve_one_iteration_dispatch_suspendable[_Susp, _Rt](
            d, drv, Int32(20_000)
        ),
        1,
    )
    assert_equal(server.live_conn_count(), 0)
    assert_equal(d.calls, 0)
    _close(fds)


def test_erased_loop_counts_an_event_for_an_unknown_fd() raises:
    var fds = Array[Int32, 2](fill=Int32(-1))
    var server = _server_with_stale_event(fds)
    var d = _Erased()
    var drv = ErasedHandlerDriver[NoopSink, HttpResponse]()
    assert_equal(
        server.serve_one_iteration_dispatch_erased[_Erased, _Rt](
            d, drv, Int32(20_000)
        ),
        1,
    )
    assert_equal(server.live_conn_count(), 0)
    assert_equal(d.calls, 0)
    _close(fds)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
