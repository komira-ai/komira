# How do I read a JSON file into a table?

Read it with `scan_ndjson("people.jsonl")`, for a file of one object per line or one JSON array of records; `collect()` runs the frame.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `scan_ndjson` reads nothing until `collect()` runs; the column names and types are those of the file's records. A key a record lacks reads as NULL: `count()` counts the 2 scores that are not NULL among the 3 rows, and `komira.len()` counts all 3.
- `scan_ndjson` reads both layouts of a JSON file: JSON Lines (one object per line) and one JSON array of records (`[{...}, {...}]`, what pandas `read_json` reads by default), told apart by the file's first character that is not a space.
- This page shows part of the task: flat records. A record's nested object reads as a struct column, which `print` cannot show yet, and the Mojo package has no struct functions to take a field out. A list inside a record and an object nested deeper than one level are refused by name; those are tracked by komira-ai/komira#2515.
- Rows come in no promised order unless the frame sorts them, so a frame that prints more than one row ends in `sort`.

## Related

- How do I read a CSV file? (rank 1, no Mojo page yet)
- How do I read a Parquet file? (rank 15, no Mojo page yet)
- How do I read a JSON file and write the records to a database? (rank 22, no Mojo page yet)
- How do I flatten nested JSON into columns? (rank 45, no Mojo page yet)
