# How do I process a CSV that does not fit in memory?

Read the file in the query and put the filter and the aggregate there too: `SELECT city, count(*) AS n, sum(amount) AS total FROM read_csv('sales.csv') WHERE amount >= 10 GROUP BY city` runs in the engine, and only the small answer comes back. Memory use on a file larger than memory was not measured here.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input files are made in the example itself: `COPY (<query>) TO '<file>.csv' (FORMAT csv, HEADER true)` writes a file and answers one column, `Count`, with the number of rows it wrote: 10 for `digits.csv`, then 5000 for `sales.csv`, made by crossing four copies of the digits.
- The digits go through a file before the arithmetic: the integer literals of a query of literal rows are 32-bit, and an arithmetic operator over two 32-bit columns fails at the execute step today (`unsupported column types for binary op: int32 and int32`). `read_csv` reads them back as 64-bit integers.
- `read_csv('sales.csv')` does not load the file: every query reads it again. Put the filter and the aggregate in the query, so that only the answer leaves the engine; the second query counts and sums the rows instead of bringing them back.
- `sum(amount)` of an integer column prints as its digits.
- The cap on the memory a query may use is an option of the session in each SDK (`komira.Session(memory_limit=<bytes>)` in Python, `new Session({ memoryLimit })` in TypeScript); a query that needs more is refused instead of exhausting the machine. SQL text cannot set it: DuckDB's `SET memory_limit = '1GB'` is a syntax error in komira today (komira-ai/komira#2592). `probe_memory_limit.sql` beside this page tries it and must fail with the line in `probe_memory_limit.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- Reading a big answer batch by batch is a call of the SDK that runs the statements, not of the SQL: see the Python and TypeScript pages of this question.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- The example writes a 5000-row file so that it runs in the check; the same statements are what you would write for a larger file.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11)
- How do I write a table to Parquet? (rank 27)
- How do I run SQL on a CSV or Parquet file (or a DataFrame)? (rank 37)
