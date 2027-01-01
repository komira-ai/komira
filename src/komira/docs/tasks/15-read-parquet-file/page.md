# How do I read a Parquet file?

Start a lazy frame over the file with `scan_parquet("people.parquet")`, then `collect()` it.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- The example writes its own Parquet file first: `scan_csv` over three rows of CSV text, then `sink_parquet`. Cy's empty score is a null in the file, and a null reads back as `NULL`.
- `scan_parquet` reads nothing when it is called. `collect` reads the column names and types from the file's footer, checks every name the frame uses, then reads the rows, so a missing file fails at `collect`. There is no eager `read_parquet`.
- There is no `columns=` argument: choose columns with `select`, as the second table does. `komira.len()` counts the rows; `import komira` keeps Mojo's own `len` beside it.
- `scan_parquet` also takes a `files(...)` source, as the last table does: a local path reads as the path does, and an object-store location (`s3://`, `gs://`, `az://`) is read through a credential (rank 31, not shown in Mojo yet).
- `scan_parquet` also takes a pattern such as `"sales/sales_*.parquet"`, or a folder of `key=value` folders: see rank 19.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- How do I read a CSV file? (rank 1, no Mojo page yet)
- How do I look at the first rows, row count and columns of a dataset? (rank 5, no Mojo page yet)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19, partial)
- How do I read a JSON file and write the records to a database? (rank 22, no Mojo page yet)
