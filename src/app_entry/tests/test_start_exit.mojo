# =============================================================================
# app_entry/tests/test_start_exit.mojo — a refused start, in a real process.
# =============================================================================
#
# `serve` and `run` end the process with the status their bodies return, so
# a refused start runs in a child that does the same: this test binary
# starts itself again (its own `argv()[0]`) with a marker argument, through
# `supervisor`. The child inherits this process's environment (the loader's
# library path among it) with all three place markers written over it by the
# test, "" for a marker the case leaves unset, so nothing inherited decides a
# case. The child reads them with ProcessEnvironment, the source `serve` and
# `run` read; no variable of the test's own process is read or set.
#
#   * test_a_refused_start_prints_to_stderr_and_exits_2: the whole message
#     on standard error, nothing on standard output, exit status 2
#   * test_a_start_that_passes_returns_the_runtime_api: the process
#     environment's AWS_LAMBDA_RUNTIME_API is the address returned, and the
#     child ends with status 0
#   * test_a_machine_program_in_cloud_run_exits_2
#   * test_serve_in_refuses_before_its_start_line: nothing reaches standard
#     output, the entry is never served
#   * test_run_in_refuses_before_the_runtime: the program never runs
# =============================================================================

from std.sys import argv, exit
from std.testing import TestSuite, assert_equal, assert_true

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from http_core.codec.types import HttpRequest, HttpResponse
from http_server.dispatch import RequestDispatcher
from supervisor import ChildSpec, Supervisor

from app_entry.entry import Program, run_in, serve_in
from app_entry.environment import ProcessEnvironment
from app_entry.places import (
    AwsLambdaPlace,
    CloudRunPlace,
    PLACE_AWS_LAMBDA,
    PLACE_MACHINE_SHARED,
)
from app_entry.start_check import REFUSED_EXIT_STATUS, start_or_refuse

comptime _CHILD = "--app-entry-start-exit-child"
"""The marker that makes this binary run as the child program."""

comptime _NOT_IN_LAMBDA = 'this program was built for AWS Lambda (runs-on = "aws-lambda"), and AWS_LAMBDA_RUNTIME_API is not set: it is not running in Lambda. Build it for this place with mopm build --runs-on <place>.\n'
comptime _NOT_IN_CLOUD_RUN = 'this program was built for Cloud Run (runs-on = "cloud-run"), and K_SERVICE is not set: it is not running as a Cloud Run service. Build it for this place with mopm build --runs-on <place>.\n'
comptime _MACHINE_IN_CLOUD_RUN = 'this program was built for a machine (runs-on = "machine"), and K_SERVICE is set: it is running as a Cloud Run service. Build it with mopm build --runs-on cloud-run.\n'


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


struct _Prints(Program):
    def __init__(out self):
        pass

    def run[RT: Runtime](self, mut rt: RT) raises:
        _ = rt
        print("the program ran")


def _started(place: UInt8) -> Int:
    var env = ProcessEnvironment()
    var api = start_or_refuse(place, env)
    if not api:
        return REFUSED_EXIT_STATUS
    print("started", api.value())
    return 0


def _child(args: List[String]) raises -> Int:
    """The child program: `args[0]` is what to run. Returns its exit status,
    which `main` ends the process with, as `serve` and `run` do."""
    var env = ProcessEnvironment()
    if args[0] == "lambda":
        return _started(PLACE_AWS_LAMBDA)
    elif args[0] == "machine":
        return _started(PLACE_MACHINE_SHARED)
    elif args[0] == "serve":
        return serve_in(AwsLambdaPlace(), _NoRoutes(), env, [String("child")])
    return run_in(CloudRunPlace(), _Prints(), env)


@fieldwise_init
struct _Run(Movable):
    var stdout: String
    var stderr: String
    var exit_code: Int
    var signal: Int


def _run(
    what: String, lambda_api: String, k_service: String, cloud_run_job: String
) raises -> _Run:
    """Run this binary as the child program `what`, with the three place
    markers set to the given values ("" reads as unset) over the inherited
    environment; wait for its end."""
    var spec = ChildSpec(String(argv()[0]))
    spec.with_arg(String(_CHILD))
    spec.with_arg(what)
    spec.set_env_over_inherited(
        [
            String("AWS_LAMBDA_RUNTIME_API=") + lambda_api,
            String("K_SERVICE=") + k_service,
            String("CLOUD_RUN_JOB=") + cloud_run_job,
        ]
    )
    var sup = Supervisor()
    assert_true(sup.spawn(spec) > 0, "the child did not start")
    var out = sup.drain_pipe(sup.stdout_fd())
    var err = sup.drain_pipe(sup.stderr_fd())
    var info = sup.wait_exit()
    sup.close()
    return _Run(out^, err^, Int(info.exit_code), Int(info.signal))


def _assert_refused(r: _Run, message: String) raises:
    assert_equal(r.stdout, "")
    assert_equal(r.stderr, message)
    assert_equal(r.exit_code, 2)
    assert_equal(r.signal, -1)


def test_a_refused_start_prints_to_stderr_and_exits_2() raises:
    _assert_refused(_run("lambda", "", "svc", ""), _NOT_IN_LAMBDA)


def test_a_start_that_passes_returns_the_runtime_api() raises:
    var r = _run("lambda", "localhost:9001", "", "")
    assert_equal(r.stdout, "started localhost:9001\n")
    assert_equal(r.stderr, "")
    assert_equal(r.exit_code, 0)


def test_a_machine_program_in_cloud_run_exits_2() raises:
    _assert_refused(_run("machine", "", "svc", ""), _MACHINE_IN_CLOUD_RUN)


def test_serve_in_refuses_before_its_start_line() raises:
    _assert_refused(_run("serve", "", "", ""), _NOT_IN_LAMBDA)


def test_run_in_refuses_before_the_runtime() raises:
    _assert_refused(_run("run", "", "", ""), _NOT_IN_CLOUD_RUN)


def main() raises:
    var args = argv()
    if len(args) > 2 and String(args[1]) == _CHILD:
        var rest = List[String]()
        for i in range(2, len(args)):
            rest.append(String(args[i]))
        exit(_child(rest))
    var suite = TestSuite()
    suite.test[test_a_refused_start_prints_to_stderr_and_exits_2]()
    suite.test[test_a_start_that_passes_returns_the_runtime_api]()
    suite.test[test_a_machine_program_in_cloud_run_exits_2]()
    suite.test[test_serve_in_refuses_before_its_start_line]()
    suite.test[test_run_in_refuses_before_the_runtime]()
    suite^.run()
