# How do I read a CSV with an odd delimiter, no header or extra lines?

Name the delimiter in the query, `read_csv('<file>', delim = '|')`, and read a file with no header line with `read_csv('<file>', header = false)`. Lines to skip above the header are not read yet.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read in the query, with `read_csv`, where the Python example registers them with `register_csv(..., delimiter="|")`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- A delimiter is one ASCII character: `|`, `;`, a tab, or any other single ASCII character.
- A file with no header line: `read_csv('<file>', header = false)` reads every line as a row, and names the columns `column0`, `column1`, ... as DuckDB does (with eleven or more columns the index is padded to the same width: `column00`, `column01`, ..., `column10`). A quoted cell keeps its delimiter (`"Bo, Jr."`).
- Skipping lines above the header (DuckDB's `skip`) is not read yet: `read_csv` refuses the `skip` option by name rather than ignore it. `probe_skip_lines.ts` beside this page tries it and must fail with the line in `probe_skip_lines.error.txt`. komira-ai/komira#2365 tracks it. The day the probe runs to the end, this page's check goes red, and the page and the catalogue status change with it.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I run SQL on a CSV or Parquet file (or a DataFrame)?](../37-run-sql-csv-parquet-file/page.md) (rank 37)
- [How do I process a CSV that does not fit in memory?](../28-process-csv-larger-than-memory/page.md) (rank 28)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
