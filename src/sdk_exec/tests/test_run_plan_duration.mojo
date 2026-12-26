# =============================================================================
# run_plan: an INT64 column cast to a DURATION type and back
# =============================================================================
#
# Covers: a plan whose projection casts an INT64 column to an Arrow duration
# type (`Expr.cast_to_arrow`) runs through run_plan with no SQL cast spelling
# for it. The output column is typed as that duration, holds the input values
# as ticks of the target unit (no scaling), and keeps the input's nulls; a
# cast of the duration back to INT64 answers the original values.
#
# The plan is bound from SQL over a Parquet file of one nullable INT64 column
# `k` holding 5, NULL, -7, 0 and 86400 (`plan_from_sql`), and a projection of
# the cast expressions is put on top of it.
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
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatchBuilder, SchemaBuilder
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from plan_expr.expr import Expr
from plan_ir.logical_plan import ExprArray, LogicalPlan
from runtime_paths import test_tmpdir
from sdk_exec.engine_catalog import register_parquet
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import SqlOutcome, run_plan
from sql.sql_frontend import plan_from_sql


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


def _run(name: String, var cast: Expr) raises -> SqlOutcome:
    """Run `select <cast> as v from <the ticks file>` as a plan."""
    var authoring = EngineContext(EngineOptions(worker_count=2))
    register_parquet(
        authoring, "ticks", _ticks_parquet(test_tmpdir() + "/" + name + ".parquet")
    )
    var base = plan_from_sql(
        String("select k from ticks"), authoring.catalog, authoring.footers
    )
    var exprs = ExprArray()
    exprs.append(Expr.alias(cast^, String("v")))
    var plan = LogicalPlan.project(exprs^, base^)
    var fresh = EngineContext(EngineOptions(worker_count=2))
    var outcome = run_plan(fresh, plan^)
    if outcome.refusal:
        ref r = outcome.refusal.value()
        raise Error("refused at " + r.step + ": " + r.reason)
    return outcome^


def _assert_ticks(outcome: SqlOutcome, at: ArrowType) raises:
    """The one output column is typed `at` and holds the five input rows."""
    assert_equal(len(outcome.batches), 1)
    ref batch = outcome.batches[0]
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


def test_int64_to_duration_us_relabels_the_ticks() raises:
    var out = _run(
        String("duration_us"),
        Expr.cast_to_arrow(Expr.col_ref(String("k")), ArrowType.DURATION_US),
    )
    _assert_ticks(out, ArrowType.DURATION_US)


def test_duration_us_to_int64_round_trips() raises:
    var back = Expr.cast_to_arrow(
        Expr.cast_to_arrow(Expr.col_ref(String("k")), ArrowType.DURATION_US),
        ArrowType.INT64,
    )
    var out = _run(String("duration_us_back"), back^)
    _assert_ticks(out, ArrowType.INT64)


def test_int64_to_duration_s_relabels_the_ticks() raises:
    var out = _run(
        String("duration_s"),
        Expr.cast_to_arrow(Expr.col_ref(String("k")), ArrowType.DURATION_S),
    )
    _assert_ticks(out, ArrowType.DURATION_S)


def main() raises:
    var suite = TestSuite()
    suite.test[test_int64_to_duration_us_relabels_the_ticks]()
    suite.test[test_duration_us_to_int64_round_trips]()
    suite.test[test_int64_to_duration_s_relabels_the_ticks]()
    suite^.run()
