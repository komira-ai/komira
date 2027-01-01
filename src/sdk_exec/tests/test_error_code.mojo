# =============================================================================
# error_code: the named code of an engine error, read from its reason
# =============================================================================
#
# What these tests prove:
#
#   * The three SQL front-end prefixes (`SQL syntax error: `, `SQL bind
#     error: `, `SQL not supported: `) map to their codes.
#   * An upper-case word of two or more underscore-joined parts followed by
#     `: ` is the code, digits included.
#   * A memory refusal wrapped by the worker runtime
#     (`[Processor] MEMORY_BUDGET_EXCEEDED: `) has the code
#     MEMORY_BUDGET_EXCEEDED, and no other code is read through the wrapper.
#   * Texts with no code give "": no prefix, one part, lower case, no
#     colon-space, a trailing underscore, an empty text.

from std.testing import TestSuite, assert_equal

from sdk_exec.error_code import error_code


def test_error_code_sql_prefixes() raises:
    assert_equal(error_code(String("SQL syntax error: x")), String("SQL_SYNTAX_ERROR"))
    assert_equal(error_code(String("SQL bind error: x")), String("SQL_BIND_ERROR"))
    assert_equal(error_code(String("SQL not supported: x")), String("SQL_NOT_SUPPORTED"))


def test_error_code_upper_word_prefix() raises:
    assert_equal(
        error_code(String("LOWERING_WINDOW_UNSERVED: a window")),
        String("LOWERING_WINDOW_UNSERVED"),
    )
    assert_equal(
        error_code(String("STATEMENT_NOT_A_QUERY: DDL")),
        String("STATEMENT_NOT_A_QUERY"),
    )
    assert_equal(
        error_code(String("OPTIMIZE_UNRESOLVED_SCALAR: s")),
        String("OPTIMIZE_UNRESOLVED_SCALAR"),
    )
    assert_equal(
        error_code(String("CREDENTIALS_INVALID: add credential: x")),
        String("CREDENTIALS_INVALID"),
    )
    assert_equal(
        error_code(String("STORAGE_URL_REFUSED: s3://x")),
        String("STORAGE_URL_REFUSED"),
    )
    assert_equal(error_code(String("A1_B2: x")), String("A1_B2"))


def test_error_code_of_a_memory_refusal_wrapped_by_the_worker_runtime() raises:
    assert_equal(
        error_code(String("[Processor] MEMORY_BUDGET_EXCEEDED: pipeline_exec: x")),
        String("MEMORY_BUDGET_EXCEEDED"),
    )
    assert_equal(
        error_code(String("MEMORY_BUDGET_EXCEEDED: pipeline_exec: x")),
        String("MEMORY_BUDGET_EXCEEDED"),
    )
    # Only that code is read through the wrapper.
    assert_equal(error_code(String("[Processor] LOWERING_WINDOW_UNSERVED: x")), String(""))
    assert_equal(error_code(String("[Processor] MEMORY_BUDGET_EXCEEDED:x")), String(""))


def test_error_code_texts_without_a_code() raises:
    assert_equal(error_code(String("[Processor] pipeline failed")), String(""))
    assert_equal(error_code(String("parquet footer 'x': bad magic")), String(""))
    assert_equal(error_code(String("ArrowCStreamExport: column x")), String(""))
    assert_equal(error_code(String("komira_plan_stream: plan or out is NULL")), String(""))
    assert_equal(error_code(String("ERR: x")), String(""))
    assert_equal(error_code(String("SQL: x")), String(""))
    assert_equal(error_code(String("")), String(""))
    # Near misses of the word rule.
    assert_equal(error_code(String("LOWERING_WINDOW_UNSERVED")), String(""))
    assert_equal(error_code(String("LOWERING_WINDOW_UNSERVED:x")), String(""))
    assert_equal(error_code(String("LOWERING_WINDOW_UNSERVED :x")), String(""))
    assert_equal(error_code(String("lowering_window: x")), String(""))
    assert_equal(error_code(String("Lowering_Window: x")), String(""))
    assert_equal(error_code(String("_LOWERING: x")), String(""))
    assert_equal(error_code(String("1ABC_DEF: x")), String(""))
    assert_equal(error_code(String("LOWERING_: x")), String(""))
    assert_equal(error_code(String("LOWERING__WINDOW: x")), String(""))
    assert_equal(error_code(String("SQL syntax error:x")), String(""))
    assert_equal(error_code(String("an SQL syntax error: x")), String(""))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
