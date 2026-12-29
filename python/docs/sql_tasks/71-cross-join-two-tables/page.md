# How do I cross join two tables?

Write `CROSS JOIN`, or a comma between the tables with no join condition: every row of one table is paired with every row of the other.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The two input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (3 and 2). The files are read in the query, with `read_csv('<file>')`.
- The result has as many rows as the two tables multiplied: 3 sizes by 2 colors is 6 rows, and a side with no rows gives none. A cross join of two large tables is very large, so filter first, or ask whether a join on a key is what you want.
- A cross join takes no `ON` and no `USING`.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY`, with keys that leave no ties among the rows you print.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.

## Related

- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
- [How do I join where a value falls between two bounds?](../75-join-value-falls-two-bounds/page.md) (rank 75)
