# komira_sqlite_scan_conformance

Test-only. komira's SQLite table reader (`db_source_sqlite`), held to the
answers of the pinned DuckDB's `sqlite_scanner` extension over one table with a
column for every row of the declared-type table of
[docs/design/database_source.md](../../../../docs/design/database_source.md).
Nothing depends on this package.

```sql
SELECT column_name, column_type
FROM (DESCRIBE SELECT * FROM sqlite_scan('types.db', 't'))
```

## The table

`types.db` is written by `runner/main.mojo` through `db_sqlite`'s
`SqliteDatabase`: the table `t`, with `id` and one column for each declared
type below, and five rows.

| declared types | komira type |
|---|---|
| `INTEGER`, `INT`, `BIGINT`, `TINYINT`, `FLOATING POINT` (it contains `INT`) | int64 |
| `VARCHAR(10)`, `CHARACTER(5)`, `NCHAR(5)`, `CLOB`, `TEXT`, `JSON` (the last is "anything else") | utf8 |
| `BLOB`, and a column with no declared type | binary |
| `REAL`, `FLOAT`, `DOUBLE`, `DOUBLE PRECISION`, `DECIMAL(10,2)`, `NUMERIC` | float64 |
| `DATE` | date32 |
| `DATETIME`, `TIMESTAMP`, `TIME` | timestamp[us] |
| `BOOLEAN` (it holds the integers 0 and 1, as SQLite stores a boolean) | bool |

| row | holds |
|---|---|
| 1 | ordinary values, a 16-byte BLOB, dates, timestamps without a fraction |
| 2 | int64 and double limits, non-ASCII text, timestamps with a fraction |
| 3 | NULL in every column but `id` |
| 4 | the smallest int64, negative numbers, the empty string, a date before 1970 |
| 5 | text holding a TAB, a line feed and double quotes, a fraction of one microsecond |

Every value is one both readers take: a column holds the storage class its
declared type takes, and a column with NUMERIC affinity is never given a
whole-number REAL (SQLite stores it as an INTEGER).

## How it runs

- `:types_writer` is the program; `:types_database` runs it as a build action
  ([`types_database.bzl`](types_database.bzl)), the file it writes the
  sub-target `[types.db]`;
- `:answers` runs [`oracle/cases.sql`](oracle/cases.sql) in the pinned DuckDB
  with `sqlite_scanner` loaded (the `extensions` of `sql_oracle`,
  [tools/build/sql](../../../../tools/build/sql/README.md)) over the staged
  file: `types.tsv` (DuckDB's type of each column), `values.tsv` and
  `blobs.tsv`;
- `tests/test_sqlite_scan_parity.mojo` reads the table through
  `sqlite_table_resolver` (`build_binding`, then `open_scan`) and compares the
  Arrow type of each column with DuckDB's (`BIGINT` int64, `BOOLEAN` bool,
  `VARCHAR` utf8, `BLOB` binary, `DOUBLE` float64, `DATE` date32, `TIMESTAMP`
  timestamp[us]; for `c_boolean`, the type of DuckDB's cast, below) and each
  value with DuckDB's text of it, by value; it also holds the types to
  the table above and the int64 limits, the BOOLEAN column and the NULL row by
  their own text.

DuckDB is the oracle for the values of `c_boolean`, not for its type: its
`sqlite_scanner` gives a column declared `BOOLEAN` no boolean type, while komira
reads it as BOOLEAN, as Spark's SQLite JDBC reader and polars do
([docs/design/database_source.md](../../../../docs/design/database_source.md#sqlite)).
`oracle/cases.sql` reads the column through `CAST(c_boolean AS BOOLEAN)` in
`types` and `values`, so both sides compare BOOLEANs.

The extension is pinned in [third_party/duckdb](../../../../third_party/duckdb/README.md).
