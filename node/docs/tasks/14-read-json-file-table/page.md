# How do I read a JSON file into a table?

Write or receive a JSON Lines file (one object per line) and read it as a table with `read_json('file.jsonl')` in the query.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The JSON Lines file is read in the query, with `read_json('people.jsonl')`, where the Python example registers it with `register_json`. The engine infers column names and types from the start of the file; the rows are read when a query runs. A key a record lacks reads as NULL: `count(score)` counts the 2 values that are not NULL among the 3 rows. A bare `FROM 'people.jsonl'` reads the same file, and `read_json_auto` and `read_ndjson` are other spellings of the table function.
- The package's `registerCsv` and `registerNdjson` reject with `UnsupportedOperation` today, so the file is read by name in the SQL text.
- A file that is one JSON array of records (`[{...}, {...}]`) is not read: `read_json(..., format='array')` is refused by name. `probe_array_file.ts` beside this page tries it and must fail with the line in `probe_array_file.error.txt`. Tracked by komira-ai/komira#2338.
- Records with nested objects or arrays are not read into struct or list columns: schema inference refuses them. `probe_nested_objects.ts` tries it and must fail with the line in `probe_nested_objects.error.txt`. Tracked by komira-ai/komira#2338.
- The day a probe runs to the end, this page's check goes red, and the page and the catalogue status change with it.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- How do I flatten nested JSON into columns? (rank 45)
- How do I read a JSON file and write the records to a database? (rank 22)
