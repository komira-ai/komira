# How do I cross-tabulate two columns?

Count the rows per pair of values with `PIVOT (count(*) FOR priority IN ('high', 'low'))` in the SQL text, or with one `count(CASE WHEN ...)` per column; `GROUP BY` both columns gives the long form. The `PIVOT` statement that finds the columns in the data is not served yet.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('tickets.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also counts with the pandas-shaped `groupby` and the polars-shaped `when/then/otherwise`; the package's lazy frame has that too, and this example counts in SQL.
- `PIVOT (count(*) ...)` groups by every column it does not name, here `team`, and counts the rows of each pair. A pair that never occurs counts 0 (api has no `high`, data no `low`).
- `count(CASE WHEN ... THEN 1 END)` counts only the rows where the condition holds, because `CASE` without `ELSE` gives NULL and `count` skips NULL. `count(*)` beside them is each team's total.
- The values of the second column are written out in the query, after `IN` or in each `CASE`; a value not written adds no column. The long form lists only the pairs that occur, and needs no list.
- This form is partial: the `PIVOT` statement, `PIVOT read_csv('tickets.csv') ON priority USING count(*)`, whose new columns are the values found in the data, is refused by name today (komira-ai/komira#2606). `probe_pivot_statement.ts` beside this page tries it and must fail with the line in `probe_pivot_statement.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- `toArrow()` gives an `apache-arrow` `Table`. `count()` is a 64-bit integer, which a row gives as a `bigint`, and `String` writes it without the `n`.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
