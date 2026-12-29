# =============================================================================
# libkomira runs a plan: an INT64 column cast to a DURATION type and back
# =============================================================================
#
# Covers: a plan whose projection casts an INT64 column to an Arrow duration
# type (`Expr.cast_to_arrow`) runs through libkomira with no SQL cast spelling
# for it. The output column is typed as that duration, holds the input values
# as ticks of the target unit (no scaling), and keeps the input's nulls; a
# cast of the duration back to INT64 answers the original values.
#
# The plan is bound from SQL over a Parquet file of one nullable INT64 column
# `k` holding 5, NULL, -7, 0 and 86400, and a projection of the cast
# expressions is put on top of it, all in this process; the library runs the
# plan's bytes (`komira_plan_stream`).
#
# What each test proves:
#   * test_int64_to_duration_us_relabels_the_ticks: the output column is
#     DURATION_US; its values are 5, -7, 0 and 86400, and its second row is
#     NULL.
#   * test_duration_us_to_int64_round_trips: casting the DURATION_US column
#     back to INT64 gives an INT64 column with the original values and the
#     same NULL.
#   * test_int64_to_duration_s_relabels_the_ticks: the same values cast to
#     DURATION_S are typed DURATION_S and are not multiplied or divided.
#   * test_a_wrong_library_fails_every_check: each test above fails on
#     the wrong-row stand-in, once answering every call and once refusing it.
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from komira_so_door import (
    LIBKOMIRA,
    Check,
    require_each_fails,
)
from komira_sql_door import only_batch, open_sql_door
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from plan_expr.expr import Expr
from plan_ir.logical_plan import ExprArray, LogicalPlan
from runtime_paths import test_tmpdir


def _ticks_parquet(path: String) raises -> String:
    """A Parquet file at `path` of one nullable INT64 column `k`: 5, NULL, -7,
    0, 86400."""
    var arr = PrimitiveArray[DType.int64].allocate_nullable(5)
    arr.set(0, Int64(5))
    arr._set_null(1)
    arr.set(2, Int64(-7))
    arr.set(3, Int64(0))
    arr.set(4, Int64(86400))
    var sb = SchemaBuilder()
    sb.add_field(Field(String("k"), ArrowType.INT64, True))
    var rbb = RecordBatchBuilder()
    rbb.add_column(Column.from_primitive[DType.int64](arr^))
    var bytes = write_record_batch_to_parquet_bytes(rbb.build(sb.build()))
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()
    return path


def _run(library: Int, name: String, var cast: Expr) raises -> RecordBatch:
    """Run `select <cast> as v from <the ticks file>` as a plan."""
    var door = open_sql_door(library)
    door.register_parquet(
        "ticks", _ticks_parquet(test_tmpdir() + "/" + name + ".parquet")
    )
    var base = door.bind("select k from ticks")
    var exprs = ExprArray()
    exprs.append(Expr.alias(cast^, String("v")))
    return only_batch(door.run(LogicalPlan.project(exprs^, base^)))


def _assert_ticks(batch: RecordBatch, at: ArrowType) raises:
    """The one output column is typed `at` and holds the five input rows."""
    assert_equal(batch.num_rows(), 5)
    ref col = batch.column_at(0)
    assert_true(col.arrow_type == at, "the output column has the wrong Arrow type")
    var arr = col.as_primitive[DType.int64]()
    var want = List[Int64]()
    want.append(Int64(5))
    want.append(Int64(0))
    want.append(Int64(-7))
    want.append(Int64(0))
    want.append(Int64(86400))
    for i in range(5):
        if i == 1:
            assert_true(arr.is_null(i), "row 1 is not NULL")
        else:
            assert_true(not arr.is_null(i), "a non-null row came out NULL")
            assert_equal(arr.get(i), want[i])


def _int64_to_duration_us_relabels_the_ticks(library: Int) raises:
    var out = _run(
        library,
        String("duration_us"),
        Expr.cast_to_arrow(Expr.col_ref(String("k")), ArrowType.DURATION_US),
    )
    _assert_ticks(out, ArrowType.DURATION_US)


def _duration_us_to_int64_round_trips(library: Int) raises:
    var back = Expr.cast_to_arrow(
        Expr.cast_to_arrow(Expr.col_ref(String("k")), ArrowType.DURATION_US),
        ArrowType.INT64,
    )
    var out = _run(library, String("duration_us_back"), back^)
    _assert_ticks(out, ArrowType.INT64)


def _int64_to_duration_s_relabels_the_ticks(library: Int) raises:
    var out = _run(
        library,
        String("duration_s"),
        Expr.cast_to_arrow(Expr.col_ref(String("k")), ArrowType.DURATION_S),
    )
    _assert_ticks(out, ArrowType.DURATION_S)


def test_int64_to_duration_us_relabels_the_ticks() raises:
    _int64_to_duration_us_relabels_the_ticks(LIBKOMIRA)


def test_duration_us_to_int64_round_trips() raises:
    _duration_us_to_int64_round_trips(LIBKOMIRA)


def test_int64_to_duration_s_relabels_the_ticks() raises:
    _int64_to_duration_s_relabels_the_ticks(LIBKOMIRA)


def test_a_wrong_library_fails_every_check() raises:
    var names = List[String]()
    var checks = List[Check]()
    names.append("int64_to_duration_us_relabels_the_ticks")
    checks.append(_int64_to_duration_us_relabels_the_ticks)
    names.append("duration_us_to_int64_round_trips")
    checks.append(_duration_us_to_int64_round_trips)
    names.append("int64_to_duration_s_relabels_the_ticks")
    checks.append(_int64_to_duration_s_relabels_the_ticks)
    require_each_fails(names, checks)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
