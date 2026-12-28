# How do I convert a folder of CSV files to Parquet?

Loop over the folder and run `COPY (SELECT * FROM read_csv('<file>')) TO '<file>.parquet' (FORMAT parquet)` for each CSV file; each COPY writes one Parquet file and reports how many rows it wrote.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The column names and types come from the CSV file (`read_csv` infers them from the start of the file), and the Parquet file keeps them.
- Each CSV file becomes its own Parquet file. `read_csv` takes one file path, so the loop names each file: to put the files into one Parquet file, see rank 19 below.
- `COPY ... TO` takes `COMPRESSION` (for example `zstd` or `snappy`) beside `FORMAT parquet`.
- Use `sorted(folder.glob("*.csv"))` so the files are converted in a fixed order; the rows of a query come back in no promised order unless it sorts them.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15, works)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18, works)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19, partial)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27, works)
