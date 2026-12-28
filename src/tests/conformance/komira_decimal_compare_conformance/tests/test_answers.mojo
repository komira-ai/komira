# =============================================================================
# The verdict of the decimal compare tests, over answers written here
# =============================================================================
#
# `judge` says whether the engine's answer to a WHERE text is DuckDB's, and
# `read_answer` reads that answer. No query is run.
#
# What each test proves:
#   * test_an_equal_answer_is_no_problem: the rows and id sum DuckDB gives, zero
#     rows included, are no problem.
#   * test_a_different_count_or_sum_is_a_problem: a row more, and an id sum off by
#     one, are each a problem that names both answers.
#   * test_a_refusal_where_duckdb_answers_is_a_problem.
#   * test_where_duckdb_raises_only_a_refusal_naming_the_type_passes: a refusal
#     whose reason names DECIMAL(, INT or Overflow passes; an answer, and a
#     refusal for another reason, are problems.
#   * test_a_failure_is_always_a_problem: what is neither an answer nor a refusal
#     is a problem, where DuckDB raises too, whatever types its text names.
#   * test_read_answer_reads_one_row: a BIGINT and a NULL sum are read; two rows,
#     and a sum of another type, are errors.
#   * test_problems_are_raised_with_their_count.

from std.testing import TestSuite, assert_equal, assert_raises, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatchBuilder
from arrow.schema import Field, RecordBatch, SchemaBuilder
from komira_decimal_compare_conformance.answers import (
    Answer,
    assert_no_problems,
    judge,
    read_answer,
)


def _judged(got: Answer, want_rows: Int, want_sum: Int, want_errors: Int) -> List[String]:
    var problems = List[String]()
    judge("a < 1", got, want_rows, want_sum, want_errors, problems)
    return problems^


def test_an_equal_answer_is_no_problem() raises:
    assert_equal(len(_judged(Answer(3, 7), 3, 7, 0)), 0)
    assert_equal(len(_judged(Answer(0, 0), 0, 0, 0)), 0)


def test_a_different_count_or_sum_is_a_problem() raises:
    var rows = _judged(Answer(4, 7), 3, 7, 0)
    assert_equal(len(rows), 1)
    assert_equal(
        rows[0],
        "a < 1: DuckDB keeps 3 rows (id sum 7), komira keeps 4 (id sum 7)",
    )
    var sums = _judged(Answer(3, 8), 3, 7, 0)
    assert_equal(len(sums), 1)
    assert_equal(
        sums[0],
        "a < 1: DuckDB keeps 3 rows (id sum 7), komira keeps 3 (id sum 8)",
    )


def test_a_refusal_where_duckdb_answers_is_a_problem() raises:
    var problems = _judged(Answer.refused("bind: no DECIMAL(39,1)"), 0, 0, 0)
    assert_equal(len(problems), 1)
    assert_equal(problems[0], "a < 1: refused at bind: no DECIMAL(39,1)")


def test_where_duckdb_raises_only_a_refusal_naming_the_type_passes() raises:
    var named: List[String] = [
        "bind: does not cast to DECIMAL(38, 2)",
        "bind: does not fit INT32",
        "execute: Overflow",
    ]
    for i in range(len(named)):
        assert_equal(len(_judged(Answer.refused(named[i].copy()), 0, 0, 5)), 0)
    var answered = _judged(Answer(0, 0), 0, 0, 5)
    assert_equal(len(answered), 1)
    assert_true("DuckDB raises a conversion error (5 rows)" in answered[0])
    var other = _judged(Answer.refused("bind: no such column"), 0, 0, 5)
    assert_equal(len(other), 1)
    assert_true("names no DECIMAL or INT type" in other[0])


def test_a_failure_is_always_a_problem() raises:
    var failure = String("PLAN_DOOR_NO_POINTER: DECIMAL(")
    for errors in range(2):
        var problems = _judged(Answer.failed(failure.copy()), 0, 0, errors)
        assert_equal(len(problems), 1)
        assert_equal(problems[0], "a < 1: no answer: " + failure)


def _two_columns(var count: Column[], var total: Column[], total_type: ArrowType) raises -> RecordBatch:
    var schema = SchemaBuilder()
    schema.add_field(Field("n", ArrowType.INT64, nullable=True))
    schema.add_field(Field("s", total_type, nullable=True))
    var batch = RecordBatchBuilder.with_capacity(2)
    batch.add_column(count^)
    batch.add_column(total^)
    return batch.build(schema.build())


def _int64s(var values: List[Int64]) raises -> Column[]:
    return Column.from_primitive[DType.int64](
        PrimitiveArray[DType.int64].from_list(values^)
    )


def test_read_answer_reads_one_row() raises:
    var one = read_answer(_two_columns(_int64s([3]), _int64s([7]), ArrowType.INT64))
    assert_equal(one.rows, 3)
    assert_equal(one.id_sum, 7)

    var null = PrimitiveArray[DType.int64].allocate_nullable(1)
    null._set_null(0)
    var none = read_answer(
        _two_columns(
            _int64s([0]), Column.from_primitive[DType.int64](null^), ArrowType.INT64
        )
    )
    assert_equal(none.rows, 0)
    assert_equal(none.id_sum, 0)

    with assert_raises(contains="the answer has 2 rows, not 1"):
        _ = read_answer(
            _two_columns(_int64s([3, 4]), _int64s([7, 8]), ArrowType.INT64)
        )
    var doubles = PrimitiveArray[DType.float64].from_list([7.0])
    with assert_raises(contains="sum(id) came back as"):
        _ = read_answer(
            _two_columns(
                _int64s([3]),
                Column.from_primitive[DType.float64](doubles^),
                ArrowType.FLOAT64,
            )
        )


def test_problems_are_raised_with_their_count() raises:
    assert_no_problems(List[String]())
    var problems: List[String] = ["first", "second"]
    with assert_raises(contains="2 answers differ from DuckDB:\n  first\n  second"):
        assert_no_problems(problems)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
