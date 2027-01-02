# =============================================================================
# libkomira runs a plan built with no SQL front end of its own
# =============================================================================
#
# Covers: plans bound from SQL in this process, encoded (plan_wire) and run by
# the published libkomira (`komira_plan_stream`), which no table is registered
# with: a filter with a sort and an aggregate answer the rows of the file; a
# plan with no FROM answers its one row; a plan over a file removed after
# binding is refused at lower naming the file, and the session runs on. That
# run_plan answers what run_sql answers, and parses no statement, is sdk_exec's
# test_run_plan.
#
# What each test proves:
#   * test_a_filter_with_a_sort_and_an_aggregate_answer: over a three-row
#     Parquet file.
#   * test_a_from_less_plan_runs_on_its_one_row: SELECT 1 AS n is one INT32
#     row, 7 / 2 is the DOUBLE 3.5, count(*) is the BIGINT 1 and a false
#     WHERE is no row with the column kept.
#   * test_a_decoded_plan_runs: the envelope a client sends gives the rows that
#     are not 2.
#   * test_run_plan_refusal_names_its_step: a plan whose file was removed after
#     binding is refused at `lower` naming the file, and the session then
#     runs a good plan.
#   * test_a_wrong_library_fails_every_check: each test above fails on
#     the wrong-row stand-in, once answering every call and once refusing it.
from std.os import remove
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from arrow.table import Table
from komira_so_door import (
    LIBKOMIRA,
    REFUSED_AT_LOWER,
    Check,
    require_each_fails,
)
from komira_sql_door import only_batch, open_sql_door
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from plan_wire import plan_to_bytes
from runtime_paths import test_tmpdir


def _three_row_parquet(path: String) raises -> String:
    """A Parquet file at `path` of one INT64 column `k` holding 1, 2 and 3."""
    var arr = PrimitiveArray[DType.int64].allocate(3)
    for i in range(3):
        arr.set(i, Scalar[DType.int64](i + 1))
    var sb = SchemaBuilder()
    sb.add_field(Field(String("k"), ArrowType.INT64, False))
    var rbb = RecordBatchBuilder()
    rbb.add_column(Column.from_primitive[DType.int64](arr^))
    var bytes = write_record_batch_to_parquet_bytes(rbb.build(sb.build()))
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()
    return path


def _rows(var table: Table) raises -> List[List[Int64]]:
    """Every row of `table` as its INT64 values."""
    return _rows_of(only_batch(table^))


def _rows_of(batch: RecordBatch) raises -> List[List[Int64]]:
    """Every row of `batch` as its INT64 values."""
    var rows = List[List[Int64]]()
    for i in range(batch.num_rows()):
        var row = List[Int64]()
        for c in range(batch.num_columns()):
            row.append(batch.column_at(c).as_primitive[DType.int64]().get(i))
        rows.append(row^)
    return rows^


def _assert_rows(got: List[List[Int64]], want: List[List[Int64]]) raises:
    assert_equal(len(got), len(want))
    for r in range(len(want)):
        assert_equal(len(got[r]), len(want[r]))
        for c in range(len(want[r])):
            assert_equal(got[r][c], want[r][c])


def _a_filter_with_a_sort_and_an_aggregate_answer(library: Int) raises:
    var door = open_sql_door(library)
    door.register_parquet("three", _three_row_parquet(test_tmpdir() + "/run_plan_three.parquet"))
    var sorted = _rows(door.run(door.bind("select k from three where k >= 2 order by k desc")))
    _assert_rows(sorted, [[Int64(3)], [Int64(2)]])
    var agg = _rows(
        door.run(door.bind("select count(*) as n, min(k) as lo, max(k) as hi from three"))
    )
    _assert_rows(agg, [[Int64(3), Int64(1), Int64(3)]])


def _a_from_less_plan_runs_on_its_one_row(library: Int) raises:
    var door = open_sql_door(library)
    var one = only_batch(door.run(door.bind("select 1 as n")))
    assert_equal(one.num_rows(), 1)
    assert_equal(one.schema.field_name(0), "n")
    assert_true(one.schema.field_arrow_type(0) == ArrowType.INT32)
    assert_equal(one.column_at(0).as_primitive[DType.int32]().get(0), Int32(1))
    var half = only_batch(door.run(door.bind("select 7 / 2 as q")))
    assert_equal(half.num_rows(), 1)
    assert_true(half.schema.field_arrow_type(0) == ArrowType.FLOAT64)
    assert_equal(half.column_at(0).as_primitive[DType.float64]().get(0), 3.5)
    var count = only_batch(door.run(door.bind("select count(*) as c")))
    assert_true(count.schema.field_arrow_type(0) == ArrowType.INT64)
    _assert_rows(_rows_of(count), [[Int64(1)]])
    # No row: the table may hold no chunk, so its own schema is read.
    var none = door.run(door.bind("select 1 as n where 1 = 0"))
    assert_equal(none.num_rows(), 0)
    assert_equal(none.num_columns(), 1)
    assert_equal(none.schema().field_name(0), "n")
    assert_true(none.schema().field_arrow_type(0) == ArrowType.INT32)


def _a_decoded_plan_runs(library: Int) raises:
    var door = open_sql_door(library)
    door.register_parquet("three", _three_row_parquet(test_tmpdir() + "/run_plan_wire.parquet"))
    var bytes = plan_to_bytes(door.bind("select k from three where k <> 2 order by k"))
    _assert_rows(_rows(door.door.run(bytes)), [[Int64(1)], [Int64(3)]])


def _run_plan_refusal_names_its_step(library: Int) raises:
    var door = open_sql_door(library)
    var path = _three_row_parquet(test_tmpdir() + "/run_plan_removed.parquet")
    door.register_parquet("gone", path)
    var plan = door.bind("select k from gone")
    assert_equal(len(_rows(door.run(plan))), 3)
    remove(path)
    var r = door.refusal(plan)
    assert_equal(r.step, REFUSED_AT_LOWER)
    assert_true("run_plan_removed.parquet" in r.message, "the refusal does not name the file: " + r.message)
    # The session runs a good plan after the refusal.
    door.register_parquet("after", _three_row_parquet(test_tmpdir() + "/run_plan_after.parquet"))
    assert_equal(len(_rows(door.run(door.bind("select k from after")))), 3)


def test_a_filter_with_a_sort_and_an_aggregate_answer() raises:
    _a_filter_with_a_sort_and_an_aggregate_answer(LIBKOMIRA)


def test_a_from_less_plan_runs_on_its_one_row() raises:
    _a_from_less_plan_runs_on_its_one_row(LIBKOMIRA)


def test_a_decoded_plan_runs() raises:
    _a_decoded_plan_runs(LIBKOMIRA)


def test_run_plan_refusal_names_its_step() raises:
    _run_plan_refusal_names_its_step(LIBKOMIRA)


def test_a_wrong_library_fails_every_check() raises:
    var names = List[String]()
    var checks = List[Check]()
    names.append("a_filter_with_a_sort_and_an_aggregate_answer")
    checks.append(_a_filter_with_a_sort_and_an_aggregate_answer)
    names.append("a_from_less_plan_runs_on_its_one_row")
    checks.append(_a_from_less_plan_runs_on_its_one_row)
    names.append("a_decoded_plan_runs")
    checks.append(_a_decoded_plan_runs)
    names.append("run_plan_refusal_names_its_step")
    checks.append(_run_plan_refusal_names_its_step)
    require_each_fails(names, checks)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
