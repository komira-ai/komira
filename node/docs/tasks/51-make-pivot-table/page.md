# How do I make a pivot table?

Use `PIVOT (sum(amount) FOR product IN ('pen', 'ink'))` in the SQL text: one column per listed value, one row per value of the other columns. A `CASE WHEN` per column does the same by hand. The `PIVOT` statement that finds the columns in the data is not served yet.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('sales.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also pivots with the polars-shaped `when/then/otherwise`; the TypeScript package has no frame API, so the example pivots in SQL.
- `PIVOT` groups by every column it does not name: here `region`, since `product` is the `FOR` column and `amount` is inside the aggregate. Select the columns you want in a derived table first (`FROM (SELECT ...) PIVOT (...)`) to group by fewer.
- The new columns are the values listed after `IN`, named by them. A product that is not listed adds no column, and its rows still form their group: `south`, which sells only caps, has a row of NULLs.
- A pair that never occurs is NULL with `sum` (`north` has no `pen`), 0 with `count`, and 0 with the `CASE WHEN ... ELSE 0` form.
- `PIVOT` takes one aggregate; one with more is refused by name. Pivot each aggregate on its own and join the results.
- This form is partial: the `PIVOT` statement, `PIVOT read_csv('sales.csv') ON product USING sum(amount)`, whose new columns are the values found in the data, is refused by name today (komira-ai/komira#2606). `probe_pivot_statement.ts` beside this page tries it and must fail with the line in `probe_pivot_statement.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- `toArrow()` gives an `apache-arrow` `Table`. A `sum()` of an integer column is a `DECIMAL(38, 0)`, and `String` writes its value as its digits; `count()` is a 64-bit integer, which a row gives as a `bigint`, and `String` writes it without the `n`.

## Related

- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I melt (unpivot) wide data to long?](../52-melt-wide-data-long/page.md) (rank 52)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
