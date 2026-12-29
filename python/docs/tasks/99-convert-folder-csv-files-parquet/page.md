# How do I convert a folder of CSV files to Parquet?

Loop over the folder, read each CSV file with `komira.read_csv` and write it with the frame's `to_parquet("<file>.parquet")`: each call writes one Parquet file.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The column names and types come from the CSV file (`read_csv` infers them from the start of the file), and the Parquet file keeps them.
- Each CSV file becomes its own Parquet file. `read_csv` takes one file path, so the loop names each file: to put the files into one Parquet file, see rank 19 below.
- `to_parquet` takes `compression=` (`"snappy"`, the default, `"gzip"`, `"zstd"`, `"lz4"` or None), writes the file whole or not at all, and returns None; the example counts the rows of each new file by reading it back with `agg(n=(<column>, "size"))`.
- Use `sorted(folder.glob("*.csv"))` so the files are converted in a fixed order; the rows of a frame come back in no promised order unless it is sorted.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15, works)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18, works)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19, partial)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27, works)
