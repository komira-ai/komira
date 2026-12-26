# =============================================================================
# app_entry/tests/test_places.mojo — what each place builds, and the line
# `serve` starts with.
# =============================================================================
#
#   * test_each_place_names_its_runtime_model_and_entry: choice_of for the
#     four places, every field, the model from the runtime type itself
#   * test_the_start_line_names_the_setting_runtime_and_entry
#   * test_lambda_authorizer_prefix_is_x_app_authz: the exact prefix the
#     entry forwards an authorizer's context under
#   * test_lambda_refuses_a_runtime_api_that_is_not_host_and_port: the
#     Lambda entry is built from the address the check read, and an address
#     that is not host:port ends serve with the address's refusal before any
#     connection
#   * test_lambda_dials_the_address_the_check_read: the host and port the
#     entry is built with; the entry itself is built without a connection
#     (it connects only when it serves; tests/app_entry:test_aws_lambda
#     serves one through it)
#   * test_a_machine_uses_its_platform_reactor
# =============================================================================

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal

from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import (
    MODEL_AWS_LAMBDA,
    MODEL_CLOUD_RUN,
    MODEL_CURRENT_THREAD_BLOCKING,
    MODEL_SHARE_NOTHING_PER_CORE,
    Runtime,
)
from aws_lambda_http.apigw_v2 import AuthorizerHeaderPrefix
from http_core.codec.types import HttpRequest, HttpResponse
from http_server.dispatch import RequestDispatcher

from app_entry.places import (
    AUTHORIZER_HEADER_PREFIX,
    AwsLambdaPlace,
    CloudRunPlace,
    OwnedMachinePlace,
    SharedMachinePlace,
    machine_backend,
)
from app_entry.setting import BuildChoice, choice_of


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


def _assert_choice(
    got: BuildChoice,
    runs_on: String,
    host: String,
    runtime: String,
    model: UInt8,
    entry: String,
) raises:
    assert_equal(got.runs_on, runs_on)
    assert_equal(got.host, host)
    assert_equal(got.runtime, runtime)
    assert_equal(Int(got.runtime_model), Int(model))
    assert_equal(got.entry, entry)


def test_each_place_names_its_runtime_model_and_entry() raises:
    _assert_choice(
        choice_of[AwsLambdaPlace](),
        "aws-lambda",
        "",
        "AwsLambdaRuntime",
        MODEL_AWS_LAMBDA,
        "AwsServerlessEntry",
    )
    _assert_choice(
        choice_of[CloudRunPlace](),
        "cloud-run",
        "",
        "GcpCloudRunRuntime",
        MODEL_CLOUD_RUN,
        "GcpServerlessEntry",
    )
    _assert_choice(
        choice_of[OwnedMachinePlace](),
        "machine",
        "owned",
        "PerCoreAsyncRuntime",
        MODEL_SHARE_NOTHING_PER_CORE,
        "HttpServer",
    )
    _assert_choice(
        choice_of[SharedMachinePlace](),
        "machine",
        "shared",
        "BlockingRuntime",
        MODEL_CURRENT_THREAD_BLOCKING,
        "HttpServer",
    )


def test_the_start_line_names_the_setting_runtime_and_entry() raises:
    assert_equal(
        choice_of[AwsLambdaPlace]().start_line(),
        "app_entry: runs-on=aws-lambda runtime=AwsLambdaRuntime entry=AwsServerlessEntry",
    )
    assert_equal(
        choice_of[OwnedMachinePlace]().start_line(),
        "app_entry: runs-on=machine host=owned runtime=PerCoreAsyncRuntime entry=HttpServer",
    )


def test_lambda_authorizer_prefix_is_x_app_authz() raises:
    assert_equal(AwsLambdaPlace().authorizer_prefix().value(), "x-app-authz-")
    assert_equal(
        AuthorizerHeaderPrefix(String(AUTHORIZER_HEADER_PREFIX)).value(),
        "x-app-authz-",
    )


def test_lambda_refuses_a_runtime_api_that_is_not_host_and_port() raises:
    var place = AwsLambdaPlace()
    try:
        place.serve(_NoRoutes(), String("localhost"), UInt16(0))
    except e:
        assert_equal(
            String(e),
            'lambda runtime api address "localhost" is not host:port with a port from 1 to 65535',
        )
        return
    raise Error("serve did not refuse the address")


def test_lambda_dials_the_address_the_check_read() raises:
    var address = AwsLambdaPlace().runtime_api_address(String("localhost:9001"))
    assert_equal(address.host, "localhost")
    assert_equal(Int(address.port), 9001)
    _ = AwsLambdaPlace().entry(String("localhost:9001"))


def test_a_machine_uses_its_platform_reactor() raises:
    comptime if CompilationTarget.is_macos():
        assert_equal(Int(machine_backend()), Int(BACKEND_KQUEUE))
    else:
        assert_equal(Int(machine_backend()), Int(BACKEND_EPOLL))


def main() raises:
    var suite = TestSuite()
    suite.test[test_each_place_names_its_runtime_model_and_entry]()
    suite.test[test_the_start_line_names_the_setting_runtime_and_entry]()
    suite.test[test_lambda_authorizer_prefix_is_x_app_authz]()
    suite.test[test_lambda_refuses_a_runtime_api_that_is_not_host_and_port]()
    suite.test[test_lambda_dials_the_address_the_check_read]()
    suite.test[test_a_machine_uses_its_platform_reactor]()
    suite^.run()
