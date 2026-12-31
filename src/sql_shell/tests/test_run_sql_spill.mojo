# =============================================================================
# libkomira: a GROUP BY over the memory budget with no spill directory is refused
# =============================================================================
#
# The query is parsed and bound in this process by komira_sql_door's `SqlDoor`;
# libkomira's `komira_plan_stream` runs the plan on a session opened with
# `memory_budget_bytes = BUDGET`. The tests of a spill directory
# (the spilling GROUP BY and its oracle, a query that fits writing nothing, an
# empty `spill_directory`, a spill directory that cannot be made) need the
# spill directory, which the C ABI does not expose; they are in
# test_run_sql_engine_internals.mojo, where `run_sql` is given an
# `EngineContext`.
#
# The table t(k BIGINT, v BIGINT) has ROWS rows; row i has k = i % GROUPS
# (NULL where i % 997 == 3) and v = 3 * i - 50000 (NULL where i % 7 == 2), so
# there are 60,001 groups. It is written to Parquet in row groups of 10,000
# rows, and
#
#   SELECT k, count(*), sum(v), min(v), max(v) FROM t GROUP BY k
#
# runs on a session of one worker. The grouped sink's tables for that many
# groups need far more than BUDGET bytes.
#
# What the test proves:
#   * test_the_same_budget_without_a_spill_directory_is_refused_at_execute:
#     the budget with no spill directory is refused by libkomira at step
#     `execute` by the grouped sink, with MEMORY_BUDGET_EXCEEDED.

from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatchBuilder, SchemaBuilder
from komira_so_door import REFUSED_AT_EXECUTE
from komira_sql_door import SqlDoor
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from runtime_paths import test_tmpdir

comptime GROUPS = 60_000
comptime ROWS = 2 * GROUPS
comptime BUDGET = 8 * 1024 * 1024
comptime QUERY = "select k, count(*), sum(v), min(v), max(v) from t group by k"


def _k_null(i: Int) -> Bool:
    return i % 997 == 3


def _v_null(i: Int) -> Bool:
    return i % 7 == 2


def _v(i: Int) -> Int:
    return 3 * i - 50000


def _table_path(name: String) raises -> String:
    """The table, written to a file of the caller's own."""
    var path = test_tmpdir() + "/sql_spill_" + name + ".parquet"
    var k = PrimitiveArray[DType.int64].allocate_nullable(ROWS)
    var v = PrimitiveArray[DType.int64].allocate_nullable(ROWS)
    for i in range(ROWS):
        k.set(i, Int64(i % GROUPS))
        v.set(i, Int64(_v(i)))
    for i in range(ROWS):
        if _k_null(i):
            k._set_null(i)
        if _v_null(i):
            v._set_null(i)
    var sb = SchemaBuilder()
    sb.add_field(Field("k", ArrowType.INT64, True))
    sb.add_field(Field("v", ArrowType.INT64, True))
    var rb = RecordBatchBuilder()
    rb.add_column(Column.from_primitive[DType.int64](k^))
    rb.add_column(Column.from_primitive[DType.int64](v^))
    var bytes = write_record_batch_to_parquet_bytes(
        rb.build(sb.build()), max_rows_per_rg=10_000
    )
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()
    return path^


def test_the_same_budget_without_a_spill_directory_is_refused_at_execute() raises:
    var door = SqlDoor.open(workers=1, memory_budget_bytes=BUDGET)
    door.register_parquet("t", _table_path("no_dir"))
    var refusal = door.refusal(door.bind(QUERY))
    assert_true(refusal.status != 0, "the query fit the budget without a spill")
    assert_equal(refusal.step, REFUSED_AT_EXECUTE)
    assert_true(
        refusal.message.find("the grouped aggregation sink of segment").or_else(-1) >= 0,
        refusal.message,
    )
    assert_true(refusal.message.find("was denied").or_else(-1) >= 0)
    assert_true(
        refusal.message.startswith("execute: [Processor] MEMORY_BUDGET_EXCEEDED: "),
        refusal.message,
    )


def main() raises:
    var suite = TestSuite()
    suite.test[test_the_same_budget_without_a_spill_directory_is_refused_at_execute]()
    suite^.run()
