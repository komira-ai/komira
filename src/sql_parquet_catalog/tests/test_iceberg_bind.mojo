# =============================================================================
# Binding `iceberg_scan` with the footer reader over an Iceberg table
# =============================================================================
#
# A table is written under `test_tmpdir()`: a format-version 2 `metadata.json`
# with six columns and no snapshot (so no manifest, and no Avro, is needed),
# with the `version-hint.text` that names the version to read.
#
# What each test proves:
#   * test_a_bind_of_iceberg_scan_reads_the_table_through_the_footers: binding
#     `SELECT id, qty FROM iceberg_scan('<dir>') WHERE id > 1` with
#     `ParquetFooters` gives a plan of the two columns named, and a column the
#     table lacks is refused at bind.
# =============================================================================

from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_true

from parquet_footers.parquet_footers import ParquetFooters
from runtime_paths import test_tmpdir
from sql.sql_binder import bind_statement
from sql.sql_catalog import SqlCatalog
from sql.sql_parser import parse_sql
from sql.sql_token import tokenize

comptime _METADATA: String = (
    '{\n'
    '  "format-version": 2,\n'
    '  "table-uuid": "7d3c2f6e-0000-4000-8000-000000000001",\n'
    '  "location": "file:///warehouse/db/orders",\n'
    '  "last-sequence-number": 0,\n'
    '  "last-updated-ms": 1790000000000,\n'
    '  "last-column-id": 6,\n'
    '  "current-schema-id": 0,\n'
    '  "schemas": [{"type": "struct", "schema-id": 0, "fields": [\n'
    '    {"id": 1, "name": "id", "required": true, "type": "long"},\n'
    '    {"id": 2, "name": "name", "required": false, "type": "string"},\n'
    '    {"id": 3, "name": "amount", "required": false, "type": "double"},\n'
    '    {"id": 4, "name": "active", "required": false, "type": "boolean"},\n'
    '    {"id": 5, "name": "day", "required": false, "type": "date"},\n'
    '    {"id": 6, "name": "qty", "required": false, "type": "int"}]}],\n'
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


def _table(name: String, with_hint: Bool) raises -> String:
    """A table directory `<tmp>/ice_<name>` holding `metadata/v1.metadata.json`
    and, when `with_hint`, `metadata/version-hint.text` naming version 1."""
    var dir = test_tmpdir() + "/ice_" + name
    makedirs(dir + "/metadata", exist_ok=True)
    _put(dir + "/metadata/v1.metadata.json", String(_METADATA))
    if with_hint:
        _put(dir + "/metadata/version-hint.text", "1")
    return dir^


def test_a_bind_of_iceberg_scan_reads_the_table_through_the_footers() raises:
    var dir = _table("bound", True)
    var footers = ParquetFooters()
    var catalog = SqlCatalog()
    var bound = bind_statement(
        parse_sql(
            tokenize("SELECT id, qty FROM iceberg_scan('" + dir + "') WHERE id > 1")
        ),
        catalog,
        footers,
    )
    var plan = bound.take_plan()
    assert_equal(plan.output_schema.num_columns(), 2)
    assert_equal(plan.output_schema.field_name(0), "id")
    assert_equal(plan.output_schema.field_name(1), "qty")
    var refused = False
    try:
        _ = bind_statement(
            parse_sql(
                tokenize("SELECT nope FROM iceberg_scan('" + dir + "')")
            ),
            catalog,
            footers,
        )
    except e:
        refused = True
    assert_true(refused)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
