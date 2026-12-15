# How do I compute each row's percent of its group total?

Divide by a window `SUM(...) OVER (PARTITION BY group)` in the same SELECT, or divide a pandas-shaped column by `groupby(...).transform("sum")`; `.round(1)` on the column keeps one decimal.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- A window function can sit inside any SELECT or ORDER BY expression, as in `amount * 100.0 / SUM(amount) OVER (PARTITION BY region)`; WHERE, GROUP BY and HAVING cannot hold one (filter on a window in an outer query).
- `SELECT *` beside a window lists the table's columns in order, then the window's, and `t.*` lists one table's columns.
- The two roundings differ on exact halves: SQL `round(2.5)` is 3, halves away from zero, as DuckDB does; `Series.round` gives 2 for 2.5, halves to even, as pandas does. This example has no exact half, so both print the same values.
- Each row stays: `transform("sum")` and the window both put the group total beside every row, unlike `GROUP BY`, which collapses the rows.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY` or `sort_values`.

## Related

- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35, works)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48, works)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49, works)
