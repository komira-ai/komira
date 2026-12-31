# =============================================================================
# run_plan: what only the engine's own binary can show of it
# =============================================================================
#
# Covers: the parts of the plan door (engine_plan) a caller of the published
# libkomira cannot reach. The answers of plans that travel as bytes (operators,
# sources, writes, cancel and progress) are held to libkomira by the
# test_run_plan* files of komira_engine_linked_conformance, which compile no
# engine. Every plan here is authored without the context: bound by
# `plan_from_sql` against a catalog and footers of the test's own
# (`_Authoring`), and run by `run_plan` on a context that holds no table. The
# SQL door's own answers beside the plan door's are held by sql_run's
# test_sql_run_beside_run_plan. Here are: run_plan over a plan authored
# elsewhere and the statements_parsed count; what optimize_for_run and
# lower_for_context make of a plan; a registered directory whose file changes
# schema, which only a context's registered table checks; the registration of
# an Iceberg table on a context; a query with no FROM beside them; the plans
# whose bytes plan_wire refuses (an in-memory source and a NULL literal of
# make_date); a TIME column, which only an in-memory table holds; and a full
# disk, injected through the file system's test seam of this binary.
#
# What each test proves:
#   * test_run_plan_answers_a_plan_authored_elsewhere: a filter with a sort and
#     an aggregate over a three-row Parquet file, bound against another
#     catalog, give their rows on a fresh context and its `statements_parsed`
#     stays 0 after each. Catches a `run_plan` that goes through the SQL door
#     and one that needs the table registered.
#   * test_a_decoded_and_a_refused_plan_parse_nothing: a plan through
#     `plan_to_bytes` and `plan_from_bytes` answers, and over a removed file is
#     refused at `lower`, with `statements_parsed` 0 after each.
#   * test_a_cte_read_twice_is_cut_once: a grouped CTE read by both branches of
#     a UNION ALL lowers (optimize_for_run, lower_for_context) to one
#     aggregation segment. Catches a shared subtree that is aggregated once
#     per reader.
#   * test_a_scalar_subquery_the_optimizer_leaves_is_named: a plan with a scalar
#     subquery that optimize_for_run cannot resolve raises
#     OPTIMIZE_UNRESOLVED_SCALAR, and run_plan answers it.
#   * test_a_replaced_file_of_another_schema_is_refused_at_lower: a registered
#     directory whose file is replaced by one with another schema after the
#     plan is bound is refused at `lower` naming the file.
#   * test_an_iceberg_table_registers_on_the_context_catalog_only: a table
#     registered on a context's catalog is a name in it and not one of the
#     context's checked tables, and a plan bound against it answers its
#     schema with no row on a fresh context.
#   * test_a_from_less_plan_runs_on_its_one_row: SELECT 1 AS n is one
#     INT32 row, 7 / 2 is the DOUBLE 3.5, count(*) is the BIGINT 1 and a false
#     WHERE is no row with the column kept.
#   * test_an_in_memory_scan_of_two_batches_is_read_whole: a scan of a source of
#     batches of 2 and 3 rows answers all five rows; a source of none answers
#     no row with its schema.
#   * test_make_date_of_a_null_literal_is_null: make_date(NULL, 13, 1) is a DATE
#     column of NULLs, its month out of range not refused.
#   * test_a_time_column_is_refused_at_execute: a TIME column to Parquet, CSV
#     and JSON is refused at `execute` by exact message with no file made.
#   * test_a_failed_write_leaves_the_old_file: a full disk gives STORAGE_IO at
#     `execute`, the old CSV file keeps its bytes, no temporary file is left
#     and the next write works.
from std.ffi import external_call
from std.memory import ArcPointer
from std.os import listdir, makedirs, remove
from std.testing import TestSuite, assert_equal, assert_false, assert_true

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
from arrow.write_target import (
    WCOMP_SNAPPY,
    WCOMP_UNCOMPRESSED,
    WFMT_CSV,
    WFMT_JSONL,
    WFMT_PARQUET,
    WriteTarget,
)
from containers.slab import Slab
from fs.atomic_write import STORAGE_IO
from iceberg_catalog import StorageBasedCatalog
from parquet_footers.parquet_footers import ParquetFooters
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from physical_plan.physical_plan import SINK_AGG
from plan_ir.logical_plan import LogicalPlan
from plan_wire import plan_from_bytes, plan_to_bytes
from runtime_paths import test_tmpdir
from scan_source.in_memory_source import InMemorySource
from scan_source.source_variant import SourceVariant
from sdk_exec.engine_catalog import register_parquet
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_execute import run_lowered_plan
from sdk_exec.engine_iceberg import register_iceberg_table
from sdk_exec.engine_lower import lower_for_context
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import (
    OPTIMIZE_UNRESOLVED_SCALAR,
    STEP_EXECUTE,
    STEP_LOWER,
    SqlOutcome,
    optimize_for_run,
    run_plan,
    run_plan_write,
)
from sdk_exec.engine_write import COPY_TYPE_UNSUPPORTED
from sql.sql_catalog import SqlCatalog
from sql.sql_frontend import plan_from_sql
from sql_parquet_catalog.catalog_tables import register_parquet_table

# KOMIRA_FS_INJECT_* in src/fs/_fs_shim.c.
comptime _INJECT_NONE: Int32 = 0
comptime _INJECT_WRITE: Int32 = 2

comptime _ICEBERG_METADATA: String = (
    '{\n'
    '  "format-version": 2,\n'
    '  "table-uuid": "7d3c2f6e-0000-4000-8000-000000000002",\n'
    '  "location": "file:///warehouse/db/orders",\n'
    '  "last-sequence-number": 0,\n'
    '  "last-updated-ms": 1790000000000,\n'
    '  "last-column-id": 3,\n'
    '  "current-schema-id": 0,\n'
    '  "schemas": [{"type": "struct", "schema-id": 0, "fields": [\n'
    '    {"id": 1, "name": "id", "required": true, "type": "long"},\n'
    '    {"id": 2, "name": "name", "required": false, "type": "string"},\n'
    '    {"id": 3, "name": "amount", "required": false, "type": "double"}]}],\n'
    '  "default-spec-id": 0,\n'
    '  "partition-specs": [{"spec-id": 0, "fields": []}],\n'
    '  "last-partition-id": 999,\n'
    '  "default-sort-order-id": 0,\n'
    '  "sort-orders": [{"order-id": 0, "fields": []}],\n'
    '  "properties": {},\n'
    '  "current-snapshot-id": -1,\n'
    '  "snapshots": [],\n'
    '  "snapshot-log": [],\n'
    '  "metadata-log": []\n'
    '}\n'
)


def _options() -> EngineOptions:
    return EngineOptions(worker_count=2)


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


struct _Authoring(Movable):
    """The catalog and footers a plan is bound against, held apart from the
    context that runs it."""

    var catalog: SqlCatalog
    var footers: ParquetFooters

    def __init__(out self):
        self.catalog = SqlCatalog()
        self.footers = ParquetFooters()


def _register_parquet(
    mut authoring: _Authoring, name: String, path: String
) raises:
    register_parquet_table(authoring.catalog, name, path, authoring.footers)


def _plan(mut authoring: _Authoring, sql: String) raises -> LogicalPlan:
    """`sql` bound against the authoring catalog, reading the footers as the
    files are now."""
    authoring.footers = ParquetFooters()
    return plan_from_sql(sql, authoring.catalog, authoring.footers)


def _context_plan(ctx: EngineContext, sql: String) raises -> LogicalPlan:
    """`sql` bound against the catalog and footers of `ctx` itself."""
    return plan_from_sql(sql, ctx.catalog, ctx.footers)


def _i64_rows(outcome: SqlOutcome) raises -> List[List[Int64]]:
    """Every row of `outcome` as its INT64 values; raises on a refusal."""
    if outcome.refusal:
        ref r = outcome.refusal.value()
        raise Error("refused at " + r.step + ": " + r.reason)
    var rows = List[List[Int64]]()
    for b in range(len(outcome.batches)):
        ref batch = outcome.batches[b]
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


def _dir(name: String) raises -> String:
    """A directory of its own under the scratch directory, made."""
    var dir = test_tmpdir() + "/run_plan_" + name
    makedirs(dir, exist_ok=True)
    return dir^


def _write_text(path: String, text: String) raises:
    var fh = open(path, "w")
    fh.write(text)
    fh^.close()


def _i64_schema(name: String) -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field(name, ArrowType.INT64, False))
    return sb.build()


def _i64_batch(name: String, values: List[Int]) raises -> RecordBatch:
    var rbb = RecordBatchBuilder()
    var arr = PrimitiveArray[DType.int64].allocate(len(values))
    for i in range(len(values)):
        arr.set(i, Int64(values[i]))
    rbb.add_column(Column.from_primitive[DType.int64](arr^))
    return rbb.build(_i64_schema(name))


def _answer(mut ctx: EngineContext, var plan: LogicalPlan) raises -> RecordBatch:
    """The one batch `run_plan` answers; raises on a refusal."""
    var out = run_plan(ctx, plan^)
    if out.refusal:
        ref r = out.refusal.value()
        raise Error("refused at " + r.step + ": " + r.reason)
    assert_equal(len(out.batches), 1)
    return out.batches.pop(0)


def _fresh_answer(sql: String) raises -> RecordBatch:
    """`sql` bound on one context and run on a fresh one (no table)."""
    var authoring = _Authoring()
    var plan = _plan(authoring, sql)
    var fresh = EngineContext(_options())
    return _answer(fresh, plan^)


def _ints(ref batch: RecordBatch, col: Int) raises -> List[Int]:
    var r = List[Int]()
    var a = batch.column_at(col).as_primitive[DType.int64]()
    for i in range(batch.num_rows()):
        r.append(Int(a.get(i)))
    return r^


def _expect_ints(got: List[Int], want: List[Int], what: String) raises:
    assert_equal(len(got), len(want), what + ": row count")
    for i in range(len(want)):
        assert_equal(got[i], want[i], what + ": row " + String(i))


def _refused(outcome: SqlOutcome, step: String, reason: String) raises:
    """`outcome` is a refusal at `step` whose reason is `reason`."""
    assert_true(Bool(outcome.refusal), "not refused")
    assert_equal(outcome.refusal.value().step, step)
    assert_equal(outcome.refusal.value().reason, reason)


# ---------------------------------------------------------------------------
# The plan door beside a plan authored elsewhere
# ---------------------------------------------------------------------------


def test_run_plan_answers_a_plan_authored_elsewhere() raises:
    var authoring = _Authoring()
    _register_parquet(
        authoring, "three", _three_row_parquet(test_tmpdir() + "/run_plan_three.parquet")
    )
    var fresh = EngineContext(_options())
    var sorted = _i64_rows(
        run_plan(
            fresh,
            _plan(authoring, "select k from three where k >= 2 order by k desc"),
        )
    )
    assert_equal(len(sorted), 2)
    assert_equal(sorted[0][0], Int64(3))
    assert_equal(sorted[1][0], Int64(2))
    assert_equal(fresh.statements_parsed, 0)
    var agg = _i64_rows(
        run_plan(
            fresh,
            _plan(
                authoring,
                "select count(*) as n, min(k) as lo, max(k) as hi from three",
            ),
        )
    )
    assert_equal(len(agg), 1)
    assert_equal(agg[0][0], Int64(3))
    assert_equal(agg[0][1], Int64(1))
    assert_equal(agg[0][2], Int64(3))
    assert_equal(fresh.statements_parsed, 0)


def test_a_decoded_and_a_refused_plan_parse_nothing() raises:
    var authoring = _Authoring()
    var path = _three_row_parquet(test_tmpdir() + "/run_plan_wire.parquet")
    _register_parquet(authoring, "three", path)
    var sql = String("select k from three where k <> 2 order by k")
    var bytes = plan_to_bytes(_plan(authoring, sql))
    var fresh = EngineContext(_options())
    var by_plan = _i64_rows(run_plan(fresh, plan_from_bytes(bytes.copy())))
    _assert_rows(by_plan, [[Int64(1)], [Int64(3)]])
    assert_equal(fresh.statements_parsed, 0)
    remove(path)
    var refused = run_plan(fresh, plan_from_bytes(bytes^))
    assert_true(not refused.ok(), "a plan over a removed file ran")
    assert_equal(refused.refusal.value().step, String(STEP_LOWER))
    assert_equal(fresh.statements_parsed, 0)
    _register_parquet(authoring, "again", _three_row_parquet(test_tmpdir() + "/run_plan_again.parquet"))
    var again = _i64_rows(run_plan(fresh, _plan(authoring, "select k from again order by k")))
    _assert_rows(again, [[Int64(1)], [Int64(2)], [Int64(3)]])
    assert_equal(fresh.statements_parsed, 0)


# ---------------------------------------------------------------------------
# What the optimizer and the lowering make of a plan
# ---------------------------------------------------------------------------


def test_a_cte_read_twice_is_cut_once() raises:
    var ctx = EngineContext(_options())
    var authoring = _Authoring()
    _register_parquet(authoring, "s", _three_row_parquet(test_tmpdir() + "/run_plan_cte.parquet"))
    var sql = String(
        "with t as (select k, count(*) as n from s group by k)"
        " select k, n from t union all select k, n from t"
    )
    ctx.begin_query()
    var lowered = lower_for_context(optimize_for_run(_plan(authoring, sql)), ctx)
    var aggregations = 0
    for i in range(len(lowered.segments)):
        if lowered.segments[i].sink_kind == SINK_AGG:
            aggregations += 1
    assert_equal(aggregations, 1)
    assert_equal(run_lowered_plan(ctx, lowered^).num_rows(), 6)


def test_a_scalar_subquery_the_optimizer_leaves_is_named() raises:
    var ctx = EngineContext(_options())
    var authoring = _Authoring()
    _register_parquet(authoring, "s", _three_row_parquet(test_tmpdir() + "/run_plan_scalar.parquet"))
    var sql = String("select k from s where k = (select max(k) from s)")
    var failure = String("")
    try:
        _ = optimize_for_run(_plan(authoring, sql))
    except e:
        failure = String(e)
    if failure.byte_length() > 0:
        assert_true(
            String(OPTIMIZE_UNRESOLVED_SCALAR) in failure,
            "optimize_for_run raised: " + failure,
        )
    _assert_rows(_i64_rows(run_plan(ctx, _plan(authoring, sql))), [[Int64(3)]])


# ---------------------------------------------------------------------------
# Registered tables
# ---------------------------------------------------------------------------


def test_a_replaced_file_of_another_schema_is_refused_at_lower() raises:
    var dir = _dir("replaced")
    _ = _three_row_parquet(dir + "/part-0.parquet")
    _ = _three_row_parquet(dir + "/part-1.parquet")
    var ctx = EngineContext(_options())
    register_parquet(ctx, "t", dir)
    var sql = String("select k from t order by k")
    assert_equal(len(_i64_rows(run_plan(ctx, _context_plan(ctx, sql)))), 6)
    # The registered schema no longer fits the file.
    var bound = _context_plan(ctx, sql)
    remove(dir + "/part-1.parquet")
    var sb = SchemaBuilder()
    var rbb = RecordBatchBuilder()
    for name in ["k", "extra"]:
        var arr = PrimitiveArray[DType.int64].allocate(2)
        arr.set(0, Int64(20))
        arr.set(1, Int64(21))
        sb.add_field(Field(String(name), ArrowType.INT64, False))
        rbb.add_column(Column.from_primitive[DType.int64](arr^))
    var bytes = write_record_batch_to_parquet_bytes(rbb.build(sb.build()))
    with open(dir + "/part-1.parquet", "w") as f:
        f.write_bytes(Span(bytes))
    var refused = run_plan(ctx, bound^)
    assert_true(not refused.ok(), "a file of another schema was read")
    ref r = refused.refusal.value()
    assert_equal(r.step, String(STEP_LOWER))
    assert_true("part-1.parquet" in r.reason, r.reason)


def _iceberg_table(name: String) raises -> String:
    """A table directory with metadata of format version 2, three columns (id
    BIGINT, name VARCHAR, amount DOUBLE) and no snapshot; its path."""
    var dir = _dir("ice_" + name)
    makedirs(dir + "/metadata", exist_ok=True)
    _write_text(dir + "/metadata/v1.metadata.json", String(_ICEBERG_METADATA))
    _write_text(dir + "/metadata/version-hint.text", "1")
    return dir^


def test_an_iceberg_table_registers_on_the_context_catalog_only() raises:
    var dir = _iceberg_table("context")
    var catalog = StorageBasedCatalog()
    catalog.register("db", "bare", dir + "/metadata/v1.metadata.json")
    var ctx = EngineContext(_options())
    register_iceberg_table(ctx, "Orders", catalog, "db", "bare")
    assert_true(ctx.catalog.has("orders"))
    assert_equal(len(ctx.tables), 0)
    var fresh = EngineContext(_options())
    var answer = _answer(fresh, _context_plan(ctx, "select id from orders"))
    assert_equal(answer.num_rows(), 0)
    assert_equal(answer.schema.num_columns(), 1)
    assert_equal(answer.schema.field_name(0), "id")
    assert_true(answer.schema.field_arrow_type(0) == ArrowType.INT64)


# ---------------------------------------------------------------------------
# Plans whose bytes plan_wire refuses
# ---------------------------------------------------------------------------


def test_a_from_less_plan_runs_on_its_one_row() raises:
    var one = _fresh_answer("select 1 as n")
    assert_equal(one.num_rows(), 1)
    assert_equal(one.schema.field_name(0), "n")
    assert_true(one.schema.field_arrow_type(0) == ArrowType.INT32)
    assert_equal(one.column_at(0).as_primitive[DType.int32]().get(0), Int32(1))
    var half = _fresh_answer("select 7 / 2 as q")
    assert_true(half.schema.field_arrow_type(0) == ArrowType.FLOAT64)
    assert_equal(half.column_at(0).as_primitive[DType.float64]().get(0), 3.5)
    var count = _fresh_answer("select count(*) as c")
    assert_true(count.schema.field_arrow_type(0) == ArrowType.INT64)
    _expect_ints(_ints(count, 0), [1], "count(*)")
    var none = _fresh_answer("select 1 as n where 1 = 0")
    assert_equal(none.num_rows(), 0)
    assert_equal(none.schema.field_name(0), "n")
    assert_true(none.schema.field_arrow_type(0) == ArrowType.INT32)


def _scan_of(var src: InMemorySource) raises -> LogicalPlan:
    var schema = src.schema()
    return LogicalPlan.scan_from_source(SourceVariant(src^), schema^)


def test_an_in_memory_scan_of_two_batches_is_read_whole() raises:
    var ctx = EngineContext(_options())
    var batches = Slab[RecordBatch]()
    batches.append(_i64_batch("v", [1, 2]))
    batches.append(_i64_batch("v", [30, 40, 50]))
    var two = _answer(
        ctx, _scan_of(InMemorySource.from_record_batches(batches^))
    )
    assert_equal(two.schema.field_name(0), "v")
    _expect_ints(_ints(two, 0), [1, 2, 30, 40, 50], "two batches")
    var empty = _answer(
        ctx,
        _scan_of(
            InMemorySource.from_shared_batches(
                ArcPointer(Slab[RecordBatch]()), _i64_schema("v")
            )
        ),
    )
    assert_equal(empty.num_rows(), 0)
    assert_equal(empty.num_columns(), 1)
    assert_equal(empty.schema.field_name(0), "v")
    assert_true(empty.schema.field_arrow_type(0) == ArrowType.INT64)


def test_make_date_of_a_null_literal_is_null() raises:
    var ctx = EngineContext(_options())
    var authoring = _Authoring()
    _register_parquet(authoring, "s", _three_row_parquet(test_tmpdir() + "/run_plan_make_date.parquet"))
    var answer = _answer(ctx, _plan(authoring, "select make_date(NULL, 13, 1) as n from s"))
    assert_equal(answer.num_rows(), 3)
    assert_true(answer.schema.field_arrow_type(0) == ArrowType.DATE32)
    for i in range(3):
        assert_true(answer.column_at(0).is_null_at(i))


# ---------------------------------------------------------------------------
# Writes
# ---------------------------------------------------------------------------


def _read(path: String) raises -> List[UInt8]:
    var fh = open(path, "r")
    var bytes = fh.read_bytes()
    fh^.close()
    return bytes^


def _count(var outcome: SqlOutcome) raises -> Int:
    if outcome.refusal:
        ref r = outcome.refusal.value()
        raise Error("refused at " + r.step + ": " + r.reason)
    assert_equal(len(outcome.batches), 1)
    ref batch = outcome.batches[0]
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.schema.field_name(0), "Count")
    return Int(batch.column_at(0).as_primitive[DType.int64]().get(0))


def _write(
    mut ctx: EngineContext,
    mut authoring: _Authoring,
    sql: String,
    path: String,
    fmt: UInt8,
    codec: UInt8,
) raises -> SqlOutcome:
    return run_plan_write(
        ctx, _plan(authoring, sql), WriteTarget(path, fmt, codec)
    )


def test_a_time_column_is_refused_at_execute() raises:
    var ctx = EngineContext(_options())
    var authoring = _Authoring()
    var d = _dir("time")
    var tm = PrimitiveArray[DType.int64].allocate(2)
    tm.set(0, 0)
    tm.set(1, 45_045_000_000)
    var sb = SchemaBuilder()
    sb.add_field(Field("tm", ArrowType.TIME64_US, False))
    var rb = RecordBatchBuilder()
    rb.add_column(
        Column.from_primitive_with_arrow_type[DType.int64](tm^, ArrowType.TIME64_US)
    )
    authoring.catalog.add_in_memory("clock", rb.build(sb.build()))
    var pq = d + "/tm.parquet"
    _refused(
        _write(ctx, authoring, "select * from clock", pq, WFMT_PARQUET, WCOMP_SNAPPY),
        String(STEP_EXECUTE),
        String(COPY_TYPE_UNSUPPORTED) + ": COPY ... TO '" + pq
        + "': column 'tm' has type " + String(ArrowType.TIME64_US)
        + ", which is not written to Parquet yet",
    )
    var csv = d + "/tm.csv"
    _refused(
        _write(ctx, authoring, "select * from clock", csv, WFMT_CSV, WCOMP_UNCOMPRESSED),
        String(STEP_EXECUTE),
        String(COPY_TYPE_UNSUPPORTED) + ": COPY ... TO '" + csv
        + "': column 'tm' has type " + String(ArrowType.TIME64_US)
        + ", which is not written to CSV yet",
    )
    var json = d + "/tm.json"
    _refused(
        _write(ctx, authoring, "select * from clock", json, WFMT_JSONL, WCOMP_UNCOMPRESSED),
        String(STEP_EXECUTE),
        String(COPY_TYPE_UNSUPPORTED) + ": COPY ... TO '" + json
        + "': column 'tm' has type " + String(ArrowType.TIME64_US)
        + ", which is not written to JSON yet",
    )
    assert_equal(len(listdir(d)), 0)


def test_a_failed_write_leaves_the_old_file() raises:
    var ctx = EngineContext(_options())
    var authoring = _Authoring()
    _register_parquet(authoring, "t", _three_row_parquet(test_tmpdir() + "/run_plan_full.parquet"))
    var d = _dir("full")
    var f = d + "/out.csv"
    assert_equal(
        _count(_write(ctx, authoring, "select k from t order by k", f, WFMT_CSV, WCOMP_UNCOMPRESSED)), 3
    )
    var next = String("select k + 10 as k from t order by k")
    var plan = _plan(authoring, next)
    external_call["komira_fs_test_inject_write_failure", NoneType](_INJECT_WRITE)
    var out = run_plan_write(ctx, plan^, WriteTarget(f, WFMT_CSV, WCOMP_UNCOMPRESSED))
    external_call["komira_fs_test_inject_write_failure", NoneType](_INJECT_NONE)
    _refused(
        out, String(STEP_EXECUTE),
        String(STORAGE_IO) + ": write '" + f + "': write failed: errno 28 (ENOSPC)",
    )
    assert_equal(String(unsafe_from_utf8=Span(_read(f))), "k\n1\n2\n3\n")
    var left = listdir(d)
    assert_equal(len(left), 1)
    assert_equal(left[0], "out.csv")
    assert_equal(_count(_write(ctx, authoring, next, f, WFMT_CSV, WCOMP_UNCOMPRESSED)), 3)
    assert_equal(String(unsafe_from_utf8=Span(_read(f))), "k\n11\n12\n13\n")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
