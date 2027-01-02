# How do I make a pivot table?

Use `PIVOT (sum(amount) FOR product IN ('pen', 'ink'))`: one column per listed value, one row per value of the other columns. A `CASE WHEN` per column does the same by hand. The `PIVOT` statement that finds the columns in the data is not served yet.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (6).
- `PIVOT` groups by every column it does not name: here `region`, since `product` is the `FOR` column and `amount` is inside the aggregate. Select the columns you want in a derived table first (`FROM (SELECT ...) PIVOT (...)`) to group by fewer.
- The new columns are the values listed after `IN`, named by them. A product that is not listed adds no column, and its rows still form their group: `south`, which sells only caps, has a row of NULLs.
- A pair that never occurs is NULL with `sum` (`north` has no `pen`), 0 with `count`, and 0 with the `CASE WHEN ... ELSE 0` form.
- `PIVOT` takes one aggregate; one with more is refused by name. Pivot each aggregate on its own and join the results.
- This form is partial: the `PIVOT` statement, `PIVOT read_csv('sales.csv') ON product USING sum(amount)`, whose new columns are the values found in the data, is refused by name today (komira-ai/komira#2606). `probe_pivot_statement.sql` beside this page tries it and must fail with the refusal in `probe_pivot_statement.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- A `sum()` of an integer column is a `DECIMAL(38, 0)`, and `count()` is an integer; the example prints both as their digits.

## Related

- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I melt (unpivot) wide data to long?](../52-melt-wide-data-long/page.md) (rank 52)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
