# How do I bulk-load a large file into a database?

Read the file in the query, `read_csv('sales.csv')`, and filter and summarize it there; komira's SQL does not load the rows into a database table yet, which the Python page of this question does with `to_sql`.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` answers one column, `Count`, with the number of rows it wrote (6).
- `read_csv('sales.csv')` does not load the file: every query reads it again, so the filter that drops the test rows is in each query.
- This form is partial: the statements that attach a database and insert into it are not there. `probe_native_attach.sql` beside this page tries `ATTACH` and must fail with the line in `probe_native_attach.error.txt` (komira-ai/komira#2335). The day it runs, this page's check goes red, and the page and the catalogue status change with it. The Python page loads the file into a SQLite table with `DataFrame.to_sql`.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.

## Related

- [How do I process a CSV that does not fit in memory?](../28-process-csv-larger-than-memory/page.md) (rank 28)
- [How do I read a JSON file and write the records to a database?](../22-read-json-file-write-records-database/page.md) (rank 22)
- How do I write a DataFrame to a database table? (rank 21)
- How do I append rows to an existing database table? (rank 88)
