# How do I read a CSV file?

Read it as a pandas-shaped frame with `komira.read_csv`, and sort the frame and materialize it to see the rows.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The engine infers the column names and types from the start of the file when you read it; the rows are read when the frame runs.
- An empty field reads as NULL (`None` in Python).
- `sep` takes one ASCII character.
- A file without a header line reads with `header=None`: every line is a row and the columns are named `column0`, `column1`, ... as DuckDB names them.
- Gzip, zstd and lz4 compressed CSV files read the same way.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15, works)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19, partial)
- [How do I read a CSV with an odd delimiter, no header or extra lines?](../100-read-csv-odd-delimiter-no-header/page.md) (rank 100, partial)
- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5, works)
