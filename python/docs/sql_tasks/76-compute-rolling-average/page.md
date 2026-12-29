# How do I compute a rolling average?

Average over a window of rows: `avg(sales) OVER (ORDER BY day_no ROWS BETWEEN 2 PRECEDING AND CURRENT ROW)` is the mean of each row and the two rows before it.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (5).
- The window is the row and the two rows before it in the `ORDER BY`, so the first two rows average over fewer than three values: day 2's 15.0 is the mean of 10 and 20. `ROWS` counts rows, not days, so a day missing from the data does not widen the window.
- `count(sales)` over the same window is the number of values each average read. The second query keeps the rows where it is 3, the averages over three whole days. pandas' `rolling(3)` gives NULL on the first two rows instead; the example cannot print that NULL as text, because a `CASE` over text with no `ELSE` (a NULL `ELSE`) is refused by name today.
- `avg` of an integer column is a `DOUBLE`, which the Python lines print as `15.0` and the TypeScript lines as `15`, and `CAST(<float> AS VARCHAR)` is refused by name today. So the inner query rounds the average to whole tenths, `CAST(round(avg(...) OVER (...) * 10) AS BIGINT)`, and the outer query writes the tenths as text with `concat`: the whole part, a point and the last digit. Both runs then print the same bytes.
- `PARTITION BY` in the `OVER` clause starts the window again for each group, as the running total of rank 48 does.
- Rows come back in no promised order unless the query sorts them, so both queries end in `ORDER BY`.

## Related

- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I compare each row with the previous row (lag, lead, change)?](../77-compare-row-previous-row/page.md) (rank 77)
- How do I group by month or week? (rank 80)
