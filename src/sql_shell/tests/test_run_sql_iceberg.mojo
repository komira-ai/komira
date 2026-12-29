# =============================================================================
# libkomira over an Iceberg table with no snapshot: iceberg_scan
# =============================================================================
#
# Covers: the published libkomira (the query bound in this process by
# komira_sql_door's `SqlDoor`, its plan run by `komira_plan_stream`) over an
# Iceberg table written in the test (format version 2, three columns, no
# snapshot): iceberg_scan of a table directory and of its metadata file answers
# the schema and no row, under a projection, a filter, an ORDER BY and
# count(*); allow_moved_paths is accepted; a snapshot the table lacks, a
# directory with no version hint and an s3:// path are named refusals at step
# bind; every other DuckDB option is refused at step parse by its exact
# message; an Iceberg and a Parquet table join in either order.
#
# Each test writes a format-version 2 table under `test_tmpdir()` (a directory
# of its own per test) that has three columns (id BIGINT, name VARCHAR, amount
# DOUBLE) and no snapshot, so it holds no file and needs no manifest. Tables
# with files, deletes and pruning, and the comparison with DuckDB, are
# `komira_iceberg_scan_conformance`'s.
#
# Three cases are not here and stay in test_run_sql_engine_internals, since
# they reach the engine's own API and not SQL text: the registration of an
# Iceberg table over a StorageBasedCatalog by name
# (test_a_table_registered_through_a_storage_based_catalog_is_queried_by_name),
# its options and refusals (test_registration_options_and_refusals), and the
# lowering's kind name for an Iceberg scan (test_the_cutters_kind_name_is_the_bindings,
# an internal constant).
#
# What each test proves:
#   * test_a_table_with_no_snapshot_has_its_schema_and_no_rows: `SELECT *` over
#     `iceberg_scan('<dir>')` answers the three columns in schema order with
#     their types and no row; a projection, a filter on a column, an ORDER BY
#     and `count(*)` answer no row and 0.
#   * test_a_metadata_file_and_allow_moved_paths_are_read: the path of the metadata
#     file (no version hint needed) and `allow_moved_paths = true | false` are
#     accepted and answer the same empty table.
#   * test_a_snapshot_the_table_lacks_is_refused_at_bind: ICEBERG_SNAPSHOT_NOT_FOUND.
#   * test_options_duckdb_has_but_this_engine_lacks_are_refused_at_parse: a
#     refusal at step `parse` with the message that names the option.
#   * test_a_table_without_a_version_hint_is_refused_at_bind: a table directory
#     with no hint is ICEBERG_TABLE_VERSION_UNKNOWN naming the directory.
#   * test_an_s3_path_is_refused_at_bind: ICEBERG_PATH_UNSUPPORTED.
#   * test_an_iceberg_table_and_a_parquet_table_in_one_query: a join of a
#     registered Parquet table with an `iceberg_scan` relation answers 0 rows,
#     each scan with its own facts.
# =============================================================================

from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from komira_sql_door import STEP_BIND, STEP_PARSE, SqlAnswer, SqlDoor
from parquet_writer.record_batch_writer import write_record_batch_to_parquet_bytes
from runtime_paths import test_tmpdir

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

comptime _TAIL: String = (
    " It is REJECTED rather than ignored — an ignored option can change the"
    " result silently."
)


def _new_door() raises -> SqlDoor:
    return SqlDoor.open(workers=2)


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


def _run(mut door: SqlDoor, sql: String) raises -> SqlAnswer:
    var out = door.ask(sql)
    if out.refused():
        assert_true(
            False,
            "refused at " + out.step + ": " + out.reason + " -- " + sql,
        )
    return out^


def _rows(ref out: SqlAnswer) -> Int:
    return out.table.value().num_rows()


def _count(mut door: SqlDoor, sql: String) raises -> Int:
    var out = _run(door, sql)
    assert_equal(out.table.value().num_chunks(), 1, sql)
    assert_equal(out.table.value().num_rows(), 1, sql)
    return Int(out.table.value().value_i64(0, 0))


def _refusal_of(mut door: SqlDoor, sql: String, step: String) raises -> String:
    """The reason `SqlDoor` refuses `sql` at `step`; fails on any other
    outcome."""
    var out = door.ask(sql)
    assert_true(out.refused(), "expected a refusal: " + sql)
    assert_equal(out.step, step, sql)
    assert_false(Bool(out.table))
    return String(out.reason)


def test_a_table_with_no_snapshot_has_its_schema_and_no_rows() raises:
    var dir = _table("schema")
    var door = _new_door()
    var full = _run(door, "SELECT * FROM iceberg_scan('" + dir + "')")
    assert_equal(_rows(full), 0)
    assert_equal(full.table.value().num_chunks(), 1)
    ref schema = full.table.value().schema()
    assert_equal(schema.num_columns(), 3)
    assert_equal(schema.field_name(0), "id")
    assert_equal(schema.field_name(1), "name")
    assert_equal(schema.field_name(2), "amount")
    assert_true(schema.field_arrow_type(0) == ArrowType.INT64)
    assert_true(schema.field_arrow_type(1) == ArrowType.STRING)
    assert_true(schema.field_arrow_type(2) == ArrowType.FLOAT64)
    var cut = _run(
        door,
        "SELECT name, id FROM iceberg_scan('" + dir
        + "') WHERE id > 5 ORDER BY id",
    )
    assert_equal(_rows(cut), 0)
    assert_equal(cut.table.value().schema().num_columns(), 2)
    assert_equal(cut.table.value().schema().field_name(0), "name")
    assert_equal(cut.table.value().schema().field_name(1), "id")
    assert_equal(_count(door, "SELECT count(*) FROM iceberg_scan('" + dir + "')"), 0)
    assert_equal(
        _count(
            door,
            "SELECT count(*) FROM iceberg_scan('" + dir + "') WHERE amount < 1.5",
        ),
        0,
    )


def test_a_metadata_file_and_allow_moved_paths_are_read() raises:
    var dir = _table("options", False)
    var file = dir + "/metadata/v1.metadata.json"
    var door = _new_door()
    assert_equal(
        _count(door, "SELECT count(*) FROM iceberg_scan('" + file + "')"), 0
    )
    assert_equal(
        _count(
            door,
            "SELECT count(*) FROM iceberg_scan('" + file
            + "', allow_moved_paths = true)",
        ),
        0,
    )
    assert_equal(
        _count(
            door,
            "SELECT count(*) FROM iceberg_scan('" + file
            + "', allow_moved_paths = false)",
        ),
        0,
    )


def test_a_snapshot_the_table_lacks_is_refused_at_bind() raises:
    var dir = _table("no_snapshot_42")
    var door = _new_door()
    var reason = _refusal_of(
        door,
        "SELECT * FROM iceberg_scan('" + dir + "', snapshot_from_id = 42)",
        STEP_BIND,
    )
    assert_true(reason.startswith("ICEBERG_SNAPSHOT_NOT_FOUND: "), reason)
    assert_true("42" in reason, reason)


def test_options_duckdb_has_but_this_engine_lacks_are_refused_at_parse() raises:
    var dir = _table("unknown_options")
    var door = _new_door()
    var names: List[String] = [
        "version", "version_name_format", "mode", "metadata_compression_codec",
        "skip_schema_inference", "snapshot_from_timestamp",
    ]
    for i in range(len(names)):
        assert_equal(
            _refusal_of(
                door,
                "SELECT * FROM iceberg_scan('" + dir + "', " + names[i]
                + " = 'x')",
                STEP_PARSE,
            ),
            "SQL not supported: iceberg_scan option '" + names[i]
            + "' is not implemented." + _TAIL,
        )


def test_a_table_without_a_version_hint_is_refused_at_bind() raises:
    var dir = _table("unhinted", False)
    var door = _new_door()
    var reason = _refusal_of(
        door, "SELECT * FROM iceberg_scan('" + dir + "')", STEP_BIND
    )
    assert_true(reason.startswith("ICEBERG_TABLE_VERSION_UNKNOWN: "), reason)
    assert_true(dir in reason, reason)


def test_an_s3_path_is_refused_at_bind() raises:
    var door = _new_door()
    assert_equal(
        _refusal_of(
            door, "SELECT * FROM iceberg_scan('s3://bucket/db/orders')", STEP_BIND
        ),
        "ICEBERG_PATH_UNSUPPORTED: 's3://bucket/db/orders' has the scheme 's3';"
        " only local files (a bare path or a file: URI) are read",
    )


def _ids(first: Int, n: Int) raises -> RecordBatch:
    var ids = PrimitiveArray[DType.int64].allocate(n)
    for i in range(n):
        ids.set(i, Int64(first + i))
    var sb = SchemaBuilder()
    var rb = RecordBatchBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    rb.add_column(Column.from_primitive[DType.int64](ids^))
    return rb.build(sb.build())


def test_an_iceberg_table_and_a_parquet_table_in_one_query() raises:
    var dir = _table("with_parquet")
    var pq_dir = test_tmpdir() + "/ice_with_parquet_files"
    makedirs(pq_dir, exist_ok=True)
    var bytes = write_record_batch_to_parquet_bytes(_ids(1, 5))
    var fh = open(pq_dir + "/p.parquet", "w")
    fh.write_bytes(Span(bytes))
    fh^.close()
    var door = _new_door()
    door.register_parquet("p", pq_dir + "/p.parquet")
    assert_equal(_count(door, "SELECT count(*) FROM p"), 5)
    assert_equal(
        _count(
            door,
            "SELECT count(*) FROM p JOIN iceberg_scan('" + dir
            + "') AS i ON p.id = i.id",
        ),
        0,
    )
    assert_equal(
        _count(
            door,
            "SELECT count(*) FROM iceberg_scan('" + dir
            + "') AS i JOIN p ON p.id = i.id",
        ),
        0,
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
