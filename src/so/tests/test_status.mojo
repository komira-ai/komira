# The status codes, the ABI version and the two-call buffer test.
#
# Rows: the seven codes have the values the C header documents (0, -1 .. -6),
# the six steps are 0 .. 5 in pipeline order, the three Hive modes are the
# engine's HIVE_PARTITIONING_* values (AUTO 0, ON 1, OFF 2),
# the version is major * 1000 + minor and decodes back to the two parts, and
# buffer_status is TOO_SMALL exactly when the capacity is below the length
# (zero capacity for a non-empty text, one byte short) and OK at the length,
# above it, and for an empty text with no capacity; input_length_status accepts
# zero and exactly KOMIRA_MAX_INPUT_BYTES (64 MiB) and refuses one byte more,
# the largest unsigned value and the unsigned image of -1. is_cancelled_error
# accepts only the `QUERY_CANCELLED: ` prefix (not the word without its colon
# and space, not the engine's cancelled text without the word, not the word
# later in the text, not the empty text). udf_failure_reason drops the worker
# runtime's `[Processor] ` wrapper only from a UDF failure (UDF_RAISED,
# PIPELINE_UDF_UNBOUND) and keeps every other text as it is; runtime_options
# are the non-empty lines of komira_udf_runtime_set's option text.
from std.testing import assert_equal, assert_false, assert_true

from file_binding.read_options import HIVE_PARTITIONING_AUTO, HIVE_PARTITIONING_OFF, HIVE_PARTITIONING_ON

from so import (
    ABI_MAJOR,
    ABI_MINOR,
    KOMIRA_ERR_BUFFER_TOO_SMALL,
    KOMIRA_ERR_CANCELLED,
    KOMIRA_ERR_ENGINE,
    KOMIRA_ERR_NULL_ARG,
    KOMIRA_ERR_NULL_CTX,
    KOMIRA_ERR_TOO_LARGE,
    KOMIRA_HIVE_AUTO,
    KOMIRA_HIVE_OFF,
    KOMIRA_HIVE_ON,
    KOMIRA_MAX_INPUT_BYTES,
    KOMIRA_OK,
    KOMIRA_STEP_BIND,
    KOMIRA_STEP_EXECUTE,
    KOMIRA_STEP_LOWER,
    KOMIRA_STEP_NONE,
    KOMIRA_STEP_OPTIMIZE,
    KOMIRA_STEP_PARSE,
    QUERY_CANCELLED,
    abi_version,
    buffer_status,
    input_length_status,
    is_cancelled_error,
)
from so.udf_runtime import runtime_options, udf_failure_reason


def test_code_values() raises:
    assert_equal(KOMIRA_OK, Int32(0))
    assert_equal(KOMIRA_ERR_NULL_CTX, Int32(-1))
    assert_equal(KOMIRA_ERR_NULL_ARG, Int32(-2))
    assert_equal(KOMIRA_ERR_ENGINE, Int32(-3))
    assert_equal(KOMIRA_ERR_BUFFER_TOO_SMALL, Int32(-4))
    assert_equal(KOMIRA_ERR_TOO_LARGE, Int32(-5))
    assert_equal(KOMIRA_ERR_CANCELLED, Int32(-6))


def test_step_values() raises:
    assert_equal(KOMIRA_STEP_NONE, Int32(0))
    assert_equal(KOMIRA_STEP_PARSE, Int32(1))
    assert_equal(KOMIRA_STEP_BIND, Int32(2))
    assert_equal(KOMIRA_STEP_OPTIMIZE, Int32(3))
    assert_equal(KOMIRA_STEP_LOWER, Int32(4))
    assert_equal(KOMIRA_STEP_EXECUTE, Int32(5))


def test_hive_modes() raises:
    assert_equal(KOMIRA_HIVE_AUTO, Int32(0))
    assert_equal(KOMIRA_HIVE_ON, Int32(1))
    assert_equal(KOMIRA_HIVE_OFF, Int32(2))
    assert_equal(KOMIRA_HIVE_AUTO, Int32(HIVE_PARTITIONING_AUTO))
    assert_equal(KOMIRA_HIVE_ON, Int32(HIVE_PARTITIONING_ON))
    assert_equal(KOMIRA_HIVE_OFF, Int32(HIVE_PARTITIONING_OFF))


def test_version_scheme() raises:
    var v = abi_version()
    assert_equal(v, Int32(2000))
    assert_equal(v // Int32(1000), ABI_MAJOR)
    assert_equal(v % Int32(1000), ABI_MINOR)


def test_buffer_status() raises:
    assert_equal(buffer_status(5, UInt64(0)), KOMIRA_ERR_BUFFER_TOO_SMALL)
    assert_equal(buffer_status(5, UInt64(4)), KOMIRA_ERR_BUFFER_TOO_SMALL)
    assert_equal(buffer_status(5, UInt64(5)), KOMIRA_OK)
    assert_equal(buffer_status(5, UInt64(64)), KOMIRA_OK)
    assert_equal(buffer_status(0, UInt64(0)), KOMIRA_OK)


def test_input_length_status() raises:
    assert_equal(KOMIRA_MAX_INPUT_BYTES, UInt64(67108864))
    assert_equal(input_length_status(UInt64(0)), KOMIRA_OK)
    assert_equal(input_length_status(UInt64(1)), KOMIRA_OK)
    assert_equal(input_length_status(KOMIRA_MAX_INPUT_BYTES), KOMIRA_OK)
    assert_equal(
        input_length_status(KOMIRA_MAX_INPUT_BYTES + UInt64(1)),
        KOMIRA_ERR_TOO_LARGE,
    )
    assert_equal(input_length_status(UInt64.MAX), KOMIRA_ERR_TOO_LARGE)
    assert_equal(
        input_length_status(UInt64(0) - UInt64(1)), KOMIRA_ERR_TOO_LARGE
    )


def test_is_cancelled_error_reads_only_the_prefix() raises:
    assert_equal(String(QUERY_CANCELLED), String("QUERY_CANCELLED"))
    assert_true(is_cancelled_error(String("QUERY_CANCELLED: execute: x")))
    assert_false(is_cancelled_error(String("QUERY_CANCELLED")))
    assert_false(is_cancelled_error(String("QUERY_CANCELLEDexecute")))
    assert_false(
        is_cancelled_error(
            String("execute: pipeline_exec: the query was cancelled")
        )
    )
    assert_false(is_cancelled_error(String("bind: QUERY_CANCELLED: x")))
    assert_false(is_cancelled_error(String("")))


def test_only_a_udf_failure_loses_the_worker_wrapper() raises:
    assert_equal(udf_failure_reason(String("[Processor] UDF_RAISED: UDF 0 (f, r) (ERR_RAISED): x")),
                 String("UDF_RAISED: UDF 0 (f, r) (ERR_RAISED): x"))
    assert_equal(udf_failure_reason(String("[Processor] PIPELINE_UDF_UNBOUND: an OP_UDF_APPLY calls UDF 1")),
                 String("PIPELINE_UDF_UNBOUND: an OP_UDF_APPLY calls UDF 1"))
    assert_equal(udf_failure_reason(String("[Processor] MEMORY_BUDGET_EXCEEDED: pipeline_exec: x")),
                 String("[Processor] MEMORY_BUDGET_EXCEEDED: pipeline_exec: x"))
    assert_equal(udf_failure_reason(String("[Processor] PipelineCompiler: UDF_RAISED: x")),
                 String("[Processor] PipelineCompiler: UDF_RAISED: x"))
    assert_equal(udf_failure_reason(String("[Processor] boom")), String("[Processor] boom"))
    assert_equal(udf_failure_reason(String("UDF_RAISED: x")), String("UDF_RAISED: x"))
    assert_equal(udf_failure_reason(String("[Processor] ")), String("[Processor] "))


def test_runtime_options_are_the_non_empty_lines() raises:
    # The option text of komira_udf_runtime_set: its lines are the options, empty lines skipped.
    var opts = runtime_options(String("a=1\n\nb=2\n"))
    assert_equal(len(opts), 2)
    assert_equal(opts[0], String("a=1"))
    assert_equal(opts[1], String("b=2"))


def main() raises:
    test_code_values()
    test_step_values()
    test_hive_modes()
    test_input_length_status()
    test_version_scheme()
    test_buffer_status()
    test_is_cancelled_error_reads_only_the_prefix()
    test_only_a_udf_failure_loses_the_worker_wrapper()
    test_runtime_options_are_the_non_empty_lines()
    print("OK")
