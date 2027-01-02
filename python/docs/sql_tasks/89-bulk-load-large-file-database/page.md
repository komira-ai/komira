# How do I bulk-load a large file into a database?

Read the file in the query, `read_csv('sales.csv')`, and filter and summarize it there; komira's SQL does not load the rows into a database table yet, which the Python page of this question does with `to_sql`.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` answers one column, `Count`, with the number of rows it wrote (6).
- `read_csv('sales.csv')` does not load the file: every query reads it again, so the filter that drops the test rows is in each query.
- This form is partial: the statements that attach a database and insert into it are not there. `probe_native_attach.sql` beside this page tries `ATTACH` and must fail with the refusal in `probe_native_attach.error.txt` (komira-ai/komira#2335). The day it runs, this page's check goes red, and the page and the catalogue status change with it. The Python page loads the file into a SQLite table with `DataFrame.to_sql`.

## Related

- [How do I process a CSV that does not fit in memory?](../28-process-csv-larger-than-memory/page.md) (rank 28)
- [How do I read a JSON file and write the records to a database?](../22-read-json-file-write-records-database/page.md) (rank 22)
- How do I write a DataFrame to a database table? (rank 21)
- How do I append rows to an existing database table? (rank 88)
