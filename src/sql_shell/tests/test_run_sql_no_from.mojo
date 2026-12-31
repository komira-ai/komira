# =============================================================================
# libkomira: a literal in a UNION ALL, and a literal over a Parquet table
# =============================================================================
#
# Covers: a UNION ALL of literals (SELECT 1 AS n UNION ALL SELECT 2) binds to
# one INT32 column `n`, as DuckDB types it; SELECT 1 FROM a Parquet table is
# five INT32 ones, run by the published libkomira.
#
# The SQL is bound in this process (komira_sql_door's `SqlDoor`), and the plan
# of the Parquet query is encoded and run by libkomira (`komira_plan_stream`).
# The cases whose SELECTs have no FROM or scan an in-memory batch are in
# test_run_sql_codec_refused.mojo, which runs them through run_sql: a scan of
# memory is refused when the plan is decoded. A FROM-less SELECT reads the
# binder's one-row relation, a `range(0, 1)` series binding the plan carries;
# test_shell runs FROM-less SELECTs through libkomira.
#
# What each test proves:
#   * test_union_all_of_literals_still_binds: `SELECT 1 AS n UNION ALL
#     SELECT 2` binds to one INT32 column `n`, DuckDB's INTEGER. Catches the
#     branches' literals taking INT64.
#   * test_a_literal_over_a_parquet_table: `SELECT 1 AS one FROM t` over a
#     five-row Parquet file is five INT32 ones.

from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import (
    Field,
    RecordBatch,
    RecordBatchBuilder,
    Schema,
    SchemaBuilder,
)
from komira_sql_door import SqlDoor, only_batch
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from runtime_paths import test_tmpdir


def _new_door() raises -> SqlDoor:
    return SqlDoor.open(workers=2)


def _run(mut door: SqlDoor, sql: String) raises -> RecordBatch:
    var out = door.ask(sql)
    if out.refused():
        assert_true(
            False,
            "refused at " + out.step + ": " + out.reason + " -- " + sql,
        )
    assert_equal(out.table.value().num_chunks(), 1)
    return only_batch(out.table.take())


def _i64_schema(name: String) -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field(name, ArrowType.INT64, False))
    return sb.build()


def _i64_batch(name: String, values: List[Int]) raises -> RecordBatch:
    var arr = PrimitiveArray[DType.int64].allocate(len(values))
    for i in range(len(values)):
        arr.set(i, Scalar[DType.int64](values[i]))
    var rbb = RecordBatchBuilder()
    rbb.add_column(Column.from_primitive[DType.int64](arr^))
    return rbb.build(_i64_schema(name))


def test_union_all_of_literals_still_binds() raises:
    var door = _new_door()
    var plan = door.bind("select 1 as n union all select 2")
    assert_equal(plan.output_schema.num_columns(), 1)
    assert_equal(plan.output_schema.field_name(0), "n")
    assert_true(plan.output_schema.field_arrow_type(0) == ArrowType.INT32)


def test_a_literal_over_a_parquet_table() raises:
    var door = _new_door()
    var values: List[Int] = [10, 20, 30, 40, 50]
    var path = test_tmpdir() + "/sql_no_from_literal.parquet"
    var bytes = write_record_batch_to_parquet_bytes(
        _i64_batch("k", values), max_rows_per_rg=2
    )
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()
    door.register_parquet("t", path)
    var batch = _run(door, "select 1 as one from t")
    assert_equal(batch.num_rows(), 5)
    assert_equal(batch.num_columns(), 1)
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.INT32)
    var ones = batch.column_at(0).as_primitive[DType.int32]()
    for r in range(5):
        assert_equal(ones.get(r), Int32(1))


def main() raises:
    var suite = TestSuite()
    suite.test[test_union_all_of_literals_still_binds]()
    suite.test[test_a_literal_over_a_parquet_table]()
    suite^.run()
