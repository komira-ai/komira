# How do I read a JSON file into a table?

Read a JSON Lines file (one object per line) as a table with `read_json('file.jsonl')` in the `FROM` clause, then query it like any other table.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.jsonl' (FORMAT json)` writes JSON Lines, one object per line, and answers one column, `Count`, with the number of rows it wrote (3).
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as `null` in the file. A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value, and SQL cannot write a record that lacks a key.
- komira reads newline-delimited JSON (JSON Lines), one object per line. The engine infers column names and types from the start of the file; the rows are read when a query runs. A `null`, or a key a record lacks, reads as NULL: `count(score)` counts the 2 values that are not NULL among the 3 rows.
- `read_json('file')`, `read_json_auto('file')` and `read_ndjson('file')` are all table functions of the `FROM` clause, and a bare `FROM 'file.jsonl'` reads the same file. `read_json` reads one file: a pattern naming several files is not read.
- A file that is one JSON array of records (`[{...}, {...}]`) is read too: `read_json('file', format='auto')` (the default) reads a file whose first non-blank character is `[` as an array and any other as JSON Lines; `format='array'` on a JSON Lines file and `format='newline_delimited'` on an array file are refused.
- A record's nested object is a STRUCT column whose fields are the keys seen in any record, in the order first seen. Select a field with `s.field`, or every field with `unnest(s)`.
- Not read, and refused by name: a list (an array value) inside a record, an object nested inside a nested object (only one level is read), an object in one record and a plain value in another, a column whose only objects are empty, and an array whose elements are not objects (an array of arrays). Lists and deeper nesting are tracked by komira-ai/komira#2515.
- Every value the example prints is an integer or a string.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- How do I flatten nested JSON into columns? (rank 45)
- How do I read a JSON file and write the records to a database? (rank 22)
