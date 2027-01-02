# How do I read a CSV file?

Name the file in `scan_csv("people.csv")`, which gives a lazy frame, and read it with `collect()`: the column names come from the header line and the types from the rows.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The program builds a polars-shaped `LazyFrame`; the package takes no SQL text.
- Nothing is read until `collect()` runs the frame; each `collect()` reads the file again.
- `print` of the result writes a table: the column names, then each column's type (`i64`, `f64`, `str`), then the rows and their count. An empty field reads as NULL and prints as `NULL`.
- `score` holds `9.5` and `7.0`, so it is a float column, and Mojo writes `7.0` with its `.0`.
- `scan_csv` takes keywords after the path: `separator` is one ASCII character (`separator="\t"` reads a tab-separated file), and `has_header=False` reads a file with no header line, whose columns the engine names.
- Rows come back in no promised order unless the frame sorts them, so each frame that prints rows ends in `sort("id")`.

## Related

- How do I read a Parquet file? (rank 15, no Mojo page yet)
- How do I read many files matching a pattern into one table? (rank 19, no Mojo page yet)
- [How do I read a CSV with an odd delimiter, no header or extra lines?](../100-read-csv-odd-delimiter-no-header/page.md) (rank 100, partial)
- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
