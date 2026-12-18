# How do I read a JSON file into a table?

Read the JSON Lines file (one object per line) with `komira.read_json(path, lines=True)`, with SQL after `Session.register_json`, or with `komira.pl.scan_ndjson`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- komira reads newline-delimited JSON (JSON Lines) with flat values today. The engine infers column names and types from the start of the file; the rows are read when a query runs. A key a record lacks reads as NULL.
- In SQL, `read_json('file.jsonl')`, `read_json_auto(...)`, `read_ndjson(...)` and a bare `FROM 'file.jsonl'` read the same files as `register_json`.
- A file that is one JSON array of records (`[{...}, {...}]`, what pandas `read_json` reads by default) is not read: `read_json` without `lines=True` is refused, and SQL `read_json(..., format='array')` is refused by name. `probe_array_file.py` beside this page tries it and must fail with the line in `probe_array_file.error.txt`. Tracked by komira-ai/komira#2338.
- Records with nested objects or arrays are not read into struct or list columns: schema inference refuses them. `probe_nested_objects.py` tries it and must fail with the line in `probe_nested_objects.error.txt`. Tracked by komira-ai/komira#2338.
- The day a probe runs to the end, this page's check goes red, and the page and the catalogue status change with it.
- `komira.pl` has `scan_ndjson` only; there is no eager `read_ndjson` or `read_json`, so run the lazy frame with `.collect()`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1, works)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15, works)
- How do I flatten nested JSON into columns? (rank 45, gap; no page yet)
- [How do I read a JSON file and write the records to a database?](../22-read-json-file-write-records-database/page.md) (rank 22, partial)
