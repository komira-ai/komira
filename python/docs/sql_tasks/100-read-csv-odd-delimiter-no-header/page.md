# How do I read a CSV with an odd delimiter, no header or extra lines?

Name the delimiter, `read_csv('<file>', delim = '|')`, and read a file with no header line with `read_csv('<file>', header = false)`. Lines to skip above the header are not read yet.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.

## Notes

- The input files are made in the example itself, each with `COPY (<query of literal rows>) TO '<file>' (FORMAT csv, ...)`, which answers one column, `Count`, with the number of rows it wrote. `DELIMITER` is the character `COPY` writes between the cells, and `HEADER false` writes no header line; a cell that holds the delimiter is quoted (`"Bo, Jr."`).
- A delimiter is one ASCII character: `|`, `;`, a tab, or any other single ASCII character.
- A file with no header line: `read_csv('<file>', header = false)` reads every line as a row, and names the columns `column0`, `column1`, ... as DuckDB does (with eleven or more columns the index is padded to the same width: `column00`, `column01`, ..., `column10`).
- Skipping lines above the header (DuckDB's `skip`) is not read yet: `read_csv` refuses the `skip` option by name rather than ignore it. `probe_skip_lines.sql` beside this page tries it and must fail with the line in `probe_skip_lines.error.txt`. komira-ai/komira#2365 tracks it. The day the probe runs to the end, this page's check goes red, and the page and the catalogue status change with it.
- Every value the example prints is an integer or a string.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I run SQL on a CSV or Parquet file (or a DataFrame)?](../37-run-sql-csv-parquet-file/page.md) (rank 37)
- [How do I process a CSV that does not fit in memory?](../28-process-csv-larger-than-memory/page.md) (rank 28)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
