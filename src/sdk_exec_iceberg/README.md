# sdk_exec_iceberg

The registration of an Iceberg table that a catalog resolves, on an
[`sdk_exec`](https://github.com/komira-ai/komira/blob/main/src/sdk_exec/README.md) engine context. After it SQL says `SELECT
... FROM <name>`, and the scan is the one `iceberg_scan('<metadata path>')`
builds, pinned to the snapshot that was current when the table was registered.

It is a library of its own so that `sdk_exec`'s closure holds no catalog client
and no HTTP stack: `iceberg_catalog` brings in `http_client`, `http_core`
(with s2n-tls), `net` and `iceberg`, and nothing else of the engine needs them.
SQL's `iceberg_scan('<path>')` reads a local table through `sdk_exec` alone.

| module | does |
|---|---|
| `engine_iceberg` | `register_iceberg_table(ctx, name, catalog, namespace, table, allow_moved_paths)`: builds the `BlockingRuntime` of the call (so it raises `NestedRuntimeError` on a thread that drives a runtime) and asks an `iceberg_catalog.IcebergCatalog`, on that runtime's reactor, where the table's current `metadata.json` is (a bare local path or a `file:///` URI; any other scheme is `ICEBERG_PATH_UNSUPPORTED`), reads the table's columns and current snapshot from it and registers it as `name` (not in `ctx.tables`, which lists Parquet tables) |

A table of a `StorageBasedCatalog`, which holds the location of each table's
metadata, registered from its metadata file and read by name. This one has no
snapshot yet, so the query answers its column and no row. A table directory
read through SQL's `iceberg_scan` with no `metadata/version-hint.text` is
refused at `bind`:

```mojo module
from std.testing import assert_equal, assert_true
from std.tempfile import mkdtemp
from iceberg_catalog import StorageBasedCatalog
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_sql import run_sql
from sdk_exec_iceberg.engine_iceberg import register_iceberg_table


comptime METADATA: String = (
    '{"format-version": 2, "table-uuid": "7d3c2f6e-0000-4000-8000-000000000002",'
    ' "location": "file:///warehouse/db/orders", "last-sequence-number": 0,'
    ' "last-updated-ms": 1790000000000, "last-column-id": 1, "current-schema-id": 0,'
    ' "schemas": [{"type": "struct", "schema-id": 0, "fields": ['
    '{"id": 1, "name": "id", "required": true, "type": "long"}]}],'
    ' "default-spec-id": 0, "partition-specs": [{"spec-id": 0, "fields": []}],'
    ' "last-partition-id": 999, "default-sort-order-id": 0,'
    ' "sort-orders": [{"order-id": 0, "fields": []}], "properties": {},'
    ' "current-snapshot-id": -1, "snapshots": [], "snapshot-log": [], "metadata-log": []}'
)


def main() raises:
    var dir = mkdtemp(prefix="komira_iceberg_readme_")
    with open(dir + "/v1.metadata.json", "w") as f:
        f.write(METADATA)
    var ctx = EngineContext(EngineOptions(worker_count=1))
    var catalog = StorageBasedCatalog()
    catalog.register("db", "orders", dir + "/v1.metadata.json")
    register_iceberg_table(ctx, "orders", catalog, "db", "orders")
    var outcome = run_sql(ctx, "SELECT id FROM orders WHERE id < 10")
    assert_true(outcome.ok())
    assert_equal(outcome.batches[0].schema.field_name(0), "id")
    assert_equal(outcome.batches[0].num_rows(), 0)

    var unhinted = run_sql(ctx, "SELECT * FROM iceberg_scan('" + dir + "')")
    assert_equal(unhinted.refusal.value().step, "bind")
    assert_true(unhinted.refusal.value().reason.startswith("ICEBERG_TABLE_VERSION_UNKNOWN: "))
```

The metadata location the catalog gives must name the local file system (a
bare path or a `file:` URI); any other scheme is `ICEBERG_PATH_UNSUPPORTED`,
and nothing is registered. A REST catalog sends its requests on the reactor of
the `BlockingRuntime` the call builds, so on a thread that drives a runtime the
call raises `NestedRuntimeError`.

## Tests

The tests are the files of `test_srcs` in [BUCK](https://github.com/komira-ai/komira/blob/main/src/sdk_exec_iceberg/BUCK), each run when the
package is built; each file's header says what it covers.

| Test file | Calls | Cases / assertions |
| --- | --- | --- |
| `test_register_iceberg_on_a_runtime_thread` | `register_iceberg_table` on a thread marked as driving a runtime | 1 / 3 |
| `test_register_iceberg_table` | `register_iceberg_table`, `run_plan` | 1 / 7 |
