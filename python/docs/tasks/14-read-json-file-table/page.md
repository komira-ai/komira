# How do I read a JSON file into a table?

Read a JSON file with `komira.read_json(path, lines=True)` for one object per line or `komira.read_json(path)` (`lines=False`) for one JSON array of records; a nested object is a struct column.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- komira reads both forms of a JSON file: JSON Lines (one object per line) and one JSON array of records (`[{...}, {...}]`, what pandas `read_json` reads by default). The engine infers column names and types from the start of the file; the rows are read when a query runs. A key a record lacks reads as NULL.
- `read_json(path, lines=False)` reads an array file and refuses a one-object-per-line file by name; `lines=True` reads JSON Lines and refuses an array file by name.
- A record's nested object is a STRUCT column whose fields are the keys seen in any record, in the order first seen; an integer in one record and a float in another is a DOUBLE field. Take its fields out as columns with `df["user"].struct.field("name")`, or in `komira.pl` with `unnest`: [rank 45](../45-flatten-nested-json-columns/page.md).
- Not read, and refused by name: a list (an array value) inside a record, an object nested inside a nested object (only one level is read), an object in one record and a plain value in another, a column whose only objects are empty, and an array whose elements are not objects (an array of arrays). Lists and deeper nesting are tracked by komira-ai/komira#2515.
- `komira.pl` has `scan_ndjson` only (it refuses an array file by name: read that with `komira.read_json`); there is no eager `read_ndjson` or `read_json`, so run the lazy frame with `.collect()`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1, works)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15, works)
- [How do I read a JSON file and write the records to a database?](../22-read-json-file-write-records-database/page.md) (rank 22, partial)
- [How do I flatten nested JSON into columns?](../45-flatten-nested-json-columns/page.md) (rank 45, partial)
