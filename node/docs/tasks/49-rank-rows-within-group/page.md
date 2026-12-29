# How do I rank rows within a group?

Use `RANK()`, `DENSE_RANK()` or `ROW_NUMBER()` with `OVER (PARTITION BY group ORDER BY ...)` in the SQL text: each row gets its place within its group.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('sales.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also ranks with the pandas-shaped `groupby(...).rank()`; the TypeScript package has no frame API, so the example ranks in SQL.
- `RANK` gives tied rows the same rank and skips the ranks after them (1, 1, 3); `DENSE_RANK` does not skip (1, 1, 2); `ROW_NUMBER` gives every row its own number. Rows that tie in the window's `ORDER BY` get their row numbers in no promised order, so add a tie-breaker to it, as `ORDER BY amount DESC, rep` does.
- `ORDER BY amount DESC` inside `OVER` ranks the largest value first. It does not sort the result: the query's own `ORDER BY` does.
- Without `PARTITION BY`, the window is every row, and the rank is over the whole table: `di` is third overall but first in `south`.
- A window function cannot sit in `WHERE`, which runs before it. To keep only some ranks, compute the rank in a subquery and filter it in the outer `WHERE`, as the third query does: rank 1 keeps both north reps, since they tie.
- A named window (`OVER w` with a `WINDOW` clause) is refused: write the window inline in each `OVER (...)`.
- `toArrow()` gives an `apache-arrow` `Table`. A rank is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.

## Related

- How do I get the top N rows per group? (rank 47)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I compute each row's percent of its group total?](../50-percent-of-group-total/page.md) (rank 50)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
