# =============================================================================
# test_aws_lambda_runtime_inline.mojo
# =============================================================================
# Behaviour of AwsLambdaRuntime[S], the single inline-reactor Runtime for AWS
# Lambda:
#   * its comptime members are MODEL_AWS_LAMBDA and TASKS_ARE_THREAD_PINNED=False
#   * worker_count() is 1, from both the explicit-backend constructor and new()
#   * poll_completions(0, ...) drives the reactor and finds no completion on an
#     idle reactor; any other worker_idx raises with the documented message
#   * timer_advance(0, ...) is accepted, other worker_idx raises; timer_now_ns
#     is 0 for any worker_idx
#   * signal_shutdown_all is a harmless no-op
#   * reactor() returns the owned reactor
# =============================================================================

from std.testing import (
    assert_equal,
    assert_true,
    assert_raises,
    TestSuite,
)

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK
from async_rt.runtime.aws_lambda_runtime import AwsLambdaRuntime
from async_rt.runtime.runtime_trait import (
    MODEL_AWS_LAMBDA,
    MODEL_CLOUD_RUN,
    Runtime,
)


def _sink() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


def _model[RT: Runtime]() -> UInt8:
    return RT.RUNTIME_MODEL


def _pinned[RT: Runtime]() -> Bool:
    return RT.TASKS_ARE_THREAD_PINNED


def test_comptime_members_identify_aws_lambda() raises:
    assert_equal(Int(_model[AwsLambdaRuntime[NoopSink]]()), Int(MODEL_AWS_LAMBDA))
    assert_true(
        Int(_model[AwsLambdaRuntime[NoopSink]]()) != Int(MODEL_CLOUD_RUN)
    )
    assert_equal(_pinned[AwsLambdaRuntime[NoopSink]](), False)


def test_worker_count_is_one() raises:
    var rt = AwsLambdaRuntime[NoopSink](_sink(), BACKEND_MOCK)
    assert_equal(rt.worker_count(), 1)
    _ = rt^


def test_new_factory_builds_host_backend_runtime() raises:
    var rt = AwsLambdaRuntime[NoopSink].new(_sink())
    assert_equal(rt.worker_count(), 1)
    assert_equal(rt.poll_completions(0, Int32(0)), 0)
    _ = rt^


def test_poll_completions_idle_reactor_drains_nothing() raises:
    var rt = AwsLambdaRuntime[NoopSink](_sink(), BACKEND_MOCK)
    assert_equal(rt.poll_completions(0, Int32(0)), 0)
    _ = rt^


def test_poll_completions_nonzero_worker_raises() raises:
    var rt = AwsLambdaRuntime[NoopSink](_sink(), BACKEND_MOCK)
    with assert_raises(
        contains=(
            "AwsLambdaRuntime.poll_completions: worker_idx must be 0 "
            "(single inline-reactor runtime); got 3"
        )
    ):
        _ = rt.poll_completions(3, Int32(0))
    _ = rt^


def test_timer_advance_accepts_worker_zero() raises:
    var rt = AwsLambdaRuntime[NoopSink](_sink(), BACKEND_MOCK)
    rt.timer_advance(0, Int64(123456))
    assert_equal(Int(rt.timer_now_ns(0)), 0)
    _ = rt^


def test_timer_advance_nonzero_worker_raises() raises:
    var rt = AwsLambdaRuntime[NoopSink](_sink(), BACKEND_MOCK)
    with assert_raises(
        contains="AwsLambdaRuntime.timer_advance: worker_idx must be 0; got 2"
    ):
        rt.timer_advance(2, Int64(1))
    _ = rt^


def test_timer_now_ns_is_zero_for_any_worker() raises:
    var rt = AwsLambdaRuntime[NoopSink](_sink(), BACKEND_MOCK)
    assert_equal(Int(rt.timer_now_ns(0)), 0)
    assert_equal(Int(rt.timer_now_ns(7)), 0)
    assert_equal(Int(rt.timer_now_ns(-1)), 0)
    _ = rt^


def test_signal_shutdown_all_is_a_noop() raises:
    var rt = AwsLambdaRuntime[NoopSink](_sink(), BACKEND_MOCK)
    rt.signal_shutdown_all()
    rt.signal_shutdown_all()
    assert_equal(rt.worker_count(), 1)
    assert_equal(rt.poll_completions(0, Int32(0)), 0)
    _ = rt^


def test_reactor_accessor_returns_owned_reactor() raises:
    var rt = AwsLambdaRuntime[NoopSink](_sink(), BACKEND_MOCK)
    ref reactor = rt.reactor()
    var none = reactor.try_pop_any_completion(List[Int64]())
    assert_true(not none)
    _ = rt^


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
