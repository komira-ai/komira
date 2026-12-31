# =============================================================================
# register_iceberg_table: a table registered on a context's catalog
# =============================================================================
#
# Covers: `register_iceberg_table` over a `StorageBasedCatalog` that knows a
# local table of format version 2 with no snapshot. Every plan here is bound
# against the context's own catalog and footers and run by `run_plan` on a
# context that holds no table.
#
# What the test proves:
#   * test_an_iceberg_table_registers_on_the_context_catalog_only: a table
#     registered on a context's catalog is a name in it and not one of the
#     context's checked tables, and a plan bound against it answers its
#     schema with no row on a fresh context.
from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import RecordBatch
from iceberg_catalog import StorageBasedCatalog
from plan_ir.logical_plan import LogicalPlan
from runtime_paths import test_tmpdir
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import run_plan
from sdk_exec_iceberg.engine_iceberg import register_iceberg_table
from sql.sql_frontend import plan_from_sql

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


def _context_plan(ctx: EngineContext, sql: String) raises -> LogicalPlan:
    """`sql` bound against the catalog and footers of `ctx` itself."""
    return plan_from_sql(sql, ctx.catalog, ctx.footers)


def _dir(name: String) raises -> String:
    """A directory of its own under the scratch directory, made."""
    var dir = test_tmpdir() + "/register_iceberg_" + name
    makedirs(dir, exist_ok=True)
    return dir^


def _write_text(path: String, text: String) raises:
    var fh = open(path, "w")
    fh.write(text)
    fh^.close()


def _answer(mut ctx: EngineContext, var plan: LogicalPlan) raises -> RecordBatch:
    """The one batch `run_plan` answers; raises on a refusal."""
    var out = run_plan(ctx, plan^)
    if out.refusal:
        ref r = out.refusal.value()
        raise Error("refused at " + r.step + ": " + r.reason)
    assert_equal(len(out.batches), 1)
    return out.batches.pop(0)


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


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
