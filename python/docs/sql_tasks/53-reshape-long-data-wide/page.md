# How do I reshape long data to wide?

Use `PIVOT (max(score) FOR quarter IN ('q1', 'q2', 'q3'))`: one column per listed value, one row per value of the other columns. A `CASE WHEN` per column does the same by hand. The `PIVOT` statement that finds the columns in the data is not served yet.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'scores.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (8).
- `PIVOT` groups by every column it does not name: here `name`, since `quarter` is the `FOR` column and `score` is inside the aggregate. A name with no row for a quarter gets NULL (Bo has no `q2`, Cy has no `q3`).
- With more than one row per name and quarter, the aggregate decides what the cell holds: Cy's two `q2` scores give 4 with `max` and 6 with `sum`.
- The new columns are the values listed after `IN`, named by them. A value listed that is in no row still makes a column, of NULLs (`q4`).
- This form is partial: the `PIVOT` statement, `PIVOT read_csv('scores.csv') ON quarter USING max(score)`, whose new columns are the values found in the data, is refused by name today (komira-ai/komira#2606). `probe_pivot_statement.sql` beside this page tries it and must fail with the line in `probe_pivot_statement.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- `max()` of an integer column is a `BIGINT`, and `sum()` of one is a `DECIMAL(38, 0)`; the Python lines and the TypeScript lines print both as their digits.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51)
- [How do I melt (unpivot) wide data to long?](../52-melt-wide-data-long/page.md) (rank 52)
- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
