# How do I take the first or last N rows?

Sort with `ORDER BY`, then keep N rows with `LIMIT N`; for the last N, sort the other way, and sort the answer back in a subquery to keep the first order.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'scores.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (6). The file is read in the query, with `read_csv('scores.csv')`.
- A table has no row order of its own, so "first" and "last" mean first and last by a sort. A `LIMIT` with no `ORDER BY` keeps some N rows, not promised to be the same on every run.
- The last N are the first N of the reversed sort, so `ORDER BY id DESC LIMIT 2` answers them last first. To print them in ascending order, put that query in a subquery and sort its answer again, as the third query does.
- `LIMIT n OFFSET k` skips the first `k` rows of the sort and keeps the next `n`: a page of rows.
- A `LIMIT` larger than the row count keeps every row and is no error: the last query counts 6.
- Rows that tie on the sort key at the cut come out in no promised order: add a column to break the ties (`ORDER BY score DESC, id`).
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.

## Related

- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- [How do I get the top N rows per group?](../47-get-top-n-rows-per-group/page.md) (rank 47)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
