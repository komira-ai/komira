# =============================================================================
# app_entry/tests/test_serve_in.mojo — `serve`'s body, and the port flag.
# =============================================================================
#
# `serve_in` with a place that serves nothing: `_Served` reports, by raising
# it, the Runtime API address and the port `serve_in` handed its entry. The
# real entries serve forever, so they are compiled and named by the per-place
# programs of tests/app_entry instead.
#
#   * test_lambda_hands_its_entry_the_runtime_api_the_check_read
#   * test_a_listener_gets_the_port_flag_and_8080_without_one
#   * test_the_port_flag_takes_both_spellings_and_the_first_one: `--port <n>`
#     and `--port=<n>`; the first given counts
#   * test_a_port_flag_that_is_not_a_port_gives_8080: empty, last on the
#     line, not a number, out of range
#   * test_a_port_flag_of_0_asks_for_any_port
#   * test_the_command_line_starts_with_the_program: process_args, which
#     serve reads the port from, is this process's argv
#   * test_a_refused_start_returns_2_before_the_entry
#   * test_an_entry_that_ends_ends_serve_in: serve_in returns 0
# =============================================================================

from std.sys import argv
from std.testing import TestSuite, assert_equal

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from http_core.codec.types import HttpRequest, HttpResponse
from http_server.dispatch import RequestDispatcher

from app_entry.entry import port_flag, process_args, serve_in
from app_entry.environment import FixedEnvironment
from app_entry.places import (
    PLACE_AWS_LAMBDA,
    PLACE_CLOUD_RUN,
    PlaceEntry,
    noop_sink,
)


struct _NoRoutes(RequestDispatcher, Movable, Deinitable):
    def __init__(out self):
        pass

    def dispatch[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        _ = reactor
        _ = req^
        return HttpResponse.ok(String("unused"))


struct _Served[code: UInt8](PlaceEntry, Movable, Deinitable):
    """A place whose entry raises what it was handed instead of serving."""

    comptime PLACE: UInt8 = Self.code
    comptime RUNS_ON: StaticString = "test"
    comptime HOST: StaticString = ""
    comptime RT = BlockingRuntime[NoopSink]
    comptime RUNTIME_NAME: StaticString = "BlockingRuntime"
    comptime ENTRY_NAME: StaticString = "_Served"

    def __init__(out self):
        pass

    def new_runtime(self) raises -> Self.RT:
        return BlockingRuntime[NoopSink].new(noop_sink())

    def serve[
        R: RequestDispatcher
    ](mut self, var router: R, lambda_runtime_api: String, port: UInt16) raises:
        _ = router^
        raise Error(
            String("served api=")
            + lambda_runtime_api
            + " port="
            + String(Int(port))
        )


struct _Ends(PlaceEntry, Movable, Deinitable):
    """A place whose entry returns at once."""

    comptime PLACE: UInt8 = PLACE_CLOUD_RUN
    comptime RUNS_ON: StaticString = "test"
    comptime HOST: StaticString = ""
    comptime RT = BlockingRuntime[NoopSink]
    comptime RUNTIME_NAME: StaticString = "BlockingRuntime"
    comptime ENTRY_NAME: StaticString = "_Ends"

    def __init__(out self):
        pass

    def new_runtime(self) raises -> Self.RT:
        return BlockingRuntime[NoopSink].new(noop_sink())

    def serve[
        R: RequestDispatcher
    ](mut self, var router: R, lambda_runtime_api: String, port: UInt16) raises:
        _ = router^
        _ = lambda_runtime_api
        _ = port


def _served[
    code: UInt8
](var env: FixedEnvironment, args: List[String]) raises -> String:
    try:
        _ = serve_in(_Served[code](), _NoRoutes(), env, args)
    except e:
        return String(e)
    raise Error("the entry was not served")


def _args(*rest: String) -> List[String]:
    var args: List[String] = [String("program")]
    for a in rest:
        args.append(a)
    return args^


def test_lambda_hands_its_entry_the_runtime_api_the_check_read() raises:
    var env = FixedEnvironment()
    env.set("AWS_LAMBDA_RUNTIME_API", "localhost:9001")
    assert_equal(
        _served[PLACE_AWS_LAMBDA](env^, _args()),
        "served api=localhost:9001 port=8080",
    )


def test_a_listener_gets_the_port_flag_and_8080_without_one() raises:
    var env = FixedEnvironment()
    env.set("K_SERVICE", "svc")
    assert_equal(
        _served[PLACE_CLOUD_RUN](env^, _args("--port", "9000")),
        "served api= port=9000",
    )
    var bare = FixedEnvironment()
    bare.set("K_SERVICE", "svc")
    assert_equal(_served[PLACE_CLOUD_RUN](bare^, _args()), "served api= port=8080")


def test_the_port_flag_takes_both_spellings_and_the_first_one() raises:
    assert_equal(port_flag(_args("--port", "9000")), 9000)
    assert_equal(port_flag(_args("--port=9001")), 9001)
    assert_equal(port_flag(_args("--json", "--port=7000", "--port", "7001")), 7000)
    assert_equal(port_flag(_args("--port", "7001", "--port=7000")), 7001)


def test_a_port_flag_that_is_not_a_port_gives_8080() raises:
    assert_equal(port_flag(_args()), 8080)
    assert_equal(port_flag(_args("--port")), 8080)
    assert_equal(port_flag(_args("--port=")), 8080)
    assert_equal(port_flag(_args("--port", "http")), 8080)
    assert_equal(port_flag(_args("--port=65536")), 8080)
    assert_equal(port_flag(_args("--ports", "9000")), 8080)


def test_a_port_flag_of_0_asks_for_any_port() raises:
    assert_equal(port_flag(_args("--port", "0")), 0)


def test_the_command_line_starts_with_the_program() raises:
    var args = process_args()
    var want = argv()
    assert_equal(len(args), len(want))
    for i in range(len(want)):
        assert_equal(args[i], String(want[i]))


def test_a_refused_start_returns_2_before_the_entry() raises:
    var env = FixedEnvironment()
    assert_equal(serve_in(_Served[PLACE_AWS_LAMBDA](), _NoRoutes(), env, _args()), 2)
    var job = FixedEnvironment()
    job.set("K_SERVICE", "svc")
    job.set("CLOUD_RUN_JOB", "batch")
    assert_equal(serve_in(_Served[PLACE_CLOUD_RUN](), _NoRoutes(), job, _args()), 2)


def test_an_entry_that_ends_ends_serve_in() raises:
    var env = FixedEnvironment()
    env.set("K_SERVICE", "svc")
    assert_equal(serve_in(_Ends(), _NoRoutes(), env, _args()), 0)


def main() raises:
    var suite = TestSuite()
    suite.test[test_lambda_hands_its_entry_the_runtime_api_the_check_read]()
    suite.test[test_a_listener_gets_the_port_flag_and_8080_without_one]()
    suite.test[test_the_port_flag_takes_both_spellings_and_the_first_one]()
    suite.test[test_a_port_flag_that_is_not_a_port_gives_8080]()
    suite.test[test_a_port_flag_of_0_asks_for_any_port]()
    suite.test[test_the_command_line_starts_with_the_program]()
    suite.test[test_a_refused_start_returns_2_before_the_entry]()
    suite.test[test_an_entry_that_ends_ends_serve_in]()
    suite^.run()
