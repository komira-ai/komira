# How do I compute a running total per group?

Use `SUM(...) OVER (PARTITION BY group ORDER BY ... ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)`: each row gets the sum of its group's rows up to and including it.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (7). North's day 4 amount is `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as an empty field and `read_csv` reads back as NULL.
- `PARTITION BY store` starts a new total for each store, and `ORDER BY` inside `OVER` sets the order the rows are added in. It does not sort the result: the query's own `ORDER BY` does.
- The frame `ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW` adds each row to the rows before it. Without `ROWS`, the default frame takes rows with equal `ORDER BY` values as one step, so both of south's day-2 rows get 45, the total through day 2.
- With `ROWS`, rows that tie in the window's `ORDER BY` are added in no promised order. Add a column that breaks the tie, as `ORDER BY day, amount` does, to fix each row's total.
- `SUM` skips a NULL, so north's day 4 keeps the total through day 3, 60. The pandas-shaped `cumsum()` of the Python page leaves a missing value missing instead.
- A `SUM` window over an integer column is an integer, so the Python lines and the TypeScript lines print the same bytes.

## Related

- How do I get the top N rows per group? (rank 47)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
- [How do I compute each row's percent of its group total?](../50-percent-of-group-total/page.md) (rank 50)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
