# =============================================================================
# app_entry/tests/test_run_in.mojo — `run`'s body hands a Program the runtime
# of each place.
# =============================================================================
#
# `run_in` with each of the four real places and a fixed environment in which
# the place's start check passes. The program reports the runtime it was
# handed by raising it (`Program.run` takes `self` immutably), and the raise
# reaches the test through `run_in`:
#
#   * test_lambda_runs_the_program_on_aws_lambda_runtime: MODEL_AWS_LAMBDA
#   * test_cloud_run_runs_the_program_on_gcp_cloud_run_runtime: MODEL_CLOUD_RUN
#   * test_an_owned_machine_runs_the_program_on_one_worker_per_core:
#     MODEL_SHARE_NOTHING_PER_CORE, with num_physical_cores() workers
#   * test_a_shared_machine_runs_the_program_on_blocking_runtime:
#     MODEL_CURRENT_THREAD_BLOCKING
#   * test_a_program_that_returns_ends_run_in: no raise, run_in returns 0
#   * test_a_refused_start_returns_2_and_never_runs_the_program
# =============================================================================

from std.sys import num_physical_cores
from std.testing import TestSuite, assert_equal

from async_rt.runtime.runtime_trait import (
    MODEL_AWS_LAMBDA,
    MODEL_CLOUD_RUN,
    MODEL_CURRENT_THREAD_BLOCKING,
    MODEL_SHARE_NOTHING_PER_CORE,
    Runtime,
)

from app_entry.entry import Program, run_in
from app_entry.environment import FixedEnvironment
from app_entry.places import (
    AwsLambdaPlace,
    CloudRunPlace,
    OwnedMachinePlace,
    PlaceEntry,
    SharedMachinePlace,
)


struct _Reports(Program):
    """Raises the model and the worker count of the runtime it is handed."""

    def __init__(out self):
        pass

    def run[RT: Runtime](self, mut rt: RT) raises:
        raise Error(
            String("model=")
            + String(Int(RT.RUNTIME_MODEL))
            + " workers="
            + String(rt.worker_count())
        )


struct _Returns(Program):
    def __init__(out self):
        pass

    def run[RT: Runtime](self, mut rt: RT) raises:
        _ = rt


def _ran[P: PlaceEntry](var place: P, name: String, value: String) raises -> String:
    var env = FixedEnvironment()
    if name.byte_length() > 0:
        env.set(name, value)
    try:
        _ = run_in(place^, _Reports(), env)
    except e:
        return String(e)
    raise Error("the program did not run")


def _model(m: UInt8) -> String:
    return String("model=") + String(Int(m))


def test_lambda_runs_the_program_on_aws_lambda_runtime() raises:
    var got = _ran(AwsLambdaPlace(), "AWS_LAMBDA_RUNTIME_API", "localhost:9001")
    assert_equal(got, _model(MODEL_AWS_LAMBDA) + " workers=1")


def test_cloud_run_runs_the_program_on_gcp_cloud_run_runtime() raises:
    var got = _ran(CloudRunPlace(), "K_SERVICE", "svc")
    assert_equal(got, _model(MODEL_CLOUD_RUN) + " workers=1")


def test_an_owned_machine_runs_the_program_on_one_worker_per_core() raises:
    var got = _ran(OwnedMachinePlace(), "", "")
    assert_equal(
        got,
        _model(MODEL_SHARE_NOTHING_PER_CORE)
        + " workers="
        + String(num_physical_cores()),
    )


def test_a_shared_machine_runs_the_program_on_blocking_runtime() raises:
    var got = _ran(SharedMachinePlace(), "", "")
    assert_equal(got, _model(MODEL_CURRENT_THREAD_BLOCKING) + " workers=1")


def test_a_program_that_returns_ends_run_in() raises:
    var env = FixedEnvironment()
    assert_equal(run_in(SharedMachinePlace(), _Returns(), env), 0)
    assert_equal(len(env.reads), 2)


def test_a_refused_start_returns_2_and_never_runs_the_program() raises:
    var env = FixedEnvironment()
    assert_equal(run_in(CloudRunPlace(), _Reports(), env), 2)
    var machine = FixedEnvironment()
    machine.set("AWS_LAMBDA_RUNTIME_API", "localhost:9001")
    assert_equal(run_in(OwnedMachinePlace(), _Reports(), machine), 2)


def main() raises:
    var suite = TestSuite()
    suite.test[test_lambda_runs_the_program_on_aws_lambda_runtime]()
    suite.test[test_cloud_run_runs_the_program_on_gcp_cloud_run_runtime]()
    suite.test[test_an_owned_machine_runs_the_program_on_one_worker_per_core]()
    suite.test[test_a_shared_machine_runs_the_program_on_blocking_runtime]()
    suite.test[test_a_program_that_returns_ends_run_in]()
    suite.test[test_a_refused_start_returns_2_and_never_runs_the_program]()
    suite^.run()
