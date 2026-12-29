# How do I count the rows of a table?

Run `SELECT count(*)`; `count(column)` counts the rows where that column is not NULL, and `GROUP BY` counts per group.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'items.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (5). Item 3's score is `NULLIF(0, 0)`, an integer NULL, which COPY writes as an empty field and `read_csv` reads back as NULL.
- `count(*)` counts every row; `count(score)` skips the rows where `score` is NULL, so the two differ when a column has gaps: 5 and 4 here.
- A count with no `GROUP BY` is always one row. When no row passes the `WHERE`, that row holds 0, never NULL and never no row.
- Per group, `GROUP BY region` with `count(*)` gives one row per region that occurs; a region with no rows has no row.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I get the distinct values of a column?](../63-get-distinct-values-column/page.md) (rank 63)
