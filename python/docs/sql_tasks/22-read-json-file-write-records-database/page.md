# How do I read a JSON file and write the records to a database?

Read a JSON Lines file as a table with `read_json('file.jsonl')` in the `FROM` clause and query it; komira's SQL does not write the rows into a database table yet, which the Python page of this question does with `to_sql`.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'events.jsonl' (FORMAT json)` writes JSON Lines and answers one column, `Count`, with the number of rows it wrote (4).
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as `null`; the record reads back with NULL in that column, and `max(ms)` of the group of that record is NULL.
- komira reads newline-delimited JSON with flat values. A file that is one array of records, or records with nested objects, is not read yet: komira-ai/komira#2338.
- This form is partial: the statement that writes the rows to a database table is not there. `probe_native_insert.sql` beside this page tries `INSERT INTO ... SELECT` and must fail with the refusal in `probe_native_insert.error.txt` (komira-ai/komira#2335). The day it runs, this page's check goes red, and the page and the catalogue status change with it. The Python page writes a SQLite table with `DataFrame.to_sql`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a JSON file into a table?](../14-read-json-file-table/page.md) (rank 14)
- How do I write a DataFrame to a database table? (rank 21)
- How do I flatten nested JSON into columns? (rank 45, gap; no page yet)
- How do I append rows to an existing database table? (rank 88)
