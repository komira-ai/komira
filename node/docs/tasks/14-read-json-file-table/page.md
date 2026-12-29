# How do I read a JSON file into a table?

Write or receive a JSON Lines file (one object per line) and read it as a frame with `scanNdjson("file.jsonl")`; `collect()` runs it.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `scanNdjson` reads nothing until `collect()` runs: the column names and types are those of the file's records, where the Python example reads the file with `read_json` and `scan_ndjson`. A key a record lacks reads as NULL: `col("score").count()` counts the 2 values that are not NULL among the 3 rows, and `len()` counts all 3.
- `filter(col("score").isNull())` keeps the rows with no score, and `select` names the columns to keep.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. An aggregate such as `len()` is a 64-bit integer too.
- Rows come back in no promised order unless the frame sorts them, so every frame that returns more than one row ends in `sort`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- How do I flatten nested JSON into columns? (rank 45)
- How do I read a JSON file and write the records to a database? (rank 22)
