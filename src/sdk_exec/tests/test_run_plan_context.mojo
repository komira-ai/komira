# =============================================================================
# run_plan over an EngineContext: options, spill, footer cache and phase timers
# =============================================================================
#
# Covers: run_plan (engine_plan) on a context built from EngineOptions
# (engine_context, engine_options), for plans bound from SQL on another
# context. TPC-H Q6 over a lineitem-shaped Parquet file gives the integer
# oracle's DECIMAL(38,4) and leaves every phase timer unregistered and at zero
# in the default build; the footer cache reads the file once per run_plan call
# and reads it again on the next call, X a memory budget of one byte is refused at execute; options below 1 or
# an empty spill directory are ENGINE_OPTIONS_INVALID; contexts are created and
# dropped repeatedly, each run returning the segment pool whole; a GROUP BY of
# 60,001 groups over a memory budget it outgrows spills to the spill directory
# and answers the oracle on one and two workers, is refused at execute with no
# spill directory, and a plan that fits the budget never creates the
# directory; a spill directory that cannot be made fails the spilling plan at
# execute and the context runs the next plan.
#
# Each plan is bound from SQL against a catalog and footer reader this file
# owns (`plan_from_sql`, which is not the SQL door) and run by `run_plan` on a
# context, built with the options under test, that has no table registered. The expected answers are
# computed in this file from the row formulas, never from the engine.
#
# What each test proves:
#   * test_q6_plan_gives_the_exact_decimal_and_no_timer_records: Q6 on four
#     workers gives one DECIMAL(38,4) `revenue` row equal to the integer
#     oracle; afterwards no thread has registered a timer lane and every
#     counter of every phase reads 0. Catches a timer call whose body is not
#     behind the compile-time flag and a timer call that changes the answer.
#   * test_the_footer_is_read_once_per_run_and_again_on_the_next: after one
#     run the context's cache read the file once, a count plan and Q6 on the
#     same context each read it once,.
#   * test_a_file_replaced_between_runs_is_read_again: a plan run after the
#     file was replaced by one of the same schema gives the new answer; a
#     replacement of another schema is refused at step `execute`.
#   * test_a_tiny_memory_budget_is_refused_at_execute: a budget of 1 byte is a
#     refusal at step `execute` reading `[Processor] MEMORY_BUDGET_EXCEEDED: `
#     and "was denied".
#   * test_options_below_one_and_an_empty_spill_directory_are_refused: a worker
#     count of 0, a memory budget of 0 and an empty spill directory each raise
#     ENGINE_OPTIONS_INVALID with the exact message; valid options reach the
#     host profile.
#   * test_contexts_can_be_created_and_dropped_repeatedly: six contexts, each
#     running Q6 three times, then dropped; each ok answer is also a segment
#     pool returned whole (a run that leaves it unreleased is refused).
#   * test_a_group_by_over_the_budget_spills_and_answers_as_without_one: with
#     the budget and a spill directory the plan answers the oracle (every group
#     once, count, exact sum, min, max, NULL where a group has no value, the
#     NULL key's group), as on a context with no budget; the directory exists
#     afterwards and is empty.
#   * test_the_same_budget_without_a_spill_directory_is_refused_at_execute:
#     step `execute`, from the grouped sink, "was denied".
#   * test_a_plan_that_fits_the_budget_writes_nothing: an ungrouped count and a
#     GROUP BY of ten groups do not create the spill directory.
#   * test_a_spill_directory_that_cannot_be_made_fails_the_plan_at_execute: a
#     spill directory under a regular file is a refusal at step `execute`, and
#     the context runs the next plan.

from std.os import listdir
from std.os.path import exists
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import (
    Field,
    RecordBatch,
    RecordBatchBuilder,
    SchemaBuilder,
)
from bench_corpus.catalog import find_query
from parquet_footers.parquet_footers import ParquetFooters
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from phase_timers.phase_timers import (
    FIELD_CALLS,
    PH_COUNT,
    pt_enabled,
    pt_get,
    pt_lane_count,
)
from pipeline_exec.tpch_q6 import (
    LineitemTable,
    Q6_DATE_FROM,
    Q6_DATE_TO,
    lineitem_batch,
    q6_table,
)
from plan_ir.logical_plan import LogicalPlan
from runtime_paths import test_tmpdir
from scalar_arithmetic.decimal_arith import I128
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import (
    STEP_EXECUTE,
    SqlOutcome,
    run_plan,
)
from sql.sql_catalog import SqlCatalog
from sql.sql_frontend import plan_from_sql
from sql_parquet_catalog.catalog_tables import register_parquet_table

comptime GROUPS = 60_000
comptime ROWS = 2 * GROUPS
comptime BUDGET = 8 * 1024 * 1024
comptime GROUP_QUERY = (
    "select k, count(*), sum(v), min(v), max(v) from t group by k"
)


def _w(v: Int) -> I128:
    return Scalar[DType.int64](v).cast[DType.int128]()


def _q6() raises -> String:
    return find_query(String("tpch/q6")).text


struct _Authoring(Movable):
    """The catalog and footer reader the plans of a test are bound against."""

    var catalog: SqlCatalog
    var footers: ParquetFooters

    def __init__(out self):
        self.catalog = SqlCatalog()
        self.footers = ParquetFooters()


def _plan(authoring: _Authoring, sql: String) raises -> LogicalPlan:
    return plan_from_sql(sql, authoring.catalog, authoring.footers)


def _write_bytes(path: String, bytes: List[UInt8]) raises:
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()


def _write_lineitem(name: String, ref t: LineitemTable) raises -> String:
    var path = test_tmpdir() + "/run_plan_context_" + name + ".parquet"
    _write_bytes(
        path,
        write_record_batch_to_parquet_bytes(
            lineitem_batch(t, 0, t.rows()), max_rows_per_rg=100
        ),
    )
    return path^


def _revenue(ref t: LineitemTable) -> Int:
    """Q6 row by row: a NULL discount leaves the row out, a NULL price leaves
    the product NULL, which SUM skips."""
    var sum = 0
    for r in range(t.rows()):
        if t.discount_null[r] or t.price_null[r]:
            continue
        if (
            t.shipdate[r] >= Q6_DATE_FROM
            and t.shipdate[r] < Q6_DATE_TO
            and t.discount[r] >= 5
            and t.discount[r] <= 7
            and t.quantity[r] < 2400
        ):
            sum += t.price[r] * t.discount[r]
    return sum


def _authoring(path: String) raises -> _Authoring:
    var a = _Authoring()
    register_parquet_table(a.catalog, "lineitem", path, a.footers)
    return a^


def _expect_revenue(ref outcome: SqlOutcome, want: Int) raises:
    if outcome.refusal:
        ref r = outcome.refusal.value()
        assert_true(False, "refused at " + r.step + ": " + r.reason)
    assert_equal(len(outcome.batches), 1)
    ref batch = outcome.batches[0]
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.num_columns(), 1)
    assert_equal(batch.schema.field_name(0), "revenue")
    ref col = batch.column_at(0)
    assert_equal(col.decimal_precision(), 38)
    assert_equal(col.decimal_scale(), 4)
    assert_false(col.is_null_at(0))
    assert_true(
        col.as_decimal128().get_i128(0) == _w(want),
        "revenue differs from the integer oracle",
    )


def _count(ref outcome: SqlOutcome) raises -> Int:
    if outcome.refusal:
        ref r = outcome.refusal.value()
        assert_true(False, "refused at " + r.step + ": " + r.reason)
    assert_equal(len(outcome.batches), 1)
    return Int(outcome.batches[0].column_at(0).as_primitive[DType.int64]().get(0))


def test_q6_plan_gives_the_exact_decimal_and_no_timer_records() raises:
    assert_false(pt_enabled())
    var t = q6_table(1500)
    var want = _revenue(t)
    assert_true(want > 0)
    var authoring = _authoring(_write_lineitem("timers", t))
    var ctx = EngineContext(EngineOptions(worker_count=4))
    _expect_revenue(run_plan(ctx, _plan(authoring, _q6())), want)
    assert_equal(ctx.statements_parsed, 0)
    assert_equal(pt_lane_count(), 0)
    for lane in range(4):
        for phase in range(PH_COUNT):
            assert_equal(pt_get(lane, phase, FIELD_CALLS), 0)


def test_the_footer_is_read_once_per_run_and_again_on_the_next() raises:
    var t = q6_table(400)
    var want = _revenue(t)
    var path = _write_lineitem("footer", t)
    var authoring = _authoring(path)
    var ctx = EngineContext(EngineOptions(worker_count=2))
    _expect_revenue(run_plan(ctx, _plan(authoring, _q6())), want)
    assert_equal(ctx.footers.cache().read_count(), 1)
    var counted = run_plan(
        ctx, _plan(authoring, String("select count(*) from lineitem"))
    )
    assert_equal(_count(counted), t.rows())
    assert_equal(ctx.footers.cache().read_count(), 1)
    _expect_revenue(run_plan(ctx, _plan(authoring, _q6())), want)
    assert_equal(ctx.footers.cache().read_count(), 1)


def test_a_file_replaced_between_runs_is_read_again() raises:
    var first = q6_table(300)
    var second = q6_table(150)
    var want_first = _revenue(first)
    var want_second = _revenue(second)
    assert_true(want_first != want_second)
    var path = _write_lineitem("replaced", first)
    var authoring = _authoring(path)
    var before = _plan(authoring, _q6())
    var after = _plan(authoring, _q6())
    var narrow = _plan(authoring, _q6())
    var ctx = EngineContext(EngineOptions(worker_count=2))
    _expect_revenue(run_plan(ctx, before^), want_first)
    _ = _write_lineitem("replaced", second)
    _expect_revenue(run_plan(ctx, after^), want_second)
    assert_equal(ctx.footers.cache().read_count(), 1)
    var key = PrimitiveArray[DType.int64].allocate(second.rows())
    for i in range(second.rows()):
        key.set(i, Int64(i))
    var sb = SchemaBuilder()
    sb.add_field(Field("l_orderkey", ArrowType.INT64, False))
    var rb = RecordBatchBuilder()
    rb.add_column(Column.from_primitive[DType.int64](key^))
    _write_bytes(
        path,
        write_record_batch_to_parquet_bytes(
            rb.build(sb.build()), max_rows_per_rg=100
        ),
    )
    var refused = run_plan(ctx, narrow^)
    assert_false(refused.ok(), "a plan over a file of another schema ran")
    assert_equal(refused.refusal.value().step, String(STEP_EXECUTE))
    assert_true(refused.refusal.value().reason != "", "the refusal is empty")
    assert_equal(len(refused.batches), 0)


def test_a_tiny_memory_budget_is_refused_at_execute() raises:
    var authoring = _authoring(_write_lineitem("budget", q6_table(100)))
    var ctx = EngineContext(
        EngineOptions(worker_count=2, memory_budget_bytes=1)
    )
    var out = run_plan(ctx, _plan(authoring, _q6()))
    assert_false(out.ok(), "Q6 fit a budget of one byte")
    assert_equal(out.refusal.value().step, String(STEP_EXECUTE))
    assert_true(out.refusal.value().reason.find("was denied").or_else(-1) >= 0)
    assert_true(
        out.refusal.value().reason.startswith(
            "[Processor] MEMORY_BUDGET_EXCEEDED: "
        ),
        out.refusal.value().reason,
    )
    assert_equal(len(out.batches), 0)


def test_options_below_one_and_an_empty_spill_directory_are_refused() raises:
    var said = String("")
    try:
        _ = EngineContext(EngineOptions(worker_count=0))
    except e:
        said = String(e)
    assert_equal(
        said, "ENGINE_OPTIONS_INVALID: worker_count must be at least 1, got 0"
    )
    said = String("")
    try:
        _ = EngineContext(EngineOptions(memory_budget_bytes=0))
    except e:
        said = String(e)
    assert_equal(
        said,
        "ENGINE_OPTIONS_INVALID: memory_budget_bytes must be at least 1, got 0",
    )
    said = String("")
    try:
        _ = EngineContext(EngineOptions(spill_directory=String("")))
    except e:
        said = String(e)
    assert_equal(
        said, "ENGINE_OPTIONS_INVALID: spill_directory must not be empty"
    )
    var ctx = EngineContext(
        EngineOptions(worker_count=3, memory_budget_bytes=1 << 30)
    )
    assert_equal(ctx.host_profile.thread_count, 3)
    assert_equal(ctx.host_profile.memory_budget_bytes, 1 << 30)


def test_contexts_can_be_created_and_dropped_repeatedly() raises:
    var t = q6_table(250)
    var want = _revenue(t)
    var authoring = _authoring(_write_lineitem("cycles", t))
    for _ in range(6):
        var ctx = EngineContext(EngineOptions(worker_count=2))
        for _ in range(3):
            _expect_revenue(run_plan(ctx, _plan(authoring, _q6())), want)


# --- spill -------------------------------------------------------------------


def _k_null(i: Int) -> Bool:
    return i % 997 == 3


def _v_null(i: Int) -> Bool:
    return i % 7 == 2


def _v(i: Int) -> Int:
    return 3 * i - 50000


def _table_path(name: String) raises -> String:
    """t(k, v): row i has k = i % GROUPS (NULL where i % 997 == 3) and
    v = 3 * i - 50000 (NULL where i % 7 == 2), in row groups of 10,000."""
    var path = test_tmpdir() + "/run_plan_context_spill_" + name + ".parquet"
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
    _write_bytes(
        path,
        write_record_batch_to_parquet_bytes(
            rb.build(sb.build()), max_rows_per_rg=10_000
        ),
    )
    return path^


def _authoring_t(name: String) raises -> _Authoring:
    var a = _Authoring()
    register_parquet_table(a.catalog, "t", _table_path(name), a.footers)
    return a^


def _spill_context(
    workers: Int, budget: Optional[Int], spill_dir: Optional[String]
) raises -> EngineContext:
    return EngineContext(
        EngineOptions(
            worker_count=workers,
            memory_budget_bytes=budget,
            spill_directory=spill_dir,
        )
    )


struct _Oracle(Movable):
    """Per group (index GROUPS is the NULL key): rows, values, sum, min, max."""

    var rows: List[Int]
    var values: List[Int]
    var sums: List[I128]
    var mins: List[Int]
    var maxs: List[Int]

    def __init__(out self):
        self.rows = List[Int](length=GROUPS + 1, fill=0)
        self.values = List[Int](length=GROUPS + 1, fill=0)
        self.sums = List[I128](length=GROUPS + 1, fill=I128(0))
        self.mins = List[Int](length=GROUPS + 1, fill=0)
        self.maxs = List[Int](length=GROUPS + 1, fill=0)
        for i in range(ROWS):
            var g = GROUPS if _k_null(i) else i % GROUPS
            self.rows[g] += 1
            if _v_null(i):
                continue
            var v = _v(i)
            if self.values[g] == 0:
                self.mins[g] = v
                self.maxs[g] = v
            else:
                self.mins[g] = min(self.mins[g], v)
                self.maxs[g] = max(self.maxs[g], v)
            self.values[g] += 1
            self.sums[g] += _w(v)

    def groups(self) -> Int:
        var n = 0
        for g in range(GROUPS + 1):
            if self.rows[g] > 0:
                n += 1
        return n


def _check(ref out: RecordBatch, ref want: _Oracle) raises:
    assert_equal(out.num_rows(), want.groups(), "number of groups")
    assert_true(out.schema.field_arrow_type(2) == ArrowType.DECIMAL128)
    var seen = List[Bool](length=GROUPS + 1, fill=False)
    var keys = out.column_at(0).as_primitive[DType.int64]()
    var counts = out.column_at(1).as_primitive[DType.int64]()
    var sums = out.column_at(2).as_decimal128()
    var mins = out.column_at(3).as_primitive[DType.int64]()
    var maxs = out.column_at(4).as_primitive[DType.int64]()
    for r in range(out.num_rows()):
        var g = GROUPS
        if not out.column_at(0).is_null_at(r):
            g = Int(keys.get(r))
            assert_true(g >= 0 and g < GROUPS, "unexpected key " + String(g))
        assert_false(seen[g], "group " + String(g) + " twice")
        seen[g] = True
        assert_equal(Int(counts.get(r)), want.rows[g], "count of " + String(g))
        var none = want.values[g] == 0
        for c in range(2, 5):
            assert_equal(out.column_at(c).is_null_at(r), none, "NULL-ness")
        if not none:
            assert_true(sums.get_i128(r) == want.sums[g], "sum of " + String(g))
            assert_equal(Int(mins.get(r)), want.mins[g], "min of " + String(g))
            assert_equal(Int(maxs.get(r)), want.maxs[g], "max of " + String(g))


def _answer(mut ctx: EngineContext, var plan: LogicalPlan) raises -> RecordBatch:
    var out = run_plan(ctx, plan^)
    if out.refusal:
        ref r = out.refusal.value()
        assert_true(False, "refused at " + r.step + ": " + r.reason)
    assert_equal(len(out.batches), 1)
    return out.batches.pop(0)


def test_a_group_by_over_the_budget_spills_and_answers_as_without_one() raises:
    var want = _Oracle()
    assert_true(want.rows[GROUPS] > 0, "the table has no NULL key")
    var authoring = _authoring_t("answers")
    for workers in range(1, 3):
        var unbounded = _spill_context(workers, None, None)
        _check(_answer(unbounded, _plan(authoring, GROUP_QUERY)), want)
        var dir = test_tmpdir() + "/run_plan_context_spill_w" + String(workers)
        var spilling = _spill_context(workers, BUDGET, dir)
        _check(_answer(spilling, _plan(authoring, GROUP_QUERY)), want)
        assert_true(exists(dir), "the plan did not spill")
        assert_equal(len(listdir(dir)), 0, "spill files left behind")


def test_the_same_budget_without_a_spill_directory_is_refused_at_execute() raises:
    var authoring = _authoring_t("no_dir")
    var ctx = _spill_context(1, BUDGET, None)
    var out = run_plan(ctx, _plan(authoring, GROUP_QUERY))
    assert_true(out.refusal, "the plan fit the budget without a spill")
    assert_equal(out.refusal.value().step, String(STEP_EXECUTE))
    assert_true(
        out.refusal.value().reason.find(
            "the grouped aggregation sink of segment"
        ).or_else(-1)
        >= 0,
        out.refusal.value().reason,
    )
    assert_true(out.refusal.value().reason.find("was denied").or_else(-1) >= 0)
    assert_true(
        out.refusal.value().reason.startswith(
            "[Processor] MEMORY_BUDGET_EXCEEDED: "
        ),
        out.refusal.value().reason,
    )


def test_a_plan_that_fits_the_budget_writes_nothing() raises:
    var authoring = _authoring_t("fits")
    var dir = test_tmpdir() + "/run_plan_context_spill_unused"
    var ctx = _spill_context(2, BUDGET, dir)
    var total = run_plan(ctx, _plan(authoring, String("select count(*) from t")))
    assert_equal(_count(total), ROWS)
    var few = _answer(
        ctx,
        _plan(
            authoring,
            String("select k, count(*) from t where k < 10 group by k"),
        ),
    )
    assert_equal(few.num_rows(), 10)
    assert_false(exists(dir), "a plan that fits created the spill directory")


def test_a_spill_directory_that_cannot_be_made_fails_the_plan_at_execute() raises:
    var authoring = _authoring_t("bad_dir")
    var file = test_tmpdir() + "/run_plan_context_spill_a_file"
    var fh = open(file, "w")
    fh.write("not a directory")
    fh^.close()
    var ctx = _spill_context(1, BUDGET, file + "/spill")
    var out = run_plan(ctx, _plan(authoring, GROUP_QUERY))
    assert_true(out.refusal, "a spill under a regular file succeeded")
    assert_equal(out.refusal.value().step, String(STEP_EXECUTE))
    var next = run_plan(ctx, _plan(authoring, String("select count(*) from t")))
    assert_equal(_count(next), ROWS)


def main() raises:
    var suite = TestSuite()
    suite.test[test_q6_plan_gives_the_exact_decimal_and_no_timer_records]()
    suite.test[test_the_footer_is_read_once_per_run_and_again_on_the_next]()
    suite.test[test_a_file_replaced_between_runs_is_read_again]()
    suite.test[test_a_tiny_memory_budget_is_refused_at_execute]()
    suite.test[test_options_below_one_and_an_empty_spill_directory_are_refused]()
    suite.test[test_contexts_can_be_created_and_dropped_repeatedly]()
    suite.test[test_a_group_by_over_the_budget_spills_and_answers_as_without_one]()
    suite.test[test_the_same_budget_without_a_spill_directory_is_refused_at_execute]()
    suite.test[test_a_plan_that_fits_the_budget_writes_nothing]()
    suite.test[test_a_spill_directory_that_cannot_be_made_fails_the_plan_at_execute]()
    suite^.run()
