# How do I read a CSV with an odd delimiter, no header or extra lines?

Name the delimiter, `register_csv(..., delimiter="|")` in SQL or `komira.read_csv(..., sep=";")` on the pandas-shaped frame; read a file with no header line with `register_csv(..., header=False)` or `komira.read_csv(..., header=None)`, and skip lines above the header with `komira.read_csv(..., skiprows=n)`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- A delimiter is one ASCII character: `|`, `;`, a tab, or any other single ASCII character. `read_csv` takes it as `sep=`, `register_csv` as `delimiter=`, and SQL's `read_csv('file', delim = ';')` as `delim`.
- A file with no header line: `register_csv(..., header=False)`, `komira.read_csv(..., header=None)` or SQL's `read_csv('file', header = false)` read every line as a row, and name the columns `column0`, `column1`, ... as DuckDB does (with eleven or more columns the index is padded to the same width: `column00`, `column01`, ..., `column10`). pandas would label them `0`, `1`, `2`; komira follows DuckDB's names, so the same SQL gives the same answer in both.
- Skipping lines above the header: `komira.read_csv(..., skiprows=n)` takes pandas' integer `skiprows` and skips the first `n` lines, as DuckDB's `skip` does. The first line after the skipped lines holds the column names (or the first record, with `header=None`).
- Skipped lines are raw lines, ending at a line feed, a carriage return plus line feed, or a lone carriage return. A quote in a skipped note does not open a field, and a byte-order mark counts as part of line 1.
- A negative skip is refused, as DuckDB refuses it. A skip that leaves no line to read is refused with `CSV_SKIP_PAST_END`, where DuckDB either fails to detect the file's dialect or answers an empty table; komira names the error instead.
- pandas' `skiprows` as a list of row numbers or a callable drops chosen rows, which komira does not build: `komira.read_csv` refuses it with `UnsupportedOperation`. Only a whole number of lines is read.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1, works)
- [How do I run SQL on a CSV or Parquet file (or a DataFrame)?](../37-run-sql-csv-parquet-file/page.md) (rank 37, works)
- [How do I process a CSV that does not fit in memory?](../28-process-csv-larger-than-memory/page.md) (rank 28, partial)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19, partial)
