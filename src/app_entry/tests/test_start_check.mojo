# =============================================================================
# app_entry/tests/test_start_check.mojo — each row of the start-check table,
# with a fixed environment.
# =============================================================================
#
# Holds the table of start_check.mojo (komira-ai/mopm,
# docs/design/build-settings.md, section 5) row by row, each refusal by its
# whole message, and which variables the check reads:
#
#   * test_lambda_starts_with_the_runtime_api_and_returns_its_address
#   * test_lambda_refuses_without_the_runtime_api: unset, and set but empty
#   * test_cloud_run_starts_as_a_service
#   * test_cloud_run_refuses_a_job_even_with_k_service: CLOUD_RUN_JOB is read
#     first
#   * test_cloud_run_refuses_without_k_service: unset, and set but empty
#   * test_machine_starts_with_no_place_marker: both hosts, and a job marker
#     alone does not refuse a machine program
#   * test_machine_refuses_in_lambda
#   * test_machine_refuses_in_cloud_run
#   * test_machine_names_lambda_when_both_markers_are_set
#   * test_each_place_reads_only_its_markers: the names read, in order
#   * test_a_fixed_environment_reads_unset_as_empty
#   * test_the_process_environment_reads_the_process: a variable the
#     library's test_env sets, and one nothing sets
#   * test_a_refused_start_returns_no_address: start_or_refuse, which serve
#     and run end the process on (its message on standard error is
#     test_start_exit's)
#   * test_a_start_that_passes_returns_the_address
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from app_entry.environment import FixedEnvironment, ProcessEnvironment
from app_entry.places import (
    PLACE_AWS_LAMBDA,
    PLACE_CLOUD_RUN,
    PLACE_MACHINE_OWNED,
    PLACE_MACHINE_SHARED,
)
from app_entry.start_check import StartCheck, start_check, start_or_refuse

comptime _LAMBDA_API = "localhost:9001"

comptime _NOT_IN_LAMBDA = 'this program was built for AWS Lambda (runs-on = "aws-lambda"), and AWS_LAMBDA_RUNTIME_API is not set: it is not running in Lambda. Build it for this place with mopm build --runs-on <place>.'
comptime _CLOUD_RUN_AS_JOB = 'this program was built for a Cloud Run service (runs-on = "cloud-run"), and CLOUD_RUN_JOB is set: it is running as a Cloud Run job. A job is not a request router; see open question 2.'
comptime _NOT_IN_CLOUD_RUN = 'this program was built for Cloud Run (runs-on = "cloud-run"), and K_SERVICE is not set: it is not running as a Cloud Run service. Build it for this place with mopm build --runs-on <place>.'
comptime _MACHINE_IN_LAMBDA = 'this program was built for a machine (runs-on = "machine"), and AWS_LAMBDA_RUNTIME_API is set: it is running in AWS Lambda. Build it with mopm build --runs-on aws-lambda.'
comptime _MACHINE_IN_CLOUD_RUN = 'this program was built for a machine (runs-on = "machine"), and K_SERVICE is set: it is running as a Cloud Run service. Build it with mopm build --runs-on cloud-run.'


def _env(pairs: List[String]) -> FixedEnvironment:
    """A fixed environment of `pairs`: a name, then its value, and so on."""
    var env = FixedEnvironment()
    for i in range(0, len(pairs), 2):
        env.set(pairs[i], pairs[i + 1])
    return env^


def _assert_starts(check: StartCheck, lambda_api: String) raises:
    assert_false(Bool(check.refusal), "the start was refused")
    assert_equal(check.lambda_runtime_api, lambda_api)


def _assert_refused(check: StartCheck, message: String) raises:
    assert_true(Bool(check.refusal), "the start was not refused")
    assert_equal(check.refusal.value(), message)
    assert_equal(check.lambda_runtime_api, "")


def test_lambda_starts_with_the_runtime_api_and_returns_its_address() raises:
    var env = _env(["AWS_LAMBDA_RUNTIME_API", _LAMBDA_API])
    _assert_starts(start_check(PLACE_AWS_LAMBDA, env), _LAMBDA_API)


def test_lambda_refuses_without_the_runtime_api() raises:
    var unset = _env(["K_SERVICE", "svc"])
    _assert_refused(start_check(PLACE_AWS_LAMBDA, unset), _NOT_IN_LAMBDA)
    var empty = _env(["AWS_LAMBDA_RUNTIME_API", ""])
    _assert_refused(start_check(PLACE_AWS_LAMBDA, empty), _NOT_IN_LAMBDA)


def test_cloud_run_starts_as_a_service() raises:
    var env = _env(["K_SERVICE", "svc"])
    _assert_starts(start_check(PLACE_CLOUD_RUN, env), "")


def test_cloud_run_refuses_a_job_even_with_k_service() raises:
    var job = _env(["CLOUD_RUN_JOB", "job"])
    _assert_refused(start_check(PLACE_CLOUD_RUN, job), _CLOUD_RUN_AS_JOB)
    var both = _env(["CLOUD_RUN_JOB", "job", "K_SERVICE", "svc"])
    _assert_refused(start_check(PLACE_CLOUD_RUN, both), _CLOUD_RUN_AS_JOB)


def test_cloud_run_refuses_without_k_service() raises:
    var unset = _env(["AWS_LAMBDA_RUNTIME_API", _LAMBDA_API])
    _assert_refused(start_check(PLACE_CLOUD_RUN, unset), _NOT_IN_CLOUD_RUN)
    var empty = _env(["K_SERVICE", "", "CLOUD_RUN_JOB", ""])
    _assert_refused(start_check(PLACE_CLOUD_RUN, empty), _NOT_IN_CLOUD_RUN)


def test_machine_starts_with_no_place_marker() raises:
    for place in [PLACE_MACHINE_OWNED, PLACE_MACHINE_SHARED]:
        var none = FixedEnvironment()
        _assert_starts(start_check(place, none), "")
        var job = _env(["CLOUD_RUN_JOB", "job"])
        _assert_starts(start_check(place, job), "")
        var empty = _env(["AWS_LAMBDA_RUNTIME_API", "", "K_SERVICE", ""])
        _assert_starts(start_check(place, empty), "")


def test_machine_refuses_in_lambda() raises:
    for place in [PLACE_MACHINE_OWNED, PLACE_MACHINE_SHARED]:
        var env = _env(["AWS_LAMBDA_RUNTIME_API", _LAMBDA_API])
        _assert_refused(start_check(place, env), _MACHINE_IN_LAMBDA)


def test_machine_refuses_in_cloud_run() raises:
    for place in [PLACE_MACHINE_OWNED, PLACE_MACHINE_SHARED]:
        var env = _env(["K_SERVICE", "svc"])
        _assert_refused(start_check(place, env), _MACHINE_IN_CLOUD_RUN)


def test_machine_names_lambda_when_both_markers_are_set() raises:
    var env = _env(["K_SERVICE", "svc", "AWS_LAMBDA_RUNTIME_API", _LAMBDA_API])
    _assert_refused(start_check(PLACE_MACHINE_OWNED, env), _MACHINE_IN_LAMBDA)


def _reads(place: UInt8, var env: FixedEnvironment) raises -> String:
    _ = start_check(place, env)
    var out = String("")
    for i in range(len(env.reads)):
        if i > 0:
            out += ","
        out += env.reads[i]
    return out


def test_each_place_reads_only_its_markers() raises:
    assert_equal(_reads(PLACE_AWS_LAMBDA, FixedEnvironment()), "AWS_LAMBDA_RUNTIME_API")
    assert_equal(_reads(PLACE_CLOUD_RUN, _env(["K_SERVICE", "svc"])), "CLOUD_RUN_JOB,K_SERVICE")
    assert_equal(_reads(PLACE_CLOUD_RUN, _env(["CLOUD_RUN_JOB", "job"])), "CLOUD_RUN_JOB")
    assert_equal(_reads(PLACE_MACHINE_SHARED, FixedEnvironment()), "AWS_LAMBDA_RUNTIME_API,K_SERVICE")
    assert_equal(
        _reads(PLACE_MACHINE_OWNED, _env(["AWS_LAMBDA_RUNTIME_API", _LAMBDA_API])),
        "AWS_LAMBDA_RUNTIME_API",
    )


def test_a_fixed_environment_reads_unset_as_empty() raises:
    var env = _env(["K_SERVICE", "svc"])
    assert_equal(env.get("K_SERVICE"), "svc")
    assert_equal(env.get("CLOUD_RUN_JOB"), "")
    assert_equal(len(env.reads), 2)


def test_the_process_environment_reads_the_process() raises:
    var env = ProcessEnvironment()
    assert_equal(env.get("APP_ENTRY_TEST_VALUE"), "set by the library's test_env")
    assert_equal(env.get("APP_ENTRY_TEST_UNSET"), "")


def test_a_refused_start_returns_no_address() raises:
    var env = _env(["K_SERVICE", "svc"])
    assert_false(Bool(start_or_refuse(PLACE_AWS_LAMBDA, env)))
    var machine = _env(["K_SERVICE", "svc"])
    assert_false(Bool(start_or_refuse(PLACE_MACHINE_SHARED, machine)))


def test_a_start_that_passes_returns_the_address() raises:
    var env = _env(["AWS_LAMBDA_RUNTIME_API", _LAMBDA_API])
    assert_equal(start_or_refuse(PLACE_AWS_LAMBDA, env).value(), _LAMBDA_API)
    var machine = _env([])
    assert_equal(start_or_refuse(PLACE_MACHINE_OWNED, machine).value(), "")


def main() raises:
    var suite = TestSuite()
    suite.test[test_lambda_starts_with_the_runtime_api_and_returns_its_address]()
    suite.test[test_lambda_refuses_without_the_runtime_api]()
    suite.test[test_cloud_run_starts_as_a_service]()
    suite.test[test_cloud_run_refuses_a_job_even_with_k_service]()
    suite.test[test_cloud_run_refuses_without_k_service]()
    suite.test[test_machine_starts_with_no_place_marker]()
    suite.test[test_machine_refuses_in_lambda]()
    suite.test[test_machine_refuses_in_cloud_run]()
    suite.test[test_machine_names_lambda_when_both_markers_are_set]()
    suite.test[test_each_place_reads_only_its_markers]()
    suite.test[test_a_fixed_environment_reads_unset_as_empty]()
    suite.test[test_the_process_environment_reads_the_process]()
    suite.test[test_a_refused_start_returns_no_address]()
    suite.test[test_a_start_that_passes_returns_the_address]()
    suite^.run()
