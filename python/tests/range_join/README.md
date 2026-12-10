# Range joins and between: the committed DuckDB answers

The answers the frame tests `frame_between_duckdb_test` (pandas-shaped `Series.between`, and the range
join it makes with `merge(how="cross")`) and `pl_join_where_duckdb_test` (komira.pl's
`LazyFrame.join_where`) hold komira to. Every answer is the pinned DuckDB's, written by a build action
that runs no komira code; komira computes none of them.

| File | What it holds |
| --- | --- |
| `tables.sql` | the tables: `readings`, `bands`, and `no_readings` and `no_bands`, which have their columns and no rows |
| `write_tables.sql` | the tables as the Parquet files the frame tests read (`//python/tests:range_join_tables`) |
| `cases/<case>.sql` | one case: a SELECT over the tables that means what the frame test's program for `<case>` does |
| `cases/<case>.rows.json` | the committed answer's rows: a JSON array of objects, sorted by every column |
| `cases/<case>.types.json` | the committed answer's columns: name and DuckDB type, in order |
| `answer.sql` | runs `case.sql` and writes `rows.json` and `types.json` |
| `check.sql` | fails the action unless `rows.json` and `types.json` equal the committed files byte for byte |

`//python/tests:range_join/<case>` runs `tables.sql`, `answer.sql` and `check.sql` on one case in the
pinned DuckDB (`//third_party/duckdb:duckdb`, through `sql_oracle`, tools/build/sql). A frame test
reads the checked answers of its cases (`between_` or `join_where_`) and the Parquet tables, so
building it runs every check first, and it fails when a case has an answer but no program, or a
program but no answer.

## Adding a case

Write `cases/<case>.sql`, named `between_<what>` or `join_where_<what>`, regenerate its answer as
below, read the answer, and add the program to the frame test of its prefix.

## Regenerating

With `-c komira_range_join.write=true` each case writes its answer without the check. Build the cases,
then copy each `rows.json` and `types.json` over `cases/<case>.rows.json` and
`cases/<case>.types.json`:

    ./buck2 build -c komira_range_join.write=true //python/tests:range_join/<case> --show-full-output
