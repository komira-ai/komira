# How do I read a CSV with an odd delimiter, no header or extra lines?

Give `scan_csv` the delimiter as `separator="|"`, and `has_header=False` for a file with no header line. `scan_csv` cannot skip lines above the header yet, so this page is partial.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `separator` is one ASCII character (`"\t"` for tabs); another is refused by name.
- With `has_header=False` every line is a row, and the engine names the columns `column0`, `column1`, ... as DuckDB does. A quoted cell keeps the comma inside it.
- This page shows part of the task: `scan_csv` has no option to skip lines above the header, polars' `skip_rows` (komira-ai/komira#3114). The example writes the file again without its first line, with Mojo's own file functions, and scans the copy.
- Rows come back in no promised order unless the frame sorts them.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19, partial)
- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I convert a folder of CSV files to Parquet?](../99-convert-folder-csv-files-parquet/page.md) (rank 99)
