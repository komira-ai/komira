# =============================================================================
# sql_run: SQL text bound against its own catalog, its plan run in this process
# =============================================================================
#
# Covers: `sql_run.sql_run`, the test-side helper that binds SQL text against
# the catalog and footers a `SqlEngine` holds and runs the plan on its engine
# context with sdk_exec's `run_plan_with`. Every refusal is asserted by the step
# that refused and the step's own message by exact equality, except where the
# message is the file system's or the footer reader's and names a path.
#
# Each test writes into a directory of its own under test_tmpdir(). The table
# `t` of the Parquet tests is a file of two BIGINT NOT NULL columns, `id` and
# `year`, from the lists a test passes.
#
# What each test proves:
#   * test_an_engine_starts_empty_and_refuses_a_bad_option: a new SqlEngine
#     holds no table and has parsed no statement; worker_count=0 is refused
#     with ENGINE_OPTIONS_INVALID and its text.
#   * test_a_parquet_file_is_registered_and_queried: register_parquet makes a
#     file a table, a query over it answers its rows, and a missing path
#     raises an error naming it and registers nothing.
#   * test_an_iceberg_table_is_registered: register_iceberg_table makes a
#     table of a local StorageBasedCatalog a source with its schema and no
#     rows, records allow_moved_paths, and an unknown table is refused with
#     the catalog's text and registers nothing.
#   * test_a_parse_refusal_carries_its_position: a parser error and a
#     tokenizer error are step `parse` with their messages and the line and
#     column where the text stopped, on line 1 and on line 2.
#   * test_a_bind_refusal_has_no_position: an unknown table is step `bind`
#     with the binder's message and no position.
#   * test_create_table_as_is_refused_at_bind: CREATE TABLE AS is step `bind`
#     with STATEMENT_NOT_A_QUERY's full text.
#   * test_a_copy_to_a_url_is_refused_at_bind_and_writes_nothing: a COPY to an
#     s3:// URL is step `bind` with STORAGE_URL_REFUSED and its text, and the
#     scratch directory stays empty.
#   * test_a_copy_to_parquet_is_written_at_execute: a COPY to a Parquet file
#     answers one BIGINT row `Count` of the rows written and the file reads
#     back as the query's rows.
#   * test_a_copy_to_csv_is_written_in_the_statements_dialect: DELIMITER ';'
#     writes a file whose bytes are exactly the header and rows joined by `;`.
#   * test_a_partitioned_copy_writes_a_hive_directory: PARTITION_BY (year)
#     writes `year=<value>/data_0.parquet` files, answers the row count, and
#     a file reads back its partition's rows.
#   * test_a_partitioned_copy_to_an_existing_target_is_refused_at_bind: a
#     non-empty directory, a file and a missing parent are each refused at
#     `bind` by exact message and the target is left as it was.
#   * test_a_copy_whose_write_fails_is_refused_at_execute: a destination
#     directory that does not exist is STORAGE_NOT_FOUND at `execute` with its
#     exact message and creates nothing.
#   * test_a_cancelled_control_refuses_a_query_and_a_copy_at_execute: a run
#     given a cancelled control is refused at `execute` with the plan door's
#     text, for a query and for a COPY (which then writes no file); a control
#     nobody cancelled counts the run's segments done.
#   * test_run_sql_with_reads_local_files: run_sql_with given LocalOnlyScanFs,
#     alone and under a control, answers the same rows as run_sql.
#   * test_statements_are_counted: a refused statement and an answered one
#     each count one on statements_parsed, and the engine context's own count
#     stays 0.
#   * test_a_file_replaced_between_statements_is_read_as_it_is_then: the next
#     statement reads the file's new footer and rows.

from std.os import listdir, makedirs, remove
from std.os.path import exists
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatchBuilder, SchemaBuilder
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from fs.atomic_write import STORAGE_NOT_FOUND
from iceberg_catalog import StorageBasedCatalog
from parquet_writer.record_batch_writer import write_record_batch_to_parquet_bytes
from pipeline_exec.source_parquet import LocalOnlyScanFs
from runtime_paths import test_tmpdir
from sdk_exec.engine_context import ENGINE_OPTIONS_INVALID
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_write import COPY_COUNT_COLUMN, STORAGE_URL_REFUSED
from sdk_exec.engine_write_partitioned import COPY_TARGET_EXISTS
from sdk_exec.run_control import RunControl
from sql_run.sql_run import (
    STATEMENT_NOT_A_QUERY,
    STEP_BIND,
    STEP_EXECUTE,
    STEP_PARSE,
    SqlEngine,
    SqlOutcome,
    register_iceberg_table,
    register_parquet,
    run_sql,
    run_sql_with,
)

comptime _CANCELLED = (
    "pipeline_exec: the query was cancelled: the caller cancelled the run"
)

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


def _dir(name: String) raises -> String:
    """A directory of its own under the scratch directory, made."""
    var d = test_tmpdir() + "/sql_run_" + name
    makedirs(d, exist_ok=True)
    return d^


def _entries(dir: String) raises -> List[String]:
    var names = listdir(dir)
    sort(names)
    return names^


def _assert_only(dir: String, want: List[String]) raises:
    var got = _entries(dir)
    assert_equal(len(got), len(want), "entries of " + dir)
    for i in range(len(want)):
        assert_equal(got[i], want[i])


def _write_text(path: String, text: String) raises:
    var fh = open(path, "w")
    fh.write(text)
    fh^.close()


def _file_text(path: String) raises -> String:
    var fh = open(path, "r")
    var bytes = fh.read_bytes()
    fh^.close()
    return String(unsafe_from_utf8=Span(bytes))


def _put_table(path: String, ids: List[Int], years: List[Int]) raises:
    """A Parquet file at `path` of two BIGINT NOT NULL columns, `id` and
    `year`, holding the lists."""
    var id_arr = PrimitiveArray[DType.int64].allocate(len(ids))
    var year_arr = PrimitiveArray[DType.int64].allocate(len(ids))
    for i in range(len(ids)):
        id_arr.set(i, Int64(ids[i]))
        year_arr.set(i, Int64(years[i]))
    var sb = SchemaBuilder()
    sb.add_field(Field(String("id"), ArrowType.INT64, False))
    sb.add_field(Field(String("year"), ArrowType.INT64, False))
    var rbb = RecordBatchBuilder()
    rbb.add_column(Column.from_primitive[DType.int64](id_arr^))
    rbb.add_column(Column.from_primitive[DType.int64](year_arr^))
    var bytes = write_record_batch_to_parquet_bytes(rbb.build(sb.build()))
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()


def _table(name: String) raises -> SqlEngine:
    """An engine with table `t` of three rows: id 1, 2, 3 and year 2027, 2028,
    2027; the file is in a directory of its own, `name`."""
    var sql = SqlEngine(_options())
    var path = _dir(name) + "/t.parquet"
    _put_table(path, [1, 2, 3], [2027, 2028, 2027])
    register_parquet(sql, "t", path)
    return sql^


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


def _refused(outcome: SqlOutcome, step: String, reason: String) raises:
    """`outcome` is a refusal at `step` whose reason is `reason`."""
    assert_true(Bool(outcome.refusal), "not refused")
    assert_equal(outcome.refusal.value().step, step)
    assert_equal(outcome.refusal.value().reason, reason)


def _assert_count(outcome: SqlOutcome, rows: Int) raises:
    """`outcome` is a COPY's answer: one row, one BIGINT NOT NULL column
    `Count` holding `rows`."""
    if outcome.refusal:
        ref r = outcome.refusal.value()
        raise Error("refused at " + r.step + ": " + r.reason)
    assert_equal(len(outcome.batches), 1)
    ref batch = outcome.batches[0]
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.num_columns(), 1)
    assert_equal(batch.schema.field_name(0), String(COPY_COUNT_COLUMN))
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.INT64)
    assert_true(not batch.schema.field_nullable(0))
    assert_equal(Int(batch.column_at(0).as_primitive[DType.int64]().get(0)), rows)


def _iceberg_table(name: String) raises -> String:
    """A table directory with metadata of format version 2, three columns (id
    BIGINT, name VARCHAR, amount DOUBLE) and no snapshot; its path."""
    var dir = _dir("ice_" + name)
    makedirs(dir + "/metadata", exist_ok=True)
    _write_text(dir + "/metadata/v1.metadata.json", String(_ICEBERG_METADATA))
    _write_text(dir + "/metadata/version-hint.text", "1")
    return dir^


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


def _registration_error(
    mut sql: SqlEngine, mut catalog: StorageBasedCatalog, table: String
) raises -> String:
    try:
        _register_iceberg(sql, table, catalog, "db", table)
    except e:
        return String(e)
    assert_true(False, "registration of " + table + " was accepted")
    return String("")


def test_an_engine_starts_empty_and_refuses_a_bad_option() raises:
    var sql = SqlEngine()
    assert_equal(sql.statements_parsed, 0)
    assert_false(sql.catalog.has("t"))
    var failure = String("")
    try:
        var refused = SqlEngine(EngineOptions(worker_count=0))
        _ = refused^
    except e:
        failure = String(e)
    assert_equal(
        failure,
        String(ENGINE_OPTIONS_INVALID)
        + ": worker_count must be at least 1, got 0",
    )


def test_a_parquet_file_is_registered_and_queried() raises:
    var sql = _table("registered")
    assert_true(sql.catalog.has("t"))
    _assert_rows(
        _i64_rows(run_sql(sql, "select id, year from t order by id")),
        [[Int64(1), Int64(2027)], [Int64(2), Int64(2028)], [Int64(3), Int64(2027)]],
    )
    var missing = _dir("registered") + "/no_such_file.parquet"
    var failure = String("")
    try:
        register_parquet(sql, "gone", missing)
    except e:
        failure = String(e)
    assert_true(missing in failure, failure)
    assert_false(sql.catalog.has("gone"))


def test_an_iceberg_table_is_registered() raises:
    var dir = _iceberg_table("registered")
    var catalog = StorageBasedCatalog()
    catalog.register("db", "t", dir + "/metadata/v1.metadata.json")
    catalog.register("db", "uri", "file://" + dir + "/metadata/v1.metadata.json")
    var sql = SqlEngine(_options())
    _register_iceberg(sql, "Orders", catalog, "db", "t")
    _register_iceberg(sql, "moved", catalog, "db", "uri", True)
    assert_true(sql.catalog.has("orders"))
    assert_false(
        sql.catalog.table_of("orders").source.binding_ref().params.get_bool(
            String("allow_moved_paths")
        )
    )
    assert_true(
        sql.catalog.table_of("moved").source.binding_ref().params.get_bool(
            String("allow_moved_paths")
        )
    )
    var out = run_sql(sql, "select * from ORDERS")
    assert_true(out.ok(), "a registered Iceberg table was refused")
    assert_equal(len(out.batches), 1)
    ref batch = out.batches[0]
    assert_equal(batch.num_rows(), 0)
    assert_equal(batch.schema.num_columns(), 3)
    assert_equal(batch.schema.field_name(0), "id")
    assert_equal(batch.schema.field_name(1), "name")
    assert_equal(batch.schema.field_name(2), "amount")
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.INT64)
    assert_true(batch.schema.field_arrow_type(1) == ArrowType.STRING)
    assert_true(batch.schema.field_arrow_type(2) == ArrowType.FLOAT64)
    assert_equal(
        _registration_error(sql, catalog, "nope"),
        "IcebergCatalogError: no table registered for 'db.nope'"
        " (StorageBasedCatalog)",
    )
    assert_false(sql.catalog.has("nope"))


def test_a_parse_refusal_carries_its_position() raises:
    var sql = SqlEngine(_options())
    var mid = run_sql(sql, "SELECT city, count(*) FROM weather GROUP city")
    _refused(mid, String(STEP_PARSE), "SQL syntax error: expected keyword 'by'")
    assert_true(Bool(mid.refusal.value().position))
    assert_equal(mid.refusal.value().position.value().line, 1)
    assert_equal(mid.refusal.value().position.value().column, 42)
    var second = run_sql(sql, "SELECT city\nFROM weather GROUP city")
    assert_equal(second.refusal.value().step, String(STEP_PARSE))
    assert_equal(second.refusal.value().position.value().line, 2)
    assert_equal(second.refusal.value().position.value().column, 20)
    var lex = run_sql(sql, "SELECT 'abc")
    _refused(
        lex, String(STEP_PARSE), "SQL syntax error: unterminated string literal"
    )
    assert_equal(lex.refusal.value().position.value().line, 1)
    assert_equal(lex.refusal.value().position.value().column, 8)


def test_a_bind_refusal_has_no_position() raises:
    var sql = SqlEngine(_options())
    var out = run_sql(sql, "select * from nowhere")
    _refused(out, String(STEP_BIND), "SQL bind error: unknown table 'nowhere'")
    assert_false(Bool(out.refusal.value().position))


def test_create_table_as_is_refused_at_bind() raises:
    var sql = _table("ctas")
    _refused(
        run_sql(sql, "CREATE TABLE c AS SELECT id FROM t"),
        String(STEP_BIND),
        String(STATEMENT_NOT_A_QUERY)
        + ": CREATE TABLE AS writes into a catalog table, and no catalog is"
        " bound; write COPY (<query>) TO '<file>.parquet' to write a file",
    )
    assert_false(sql.catalog.has("c"))


def test_a_copy_to_a_url_is_refused_at_bind_and_writes_nothing() raises:
    var sql = _table("url")
    var d = _dir("url_out")
    _refused(
        run_sql(sql, "COPY t TO 's3://bucket/out.parquet'"),
        String(STEP_BIND),
        String(STORAGE_URL_REFUSED)
        + ": COPY ... TO 's3://bucket/out.parquet': only a local file path is"
        " written",
    )
    _assert_only(d, List[String]())


def test_a_copy_to_parquet_is_written_at_execute() raises:
    var sql = _table("copy_parquet")
    var d = _dir("copy_parquet_out")
    var f = d + "/out.parquet"
    _assert_count(
        run_sql(sql, "COPY (SELECT id FROM t WHERE id > 1) TO '" + f + "'"), 2
    )
    _assert_only(d, ["out.parquet"])
    register_parquet(sql, "back", f)
    _assert_rows(
        _i64_rows(run_sql(sql, "select id from back order by id")),
        [[Int64(2)], [Int64(3)]],
    )


def test_a_copy_to_csv_is_written_in_the_statements_dialect() raises:
    var sql = _table("copy_csv")
    var d = _dir("copy_csv_out")
    var f = d + "/out.csv"
    _assert_count(
        run_sql(
            sql,
            "COPY (SELECT id, year FROM t ORDER BY id) TO '" + f
            + "' (FORMAT csv, DELIMITER ';')",
        ),
        3,
    )
    assert_equal(_file_text(f), "id;year\n1;2027\n2;2028\n3;2027\n")
    _assert_only(d, ["out.csv"])


def test_a_partitioned_copy_writes_a_hive_directory() raises:
    var sql = _table("partitioned")
    var d = _dir("partitioned_out")
    var out = d + "/tree"
    _assert_count(
        run_sql(
            sql,
            "COPY (SELECT id, year FROM t) TO '" + out
            + "' (FORMAT parquet, PARTITION_BY (year))",
        ),
        3,
    )
    _assert_only(out, ["year=2027", "year=2028"])
    _assert_only(out + "/year=2027", ["data_0.parquet"])
    _assert_only(out + "/year=2028", ["data_0.parquet"])
    register_parquet(sql, "p", out + "/year=2027/data_0.parquet")
    _assert_rows(
        _i64_rows(run_sql(sql, "select id from p order by id")),
        [[Int64(1)], [Int64(3)]],
    )


def test_a_partitioned_copy_to_an_existing_target_is_refused_at_bind() raises:
    var sql = _table("partitioned_refused")
    var d = _dir("partitioned_refused_out")
    var src = "COPY (SELECT id, year FROM t) TO '"
    makedirs(d + "/full", exist_ok=True)
    _write_text(d + "/full/old.txt", "old")
    _write_text(d + "/plain.csv", "old")
    _refused(
        run_sql(sql, src + d + "/full' (FORMAT parquet, PARTITION_BY (year))"),
        String(STEP_BIND),
        String(COPY_TARGET_EXISTS) + ": COPY ... TO '" + d
        + "/full' (PARTITION_BY (year)): the directory is not empty;"
        " OVERWRITE, OVERWRITE_OR_IGNORE and APPEND are not supported",
    )
    assert_equal(_file_text(d + "/full/old.txt"), "old")
    _refused(
        run_sql(sql, src + d + "/plain.csv' (FORMAT parquet, PARTITION_BY (year))"),
        String(STEP_BIND),
        String(COPY_TARGET_EXISTS) + ": COPY ... TO '" + d
        + "/plain.csv' (PARTITION_BY (year)): it is a file, not a directory;"
        " OVERWRITE is not supported",
    )
    assert_equal(_file_text(d + "/plain.csv"), "old")
    _refused(
        run_sql(sql, src + d + "/no/out' (FORMAT parquet, PARTITION_BY (year))"),
        String(STEP_BIND),
        String(STORAGE_NOT_FOUND) + ": COPY ... TO '" + d
        + "/no/out' (PARTITION_BY (year)): the directory '" + d
        + "/no' does not exist",
    )
    assert_false(exists(d + "/no"))
    _assert_only(d, ["full", "plain.csv"])


def test_a_copy_whose_write_fails_is_refused_at_execute() raises:
    var sql = _table("copy_fails")
    var d = _dir("copy_fails_out")
    var missing = d + "/no_such_dir/out.csv"
    _refused(
        run_sql(sql, "COPY t TO '" + missing + "'"),
        String(STEP_EXECUTE),
        String(STORAGE_NOT_FOUND) + ": write '" + missing + "': the directory '"
        + d + "/no_such_dir' does not exist",
    )
    _assert_only(d, List[String]())


def test_a_cancelled_control_refuses_a_query_and_a_copy_at_execute() raises:
    var sql = _table("cancelled")
    var d = _dir("cancelled_out")
    var control = RunControl()
    control.cancel()
    _refused(
        run_sql(sql, "select id from t", control),
        String(STEP_EXECUTE),
        String(_CANCELLED),
    )
    var f = d + "/out.parquet"
    _refused(
        run_sql(sql, "COPY t TO '" + f + "'", control),
        String(STEP_EXECUTE),
        String(_CANCELLED),
    )
    assert_false(exists(f))
    _assert_only(d, List[String]())
    var fresh = RunControl()
    _assert_rows(
        _i64_rows(run_sql(sql, "select id from t order by id", fresh)),
        [[Int64(1)], [Int64(2)], [Int64(3)]],
    )
    var s = fresh.snapshot()
    assert_true(s.total > 0)
    assert_equal(s.done, s.total)


def test_run_sql_with_reads_local_files() raises:
    var sql = _table("with_opener")
    var text = String("select id from t order by id")
    var want: List[List[Int64]] = [[Int64(1)], [Int64(2)], [Int64(3)]]
    _assert_rows(_i64_rows(run_sql_with(sql, text, LocalOnlyScanFs())), want)
    var control = RunControl()
    _assert_rows(
        _i64_rows(run_sql_with(sql, text, LocalOnlyScanFs(), control)), want
    )
    var s = control.snapshot()
    assert_true(s.total > 0)
    assert_equal(s.done, s.total)
    control.cancel()
    _refused(
        run_sql_with(sql, text, LocalOnlyScanFs(), control),
        String(STEP_EXECUTE),
        String(_CANCELLED),
    )


def test_statements_are_counted() raises:
    var sql = _table("counted")
    var refused = run_sql(sql, "selec 1")
    assert_equal(refused.refusal.value().step, String(STEP_PARSE))
    assert_equal(sql.statements_parsed, 1)
    _ = _i64_rows(run_sql(sql, "select id from t"))
    assert_equal(sql.statements_parsed, 2)
    assert_equal(sql.engine.statements_parsed, 0)


def test_a_file_replaced_between_statements_is_read_as_it_is_then() raises:
    var sql = SqlEngine(_options())
    var path = _dir("replaced") + "/t.parquet"
    _put_table(path, [1, 2, 3], [0, 0, 0])
    register_parquet(sql, "t", path)
    _assert_rows(
        _i64_rows(run_sql(sql, "select id from t order by id")),
        [[Int64(1)], [Int64(2)], [Int64(3)]],
    )
    remove(path)
    _put_table(path, [10, 20, 30, 40, 50], [0, 0, 0, 0, 0])
    _assert_rows(
        _i64_rows(run_sql(sql, "select id from t order by id")),
        [[Int64(10)], [Int64(20)], [Int64(30)], [Int64(40)], [Int64(50)]],
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
