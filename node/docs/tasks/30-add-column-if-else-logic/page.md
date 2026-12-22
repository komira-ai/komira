# How do I add a column with if/else (case when) logic?

Use `CASE WHEN ... THEN ... ELSE ... END` in the SQL text you pass to `s.sql(...)`, and name the new column with `AS`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. The empty amount of order 5 is read as NULL, which the example prints as `NULL`.
- `CASE` tries its `WHEN` branches in order and takes the first that holds; a row no branch holds for gets the `ELSE` value, or NULL if there is no `ELSE`.
- A comparison with NULL is not true, so a missing amount falls through to the next branch. The first query catches it with `WHEN amount IS NULL`; the second has no such branch, so order 5 gets `small`.
- The polars-shaped `when(...).then(...).otherwise(...)` of the Python example has no counterpart in this package, so the example shows only the SQL.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY order_id`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- [How do I filter rows where a value is in a list?](../29-filter-rows-value-list/page.md) (rank 29)
