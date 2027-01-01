# =============================================================================
# test_run_sql_engine_internals: what the C ABI does not expose, read through
# the engine's own API
# =============================================================================
#
# Covers: the cases of the SQL tests that stay in a test which compiles the
# engine (sdk_exec) because libkomira answers a plan and nothing else of it.
# Each is a case of another test_run_sql_* file, whose own header names it and
# this file; the others of those files run through libkomira. Each reads one of:
# the lowered plan's segments and sinks (the C ABI returns the answer, never
# the plan it lowered), the engine's Iceberg registration and a constant of
# its lowering, a table registered on the engine's catalog (a file replaced
# between queries is read again by the engine's own footers), or a spill
# directory of the engine's options. `run_sql` here is `sql_run`'s: it binds
# the text against the `SqlEngine`'s own catalog and runs the plan with
# sdk_exec's `run_plan_with`; the engine context holds no table. Only
# test_a_file_replaced_between_queries_is_read_again registers its table on
# sdk_exec's own context and runs through sdk_exec's own SQL door
# (`sdk_exec.engine_sql.run_sql`, here `run_on_engine`, and
# `sdk_exec.engine_catalog.register_parquet`, here `register_on_engine`):
# the schema check of a registered table at `lower` it holds is that
# context's, and it goes with that door.
#
# Data of the cte and partition_topn cases is staged under the prefixes
# "cte/" and "partition_topn/" (BUCK's test_data of this file).
#
# What each test proves, and its file of origin:
#   * test_a_cte_read_twice_is_aggregated_once (test_run_sql_cte): the plan
#     run_sql runs (`optimize_for_run`, then `lower_for_context`) for a
#     grouped aggregation read twice holds one aggregation segment whose output
#     both branches read, and running it gives each group twice.
#   * test_a_repeat_that_holds_a_repeat_is_cut_once (test_run_sql_cte): a count
#     over a CTE read twice, itself written twice, is lowered (each repeat
#     found by its hash before folding) with one aggregation segment, and
#     answers the count twice.
#   * test_a_filtered_scan_read_twice_is_scanned_twice_over_one_input
#     (test_run_sql_cte): a CTE of a filtered scan read twice is two scans of
#     the file, each with the filter, and no segment reads another's output to
#     get it.
#   * test_at_most_n_is_cut_as_a_partition_top_n (test_run_sql_partition_topn):
#     the cases fused into a partition top-n lower to a SINK_PARTITION_TOPN
#     segment, and the ones that keep no row do not (they are not fused).
#   * test_at_most_n_equals_the_forms_that_are_not_fused
#     (test_run_sql_partition_topn): rn <= 2 against rn BETWEEN 1 AND 2 and
#     rn IN (1, 2), rn <= 1 against rn = 1, rk <= K against rk BETWEEN 1 AND K,
#     over a VARCHAR key and over one BIGINT partition and order key: the same
#     rows on one and three workers, ROW_NUMBER ordered by a key with ties too
#     (the same tied rows are kept); each fused form is checked to be cut as a
#     partition top-n and each other form not to be.
#   * test_a_table_registered_through_a_storage_based_catalog_is_queried_by_name
#     (test_run_sql_iceberg): a bare metadata path and a `file:///` URI register
#     under two names on the SQL catalog, found without regard to case,
#     answering the schema and no row.
#   * test_registration_options_and_refusals (test_run_sql_iceberg):
#     allow_moved_paths reaches the scan; a table the catalog does not know and
#     a metadata location off the local file system register nothing and are
#     refused by exact message.
#   * test_the_cutters_kind_name_is_the_bindings (test_run_sql_iceberg): the
#     kind name `lowering` spells for an Iceberg scan is the one `iceberg_scan`
#     gives its binding.
#   * test_a_file_replaced_between_queries_is_read_again
#     (test_run_sql_multifile): one file of a registered directory is replaced
#     by one of the same schema (the next query answers the new rows), then by
#     one of another schema (a refusal at step `lower` naming that file).
#   * test_a_group_by_over_the_budget_spills_and_answers_as_without_one
#     (test_run_sql_spill): a GROUP BY of 60,001 groups (two rows each, a NULL
#     key, NULL values) on a context whose memory budget the group tables
#     outgrow and which has a spill directory answers an oracle computed in the
#     test (count, exact sum, min, max, NULL where a group has no value) on one
#     and two workers, as the same query with no budget does; the spill
#     directory exists afterwards and is empty.
#   * test_a_query_that_fits_the_budget_writes_nothing (test_run_sql_spill): an
#     ungrouped count and a GROUP BY of ten groups fit the budget and do not
#     create the spill directory.
#   * test_an_empty_spill_directory_is_refused_when_the_context_is_made
#     (test_run_sql_spill): by its exact message, ENGINE_OPTIONS_INVALID.
#   * test_a_spill_directory_that_cannot_be_made_fails_the_query_at_execute
#     (test_run_sql_spill): a spill directory under a regular file fails the
#     spilling query at step `execute`, and the context runs the next query.
#
# The spill table t(k BIGINT, v BIGINT) has ROWS rows; row i has k = i % GROUPS
# (NULL where i % 997 == 3) and v = 3 * i - 50000 (NULL where i % 7 == 2), so
# there are GROUPS groups of up to two rows (a row whose k is NULL leaves its
# group) and one group of the NULL key: 60,001 groups. It is written to Parquet
# in row groups of 10,000 rows, and
#
#   SELECT k, count(*), sum(v), min(v), max(v) FROM t GROUP BY k
#
# runs on contexts of one and of two workers. The expected groups are computed
# HERE from the row formula, in 128-bit integers, never from the engine. The
# grouped sink's tables for that many groups need far more than BUDGET bytes,
# and the output rows plus one partition of the groups need far less.
#
# The cte and partition_topn cases compare with nothing computed by DuckDB:
# their answers are asserted in place, and the cases of those two files that
# compare with the pinned DuckDB's rows run through libkomira in their own
# files. The multifile test writes small INT64 / STRING Parquet files under
# `test_tmpdir()` (a directory of its own); the Iceberg tests write a format
# version 2 table with three columns and no snapshot, so it holds no file.
# =============================================================================

from std.os import listdir, makedirs
from std.os.path import exists
from std.testing import (
    TestSuite,
    assert_equal,
    assert_false,
    assert_true,
)

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import (
    Field,
    RecordBatch,
    RecordBatchBuilder,
    SchemaBuilder,
)
from arrow.string_array import StringArray
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from iceberg_catalog import StorageBasedCatalog
from iceberg_scan.table_ref import ICEBERG_SCAN_KIND_NAME
from komira_plan_harness import CanonPolicy, compare_canon, render_batch
from lowering.cut_scan import ICEBERG_TABLE_KIND_NAME
from lowering.lowered_plan import LoweredPlan
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from physical_plan.physical_plan import (
    SINK_AGG,
    SINK_PARTITION_TOPN,
    SOURCE_CONCAT,
    SOURCE_CSV,
    SOURCE_SINK_OUTPUT,
)
from runtime_paths import data_path, read_data, test_tmpdir
from scalar_arithmetic.decimal_arith import I128
from sdk_exec.engine_catalog import register_parquet as register_on_engine
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_execute import run_lowered_plan
from sdk_exec.engine_lower import lower_for_context
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import optimize_for_run
from sdk_exec.engine_sql import run_sql as run_on_engine
from sql.sql_binder import bind_statement
from sql.sql_frontend import plan_from_sql, query_plan
from sql.sql_parser import parse_sql
from sql.sql_token import tokenize
from sql_run.sql_run import (
    STEP_EXECUTE,
    STEP_LOWER,
    SqlEngine,
    SqlOutcome,
    register_iceberg_table,
    register_parquet,
    run_sql,
)


# =============================================================================
# Shared helpers
# =============================================================================


def _write_parquet(
    path: String, batch: RecordBatch, rows_per_group: Int
) raises:
    """Write `batch` to the file `path` in row groups of `rows_per_group`."""
    var bytes = write_record_batch_to_parquet_bytes(
        batch, max_rows_per_rg=rows_per_group
    )
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()


def _new_context() raises -> SqlEngine:
    return SqlEngine(EngineOptions(worker_count=2))


def _engine_context() raises -> EngineContext:
    """sdk_exec's own context, whose catalog the replaced-file test registers
    its table on."""
    return EngineContext(EngineOptions(worker_count=2))


def _run(mut ctx: SqlEngine, sql: String) raises -> SqlOutcome:
    return _answered(run_sql(ctx, sql), sql)


def _run(mut ctx: EngineContext, sql: String) raises -> SqlOutcome:
    return _answered(run_on_engine(ctx, sql), sql)


def _answered(var out: SqlOutcome, sql: String) raises -> SqlOutcome:
    """`out`, the answer to `sql`; fails naming the step and reason when it
    was refused."""
    if out.refusal:
        assert_true(
            False,
            "refused at "
            + out.refusal.value().step
            + ": "
            + out.refusal.value().reason
            + " -- "
            + sql,
        )
    return out^


# =============================================================================
# From test_run_sql_cte: the plan run_sql runs
# =============================================================================


def _with_path(query: String) raises -> String:
    """`query` with the quoted fixture name replaced by its staged path."""
    return query.replace(
        "'sales.csv'", "'" + data_path("cte/sales.csv") + "'"
    )


def _lowered(mut ctx: SqlEngine, text: String) raises -> LoweredPlan:
    """The plan `run_sql` runs for `text`: the bound plan through
    `optimize_for_run`, then `lower_for_context`."""
    ctx.engine.begin_query()
    var bound = bind_statement(
        parse_sql(tokenize(_with_path(text))), ctx.catalog, ctx.footers
    )
    var optimized = optimize_for_run(query_plan(bound^))
    return lower_for_context(optimized, ctx.engine)


def _sinks(lp: LoweredPlan, sink_kind: UInt8) -> Int:
    var n = 0
    for i in range(len(lp.segments)):
        if lp.segments[i].sink_kind == sink_kind:
            n += 1
    return n


def _sources(lp: LoweredPlan, source_kind: UInt8) -> Int:
    var n = 0
    for i in range(len(lp.segments)):
        if lp.segments[i].source_kind == source_kind:
            n += 1
    return n


def _reads(lp: LoweredPlan, producer: Int) -> Int:
    """How many times the sources of `lp` name the output of `producer`."""
    var n = 0
    for i in range(len(lp.segments)):
        ref s = lp.segments[i]
        if s.source_kind != SOURCE_SINK_OUTPUT and s.source_kind != SOURCE_CONCAT:
            continue
        for j in range(len(s.source_spec.dep_seg_ids)):
            if s.source_spec.dep_seg_ids[j] == producer:
                n += 1
    return n


def test_a_cte_read_twice_is_aggregated_once() raises:
    var ctx = SqlEngine(EngineOptions(worker_count=2))
    var lp = _lowered(
        ctx,
        "WITH t AS (SELECT region, count(*) AS n FROM read_csv('sales.csv')"
        " GROUP BY region) SELECT region, n FROM t UNION ALL"
        " SELECT region, n FROM t",
    )
    assert_equal(_sinks(lp, SINK_AGG), 1)
    assert_equal(_sources(lp, SOURCE_CSV), 1)
    # One segment's output (the aggregation's, or that of the segment that
    # projects it) is what both branches read.
    var twice = 0
    for i in range(len(lp.segments)):
        if _reads(lp, i) == 2:
            twice += 1
    assert_equal(twice, 1)
    var batch = run_lowered_plan(ctx.engine, lp^)
    # Four regions, each twice.
    assert_equal(batch.num_rows(), 8)


def test_a_repeat_that_holds_a_repeat_is_cut_once() raises:
    var ctx = SqlEngine(EngineOptions(worker_count=2))
    var branch = String(
        "SELECT n FROM (SELECT count(*) AS n FROM (SELECT region FROM d"
        " UNION ALL SELECT region FROM d) u) a"
    )
    var lp = _lowered(
        ctx,
        "WITH d AS (SELECT region FROM read_csv('sales.csv') WHERE qty > 2) "
        + branch
        + " UNION ALL "
        + branch,
    )
    assert_equal(_sinks(lp, SINK_AGG), 1)
    var batch = run_lowered_plan(ctx.engine, lp^)
    # qty > 2 keeps six rows; d twice is twelve, and a is read twice.
    assert_equal(batch.num_rows(), 2)
    var n = batch.column_at(0).as_primitive[DType.int64]()
    assert_equal(Int(n.get(0)), 12)
    assert_equal(Int(n.get(1)), 12)


def test_a_filtered_scan_read_twice_is_scanned_twice_over_one_input() raises:
    var ctx = SqlEngine(EngineOptions(worker_count=2))
    var lp = _lowered(
        ctx,
        "WITH f AS (SELECT id, qty FROM read_csv('sales.csv') WHERE qty > 4)"
        " SELECT id, qty FROM f UNION ALL SELECT id, qty FROM f",
    )
    assert_equal(_sources(lp, SOURCE_CSV), 2)
    assert_equal(_sources(lp, SOURCE_SINK_OUTPUT), 0)
    var batch = run_lowered_plan(ctx.engine, lp^)
    # qty > 4: rows 2, 4, 6 and 8, each twice.
    assert_equal(batch.num_rows(), 8)


# =============================================================================
# From test_run_sql_partition_topn: the cut of `WHERE rn <= N`
# =============================================================================


struct _Case(Copyable, Movable):
    var name: String
    var query: String

    def __init__(out self, var name: String, var query: String):
        self.name = name^
        self.query = query^


def _cases() raises -> List[_Case]:
    """Every `COPY (<query>) TO '<name>.tsv' ...;` line of cases.sql."""
    var out = List[_Case]()
    var text = read_data("partition_topn/cases.sql")
    for line in text.split("\n"):
        var l = String(line)
        if not l.startswith("COPY ("):
            continue
        var to = l.rfind(") TO '").or_else(-1)
        var tsv = l.rfind(".tsv'").or_else(-1)
        assert_true(to > 0 and tsv > to, "a COPY line of cases.sql: " + l)
        out.append(
            _Case(String(l[byte = to + 6 : tsv]), String(l[byte=6:to]))
        )
    return out^


def _query(name: String) raises -> String:
    """The query of case `name`, reading the file the oracle wrote."""
    var cases = _cases()
    for i in range(len(cases)):
        if cases[i].name == name:
            return _local(cases[i].query)
    raise Error("cases.sql holds no case " + name)


def _local(query: String) raises -> String:
    """`query` reading the file the oracle wrote."""
    return query.replace(
        "'top.parquet'", "'" + data_path("partition_topn/top.parquet") + "'"
    )


def _row_number() -> List[String]:
    var out = List[String]()
    out.append("rn_le_2")
    out.append("qualify_rn_le_2")
    out.append("rn_lt_3_kept")
    out.append("rn_one_int_key")
    out.append("rn_no_partition")
    out.append("rn_k_past_every_group")
    return out^


def _ordered() -> List[String]:
    var out = List[String]()
    out.append("rn_over_where_ordered")
    return out^


def _rank() -> List[String]:
    var out = List[String]()
    out.append("rank_le_2_ties")
    out.append("rank_ties_one_int_key")
    out.append("rank_lt_3_null_partition")
    out.append("rank_null_order_keys_last")
    return out^


def _no_row() -> List[String]:
    var out = List[String]()
    out.append("rn_le_0")
    out.append("rank_lt_1")
    return out^


def _cuts_a_partition_top_n(query: String) raises -> Bool:
    """True when the plan `run_sql` runs for `query` holds a
    SINK_PARTITION_TOPN segment."""
    var ctx = SqlEngine(EngineOptions(worker_count=1))
    ctx.engine.begin_query()
    var plan = plan_from_sql(query, ctx.catalog, ctx.footers)
    var lowered = lower_for_context(optimize_for_run(plan^), ctx.engine)
    for i in range(len(lowered.segments)):
        if lowered.segments[i].sink_kind == SINK_PARTITION_TOPN:
            return True
    return False


def test_at_most_n_is_cut_as_a_partition_top_n() raises:
    var fused = _row_number()
    fused.extend(_ordered())
    fused.extend(_rank())
    for i in range(len(fused)):
        assert_true(
            _cuts_a_partition_top_n(_query(fused[i])),
            fused[i] + " is cut as a partition top-n",
        )
    var none = _no_row()
    for i in range(len(none)):
        assert_false(
            _cuts_a_partition_top_n(_query(none[i])),
            none[i] + " is not fused",
        )


def _ranked(fn_order: String, keep: String) -> String:
    """`SELECT id, g, o` of the rows of top.parquet whose `fn_order` window
    column `w` passes `keep`."""
    return (
        "SELECT id, g, o FROM (SELECT id, g, o, "
        + fn_order
        + " AS w FROM read_parquet('top.parquet')) ranked WHERE "
        + keep
    )


def _same_rows(fused: String, unfused: String) raises:
    """`fused`, cut as a partition top-n, and `unfused`, which is not, give
    the same rows on one and on three workers."""
    assert_true(_cuts_a_partition_top_n(_local(fused)), fused + " is fused")
    assert_false(
        _cuts_a_partition_top_n(_local(unfused)), unfused + " is not fused"
    )
    for workers in range(1, 4, 2):
        var label = fused + " against " + unfused + " on " + String(workers)
        var ctx = SqlEngine(EngineOptions(worker_count=workers))
        var a = run_sql(ctx, _local(fused))
        var b = run_sql(ctx, _local(unfused))
        assert_false(Bool(a.refusal), label + ": the fused form runs")
        assert_false(Bool(b.refusal), label + ": the unfused form runs")
        var report = compare_canon(
            render_batch(b.batches[0], CanonPolicy.unordered()),
            render_batch(a.batches[0], CanonPolicy.unordered()),
        )
        assert_true(report.ok(), label + ": " + String(report))


def test_at_most_n_equals_the_forms_that_are_not_fused() raises:
    # Ordered by a key with ties: which tied rows are kept is the engine's
    # choice, and both forms make the same one.
    var rn_tied = String("row_number() OVER (PARTITION BY g ORDER BY o DESC)")
    _same_rows(_ranked(rn_tied, "w <= 2"), _ranked(rn_tied, "w BETWEEN 1 AND 2"))
    _same_rows(_ranked(rn_tied, "w <= 2"), _ranked(rn_tied, "w IN (1, 2)"))
    _same_rows(_ranked(rn_tied, "w <= 1"), _ranked(rn_tied, "w = 1"))
    # One BIGINT partition key and one BIGINT order key with 30 ties a value.
    var rn_int = String("row_number() OVER (PARTITION BY q ORDER BY k)")
    _same_rows(_ranked(rn_int, "w < 4"), _ranked(rn_int, "w BETWEEN 1 AND 3"))
    var rn_two = String("row_number() OVER (PARTITION BY q ORDER BY k, id DESC)")
    _same_rows(_ranked(rn_two, "w <= 3"), _ranked(rn_two, "w IN (1, 2, 3)"))
    var rk = String("rank() OVER (PARTITION BY g ORDER BY o DESC)")
    _same_rows(_ranked(rk, "w <= 2"), _ranked(rk, "w BETWEEN 1 AND 2"))
    var rk_int = String("rank() OVER (PARTITION BY q ORDER BY k)")
    _same_rows(_ranked(rk_int, "w <= 31"), _ranked(rk_int, "w BETWEEN 1 AND 31"))


# =============================================================================
# From test_run_sql_iceberg: registration on the engine's catalog
# =============================================================================


comptime _METADATA: String = (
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

def _put(path: String, text: String) raises:
    var fh = open(path, "w")
    fh.write(text)
    fh^.close()


def _table(name: String, with_hint: Bool = True) raises -> String:
    """A table directory `<tmp>/ice_<name>`; its path."""
    var dir = test_tmpdir() + "/ice_" + name
    makedirs(dir + "/metadata", exist_ok=True)
    _put(dir + "/metadata/v1.metadata.json", String(_METADATA))
    if with_hint:
        _put(dir + "/metadata/version-hint.text", "1")
    return dir^


def _rows(ref out: SqlOutcome) -> Int:
    var n = 0
    for b in range(len(out.batches)):
        n += out.batches[b].num_rows()
    return n


def _count(mut ctx: SqlEngine, sql: String) raises -> Int:
    var out = _run(ctx, sql)
    assert_equal(len(out.batches), 1, sql)
    assert_equal(out.batches[0].num_rows(), 1, sql)
    return Int(out.batches[0].column_at(0).as_primitive[DType.int64]().get(0))


comptime _RT = BlockingRuntime[NoopSink]


def _register_iceberg(
    mut sql: SqlEngine,
    name: String,
    mut catalog: StorageBasedCatalog,
    namespace: String,
    table: String,
    allow_moved_paths: Bool = False,
) raises:
    """`register_iceberg_table` on the reactor of a runtime of the call."""
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    register_iceberg_table[_RT, StorageBasedCatalog](
        sql, name, catalog, reactor, namespace, table, allow_moved_paths
    )


def test_a_table_registered_through_a_storage_based_catalog_is_queried_by_name() raises:
    var dir = _table("registered")
    var catalog = StorageBasedCatalog()
    catalog.register("db", "bare", dir + "/metadata/v1.metadata.json")
    catalog.register("db", "uri", "file://" + dir + "/metadata/v1.metadata.json")
    var ctx = _new_context()
    _register_iceberg(ctx, "Orders", catalog, "db", "bare")
    _register_iceberg(ctx, "orders_uri", catalog, "db", "uri")
    assert_true(ctx.catalog.has("orders"))
    assert_true(ctx.catalog.has("ORDERS_URI"))
    assert_equal(len(ctx.engine.tables), 0)
    var full = _run(ctx, "SELECT * FROM orders")
    assert_equal(_rows(full), 0)
    assert_equal(full.batches[0].schema.num_columns(), 3)
    assert_equal(full.batches[0].schema.field_name(1), "name")
    assert_equal(_count(ctx, "SELECT count(*) FROM ORDERS WHERE id = 1"), 0)
    assert_equal(_count(ctx, "SELECT count(*) FROM orders_uri"), 0)


def test_registration_options_and_refusals() raises:
    var dir = _table("registration")
    var catalog = StorageBasedCatalog()
    catalog.register("db", "t", dir + "/metadata/v1.metadata.json")
    catalog.register("db", "remote", "s3://bucket/db/remote/metadata/v1.metadata.json")
    var ctx = _new_context()
    _register_iceberg(ctx, "plain", catalog, "db", "t")
    _register_iceberg(ctx, "moved", catalog, "db", "t", True)
    assert_false(
        ctx.catalog.table_of("plain").source.binding_ref().params.get_bool(
            String("allow_moved_paths")
        )
    )
    assert_true(
        ctx.catalog.table_of("moved").source.binding_ref().params.get_bool(
            String("allow_moved_paths")
        )
    )
    var unknown = String("")
    try:
        _register_iceberg(ctx, "nope", catalog, "db", "nope")
    except e:
        unknown = String(e)
    assert_equal(
        unknown,
        "IcebergCatalogError: no table registered for 'db.nope'"
        " (StorageBasedCatalog)",
    )
    assert_false(ctx.catalog.has("nope"))
    var remote = String("")
    try:
        _register_iceberg(ctx, "remote", catalog, "db", "remote")
    except e:
        remote = String(e)
    assert_equal(
        remote,
        "ICEBERG_PATH_UNSUPPORTED: 's3://bucket/db/remote/metadata/v1.metadata.json'"
        " has the scheme 's3'; only local files (a bare path or a file: URI)"
        " are read",
    )
    assert_false(ctx.catalog.has("remote"))
    catalog.register("db", "host", "file://example/db/host/v1.metadata.json")
    var host = String("")
    try:
        _register_iceberg(ctx, "host", catalog, "db", "host")
    except e:
        host = String(e)
    assert_equal(
        host,
        "ICEBERG_PATH_UNSUPPORTED: 'file://example/db/host/v1.metadata.json'"
        " names a host; only local files are read",
    )
    assert_false(ctx.catalog.has("host"))


def test_the_cutters_kind_name_is_the_bindings() raises:
    assert_equal(String(ICEBERG_TABLE_KIND_NAME), String(ICEBERG_SCAN_KIND_NAME))


# =============================================================================
# From test_run_sql_multifile: a file replaced between queries
# =============================================================================


def _s_of(id: Int) -> String:
    """The string column's value of row `id`."""
    return String("s") + String(id % 3)


def _batch(first: Int, n: Int, extra: Bool) raises -> RecordBatch:
    """Rows id = first .. first + n - 1 with s = _s_of(id), and, when `extra`,
    a third column."""
    var ids = PrimitiveArray[DType.int64].allocate(n)
    var strs = List[String]()
    for i in range(n):
        ids.set(i, Int64(first + i))
        strs.append(_s_of(first + i))
    var sb = SchemaBuilder()
    var rb = RecordBatchBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    rb.add_column(Column.from_primitive[DType.int64](ids^))
    sb.add_field(Field("s", ArrowType.STRING, False))
    rb.add_column(Column.from_string(StringArray.from_strings(strs)))
    if extra:
        var more = PrimitiveArray[DType.int64].allocate(n)
        for i in range(n):
            more.set(i, Int64(0))
        sb.add_field(Field("extra", ArrowType.INT64, False))
        rb.add_column(Column.from_primitive[DType.int64](more^))
    return rb.build(sb.build())


def _write(dir: String, name: String, first: Int, n: Int, extra: Bool = False) raises:
    """Write `dir/name` (creating `dir`) with `n` rows from id `first`."""
    makedirs(dir, exist_ok=True)
    _write_parquet(dir + "/" + name, _batch(first, n, extra), 3)


def _ints(ref out: SqlOutcome, col: Int) raises -> List[Int]:
    var r = List[Int]()
    for b in range(len(out.batches)):
        ref batch = out.batches[b]
        var a = batch.column_at(col).as_primitive[DType.int64]()
        for i in range(batch.num_rows()):
            r.append(Int(a.get(i)))
    return r^


def _expect_ints(got: List[Int], want: List[Int], what: String) raises:
    assert_equal(len(got), len(want), what + ": row count")
    for i in range(len(want)):
        assert_equal(got[i], want[i], what + ": row " + String(i))


def _range(first: Int, last: Int) -> List[Int]:
    """first, first + 1, .. last."""
    var r = List[Int]()
    for v in range(first, last + 1):
        r.append(v)
    return r^


def _expect_refusal(
    ref out: SqlOutcome, step: String, token: String
) raises:
    assert_false(out.ok(), "expected a refusal")
    assert_equal(out.refusal.value().step, step)
    var reason = out.refusal.value().reason
    assert_true(
        reason.find(token).or_else(-1) >= 0,
        "reason '" + reason + "' does not hold '" + token + "'",
    )
    assert_equal(len(out.batches), 0)


def test_a_file_replaced_between_queries_is_read_again() raises:
    var dir = test_tmpdir() + "/mf_replaced"
    _write(dir, "part-0.parquet", 1, 3)
    _write(dir, "part-1.parquet", 4, 3)
    var ctx = _engine_context()
    register_on_engine(ctx, "t", dir)
    _expect_ints(
        _ints(_run(ctx, "select id from t order by id"), 0),
        _range(1, 6),
        "before",
    )
    # Same schema, other rows: the next query reads the new file.
    _write(dir, "part-1.parquet", 20, 2)
    var after = _range(1, 3)
    after.extend(_range(20, 21))
    _expect_ints(
        _ints(_run(ctx, "select id from t order by id"), 0), after, "after"
    )
    # Another schema: refused at lowering, naming the file.
    _write(dir, "part-1.parquet", 20, 2, extra=True)
    var out = run_on_engine(ctx, "select id from t order by id")
    _expect_refusal(out, String(STEP_LOWER), "part-1.parquet")


# =============================================================================
# From test_run_sql_spill: a GROUP BY over the memory budget
# =============================================================================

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
    _write_parquet(path, rb.build(sb.build()), 10_000)
    return path^


def _context(
    name: String,
    workers: Int,
    budget: Optional[Int],
    spill_dir: Optional[String],
) raises -> SqlEngine:
    var ctx = SqlEngine(
        EngineOptions(
            worker_count=workers,
            memory_budget_bytes=budget,
            spill_directory=spill_dir,
        )
    )
    register_parquet(ctx, "t", _table_path(name))
    return ctx^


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
            self.sums[g] += Scalar[DType.int64](v).cast[DType.int128]()

    def groups(self) -> Int:
        var n = 0
        for g in range(GROUPS + 1):
            if self.rows[g] > 0:
                n += 1
        return n


def _check_groups(ref out: RecordBatch, ref want: _Oracle) raises:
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


def _answer(mut ctx: SqlEngine, sql: String) raises -> RecordBatch:
    var out = run_sql(ctx, sql)
    if out.refusal:
        assert_true(
            False,
            "refused at "
            + out.refusal.value().step
            + ": "
            + out.refusal.value().reason,
        )
    assert_equal(len(out.batches), 1)
    return out.batches.pop(0)


def test_a_group_by_over_the_budget_spills_and_answers_as_without_one() raises:
    var want = _Oracle()
    assert_true(want.rows[GROUPS] > 0, "the table has no NULL key")
    for workers in range(1, 3):
        var unbounded = _context("unbounded", workers, None, None)
        _check_groups(_answer(unbounded, QUERY), want)
        var dir = test_tmpdir() + "/sql_spill_w" + String(workers)
        var spilling = _context("spilling", workers, BUDGET, dir)
        _check_groups(_answer(spilling, QUERY), want)
        assert_true(exists(dir), "the query did not spill")
        assert_equal(len(listdir(dir)), 0, "spill files left behind")


def test_a_query_that_fits_the_budget_writes_nothing() raises:
    var dir = test_tmpdir() + "/sql_spill_unused"
    var ctx = _context("fits", 2, BUDGET, dir)
    var out = _answer(ctx, "select count(*) from t")
    assert_equal(
        Int(out.column_at(0).as_primitive[DType.int64]().get(0)), ROWS
    )
    var few = _answer(ctx, "select k, count(*) from t where k < 10 group by k")
    assert_equal(few.num_rows(), 10)
    assert_false(exists(dir), "a query that fits created the spill directory")


def test_an_empty_spill_directory_is_refused_when_the_context_is_made() raises:
    var said = String("")
    try:
        _ = SqlEngine(EngineOptions(spill_directory=String("")))
    except e:
        said = String(e)
    assert_equal(said, "ENGINE_OPTIONS_INVALID: spill_directory must not be empty")


def test_a_spill_directory_that_cannot_be_made_fails_the_query_at_execute() raises:
    var file = test_tmpdir() + "/sql_spill_a_file"
    var fh = open(file, "w")
    fh.write("not a directory")
    fh^.close()
    var ctx = _context("bad_dir", 1, BUDGET, file + "/spill")
    var out = run_sql(ctx, QUERY)
    assert_true(out.refusal, "a spill under a regular file succeeded")
    assert_equal(out.refusal.value().step, String(STEP_EXECUTE))
    var next = _answer(ctx, "select count(*) from t")
    assert_equal(
        Int(next.column_at(0).as_primitive[DType.int64]().get(0)), ROWS
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
