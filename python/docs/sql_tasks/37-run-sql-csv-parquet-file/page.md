# How do I run SQL on a CSV or Parquet file (or a DataFrame)?

Name the file in the query: its path in `FROM 'sales.csv'`, or `read_csv('<file>')` and `read_parquet('<file>')`. A CSV file and a Parquet file join in one query, and `WITH` names a table that is no file.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The two input files are made in the example itself: `COPY (<query of literal rows>) TO '<file>'` writes a CSV file with `(FORMAT csv, HEADER true)` and a Parquet file with `(FORMAT parquet)`, and answers one column, `Count`, with the number of rows it wrote (5 and 3).
- `FROM '<path>'` picks the reader from the extension (`.csv`, `.parquet`, `.json`, `.jsonl` or `.ndjson`; any other extension, such as `.tsv` or `.csv.gz`, is refused by name, so spell the reader out). `read_csv('<path>')`, `read_parquet('<path>')` and `read_json('<path>')` say the same by name; `read_parquet` also takes a pattern of many files (rank 19).
- A DataFrame is an object of an SDK, which SQL text cannot name. The Python example registers one with `Session.register(name, obj)` and then names it in the query; in SQL, a table that is no file is a query of its own, which `WITH` names, as the last statement does.
- The Python example also prints the average amount of each region. `avg` answers a float, which Python prints as `82.5` and `200.0` and JavaScript as `82.5` and `200`, so this example prints `min` and `max`, which answer an integer: every value it prints is an integer or a string, and the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- How do I write a table to Parquet? (rank 27)
