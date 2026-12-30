# sql_parquet_catalog

Parquet tables of a SQL catalog, over the one footer cache. It is the SQL side
of `parquet_footers`: the functions here take
`sql`'s `SqlCatalog`, so `parquet_footers`, which libkomira's plan calls read
footers through, depends on no SQL front end.

| function | does |
|---|---|
| `register_parquet_table` | registers a file, a glob or a directory (every `.parquet` file under it) as a table of a `SqlCatalog`, with the files and schema their footers give; nothing is registered when a footer does not read or the files disagree |
| `check_registered_schema`, `check_catalog_table` | refuse, by table, file and column, a registered schema that disagrees with a file of the table: names and order, Arrow type, decimal precision and scale, time zone, and nullability in both directions |
| `add_catalog_scan`, `add_catalog_table_scan` | append the lowering facts of a scan of a catalog table (`parquet_footers.lowering_facts`), every file of the table or the files a scan holds, after checking those files against the table's schema |

Every one of them reads the footers through `parquet_footers.ParquetFooters`,
the reader the binder took, so the footer a statement was bound against is the
footer each check and each fact reads:

```text
from parquet_footers.parquet_footers import ParquetFooters
from sql_parquet_catalog.catalog_tables import add_catalog_scan, register_parquet_table
from lowering.lowered_plan import LoweringInputs
from sql.sql_binder import bind_statement
from sql.sql_catalog import SqlCatalog
from sql.sql_parser import parse_sql
from sql.sql_token import tokenize

def run(path: String) raises:
    var footers = ParquetFooters()
    var catalog = SqlCatalog()
    register_parquet_table(catalog, "t", path, footers)
    var bound = bind_statement(
        parse_sql(tokenize("SELECT sum(x) FROM t WHERE y < 5")), catalog, footers
    )
    var plan = bound.take_plan()
    var inputs = LoweringInputs()
    add_catalog_scan(inputs, catalog, "t", footers)
    # lower(plan, host_profile, inputs): the footer was read once.
```

The facts of a scan are appended only when every check passes. A table the
catalog does not hold is refused by name and adds no scan:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from std.tempfile import mkdtemp
from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema
from lowering.lowered_plan import LoweringInputs
from parquet_footers.parquet_footers import ParquetFooters
from scan_source.parquet_source import ParquetSource
from sql.sql_catalog import SqlCatalog
from sql_parquet_catalog.catalog_tables import add_catalog_table_scan

var footers = ParquetFooters()
var inputs = LoweringInputs()
var absent = mkdtemp(prefix="komira_sql_parquet_catalog_readme_") + "/absent.parquet"
var source = ParquetSource(absent.copy(), Schema.from_fields_1(Field("x", ArrowType.INT64, False)))

var no_table = String()
try:
    add_catalog_table_scan(inputs, SqlCatalog(), "nope", footers, source)
except e:
    no_table = String(e)
assert_equal(no_table, "SQL bind error: unknown table 'nope'")
assert_equal(len(inputs.scans), 0)
```

## Tests

The tests run when the package is built; each file's header says what each
of its tests holds.

- `test_bind_and_lower`: `bind_statement` and `lower` over a real footer for a
  registered table and for `read_parquet(...)`, one read for both, a
  registered schema that disagrees refused by name (count, name, type,
  decimal parameters, nullability, column order), a two-file table checked
  file by file, a file rewritten between bind and lowering refused, and a
  missing or text file named at bind.
- `test_catalog_tables`: a table registered over a directory and over a Hive
  tree, a disagreeing second file refused by name, a scan of some files of a
  table checked and folded over those files only, a registered time zone that
  disagrees, and a table that is not Parquet refused by both scans.
- `test_iceberg_bind`: a bind of `iceberg_scan` reads the table through the
  footers.
