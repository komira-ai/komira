# How do I read many files matching a pattern into one table?

For Parquet, put the pattern in the path: `scan_parquet("sales/sales_*.parquet")`; a folder of `key=value` folders reads with the keys as columns. For CSV, list the folder, `scan_csv` each file that matches and stack the frames with `concat`: `scan_csv` does not take a pattern yet, so this page is partial.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- The example writes its own files first: a CSV file and a Parquet file per month in `sales/`, `sales/notes.parquet`, which the pattern does not match, and the same Parquet files in `by_month/month=<month>/`.
- A pattern's `*` matches within a folder, and `{jan,feb,mar}` lists the names it matches. The files read as one frame, so an aggregate runs over all of them; they must have the same columns in the same types.
- `scan_parquet("by_month")` reads a folder of Hive-style `key=value` folders as one frame, with the key as a column after the files' columns.
- `scan_csv` and `scan_ndjson` read one file: a pattern in their path is komira-ai/komira#2385. Today `scan_csv("sales_*.csv")` fails when the frame is collected, opening a file of that literal name, and the message names the absolute path, which differs from run to run; so no probe holds that line, and this page and its catalogue status change when the issue lands.
- So the example lists the folder with `listdir` of `std.os`, keeps the names that start with `sales_` and end with `.csv`, and stacks one `scan_csv` per file with `concat`. `listdir` gives the names in no promised order, and neither does `concat`, so the example sorts the rows.
- A list of paths, and a column holding the name of the file each row came from, are not available.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- How do I read a CSV file? (rank 1, no Mojo page yet)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18)
- [How do I convert a folder of CSV files to Parquet?](../99-convert-folder-csv-files-parquet/page.md) (rank 99)
