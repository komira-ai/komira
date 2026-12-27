# How do I compute each row's percent of its group total?

Divide by a window `SUM(...) OVER (PARTITION BY group)` in the same `SELECT`: it puts the group's total beside every row.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (6).
- Each row stays: the window puts the group total beside every row, unlike `GROUP BY`, which collapses the rows. A window function can sit inside any `SELECT` expression, as in `amount * 100.0 / SUM(amount) OVER (PARTITION BY region)`.
- `OVER ()`, with no partition, is the total of every row: the third query gives each row's percent of all sales.
- The second query rounds the percent in tenths to a whole number, casts it to `BIGINT`, and writes it as text with `concat`, a point before the last digit. `concat` skips a NULL part, and no part is NULL here; the `||` operator is refused by name today, because DuckDB's `||` gives NULL for a NULL part.
- A percent is a `DOUBLE`, which prints as `60.0`, and `CAST(<float> AS VARCHAR)` is refused by name today. So the example prints whole numbers and text only.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
