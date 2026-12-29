# How do I read a CSV with an odd delimiter, no header or extra lines?

Name the delimiter, `read_csv('<file>', delim = '|')`, read a file with no header line with `read_csv('<file>', header = false)`, and skip the lines above the header with `read_csv('<file>', skip = n)`.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input files are made in the example itself, each with `COPY (<query of literal rows>) TO '<file>' (FORMAT csv, ...)`, which answers one column, `Count`, with the number of rows it wrote. `DELIMITER` is the character `COPY` writes between the cells, and `HEADER false` writes no header line; a cell that holds the delimiter is quoted (`"Bo, Jr."`).
- A delimiter is one ASCII character: `|`, `;`, a tab, or any other single ASCII character.
- A file with no header line: `read_csv('<file>', header = false)` reads every line as a row, and names the columns `column0`, `column1`, ... as DuckDB does (with eleven or more columns the index is padded to the same width: `column00`, `column01`, ..., `column10`).
- Lines above the header: `read_csv('<file>', skip = n)` skips the first `n` lines, as DuckDB's `skip` does, and the next line holds the column names (or the first record, with `header = false`). A skipped line ends at a line feed, a carriage return plus line feed, or a lone carriage return, and a quote in it does not open a field. A negative `skip` is refused, and a `skip` that leaves no line to read is refused with `CSV_SKIP_PAST_END`.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I run SQL on a CSV or Parquet file (or a DataFrame)?](../37-run-sql-csv-parquet-file/page.md) (rank 37)
- [How do I process a CSV that does not fit in memory?](../28-process-csv-larger-than-memory/page.md) (rank 28)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
