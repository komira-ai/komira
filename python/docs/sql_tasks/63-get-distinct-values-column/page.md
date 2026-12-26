# How do I get the distinct values of a column?

Use `SELECT DISTINCT column`, and `count(DISTINCT column)` for how many there are.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (5).
- `DISTINCT` gives the values in no promised order: add `ORDER BY` before you rely on the order, as the example does.
- Over several columns, `SELECT DISTINCT customer, region` keeps one row per combination that occurs, not the distinct values of each column on its own.

## Related

- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- How do I find (not drop) duplicate rows? (rank 57)
