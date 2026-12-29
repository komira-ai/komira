# How do I cross-tabulate two columns?

Count the rows per pair of values with `PIVOT (count(*) FOR priority IN ('high', 'low'))`, or with one `count(CASE WHEN ...)` per column; `GROUP BY` both columns gives the long form. The `PIVOT` statement that finds the columns in the data is not served yet.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'tickets.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (6).
- `PIVOT (count(*) ...)` groups by every column it does not name, here `team`, and counts the rows of each pair. A pair that never occurs counts 0 (api has no `high`, data no `low`).
- `count(CASE WHEN ... THEN 1 END)` counts only the rows where the condition holds, because `CASE` without `ELSE` gives NULL and `count` skips NULL. `count(*)` beside them is each team's total.
- The values of the second column are written out in the query, after `IN` or in each `CASE`; a value not written adds no column. The long form lists only the pairs that occur, and needs no list.
- This form is partial: the `PIVOT` statement, `PIVOT read_csv('tickets.csv') ON priority USING count(*)`, whose new columns are the values found in the data, is refused by name today (komira-ai/komira#2606). `probe_pivot_statement.sql` beside this page tries it and must fail with the refusal in `probe_pivot_statement.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- `count()` is a `BIGINT`; the example prints it as its digits.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
