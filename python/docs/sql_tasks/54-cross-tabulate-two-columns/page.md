# How do I cross-tabulate two columns?

Count the rows per pair of values with `PIVOT (count(*) FOR priority IN ('high', 'low'))`, or with one `count(CASE WHEN ...)` per column; `GROUP BY` both columns gives the long form. The `PIVOT` statement that finds the columns in the data is not served yet.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'tickets.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (6).
- `PIVOT (count(*) ...)` groups by every column it does not name, here `team`, and counts the rows of each pair. A pair that never occurs counts 0 (api has no `high`, data no `low`).
- `count(CASE WHEN ... THEN 1 END)` counts only the rows where the condition holds, because `CASE` without `ELSE` gives NULL and `count` skips NULL. `count(*)` beside them is each team's total.
- The values of the second column are written out in the query, after `IN` or in each `CASE`; a value not written adds no column. The long form lists only the pairs that occur, and needs no list.
- This form is partial: the `PIVOT` statement, `PIVOT read_csv('tickets.csv') ON priority USING count(*)`, whose new columns are the values found in the data, is refused by name today (komira-ai/komira#2606). `probe_pivot_statement.sql` beside this page tries it and must fail with the line in `probe_pivot_statement.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- `count()` is a `BIGINT`; the Python lines and the TypeScript lines print it as its digits.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
