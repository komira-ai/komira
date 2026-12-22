# komira_frame_dates_conformance

The answers the date and timestamp verbs of a DataFrame frame are held to:
cases, each one SELECT in DuckDB SQL over the tables of `tables.sql`, with the
answer the pinned DuckDB
([third_party/duckdb](../../../../third_party/duckdb/README.md)) gives
committed beside it. The SELECT of a case is what the verb of the frame must
give (a pandas or a polars expression named in the case's first line), not a
query komira runs. Each case is run again by the pinned DuckDB as a
`sql_oracle` build action
([tools/build/sql](../../../../tools/build/sql/README.md)), and the action
fails unless its answer equals the committed one byte for byte. Test-only
data: SQL and TSV, and nothing komira builds is an input.

```sh
./buck2 build //src/tests/conformance/komira_frame_dates_conformance:cases
./buck2 build //src/tests/conformance/komira_frame_dates_conformance:cases/pl_epoch
./buck2 build //src/tests/conformance/komira_frame_dates_conformance:tables
```

## Layout

| path | what it holds |
| --- | --- |
| `tables.sql` | the input tables `dates`, `texts`, `bad`, `empty` and `empty_texts` |
| `sql/write_parquet.sql` | writes each table as Parquet; `:tables[<table>.parquet]` |
| `cases/<case>.sql` | one SELECT ending in `ORDER BY k` |
| `cases/<case>.tsv` | its committed answer, as DuckDB's CSV writer writes it (TAB, a header line); `:answers/<case>.tsv` |
| `sql/answer.sql`, `sql/check.sql` | the case runner and the byte-for-byte comparison |

## Regenerating

Write every answer with the pinned DuckDB and copy it over the committed one:

```sh
./buck2 build -c komira_frame_dates_conformance.write=true //src/tests/conformance/komira_frame_dates_conformance:cases
```

Each `answer.tsv` is then the output of `:cases/<case>`; copy it to
`cases/<case>.tsv`, build again without the switch, and review the diff.
