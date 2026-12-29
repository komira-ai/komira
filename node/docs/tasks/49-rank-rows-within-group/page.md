# How do I rank rows within a group?

Use `col('amount').rank({ method: 'min', descending: true }).over('region')`, with method `'dense'` for ranks without gaps, and `cumCount().over('region')` on a sorted frame for row numbers: each row gets its place within its group.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is scanned with `scanCsv('sales.csv', { session: s })`.
- Method `'min'` gives tied rows the same rank and skips the ranks after them (1, 1, 3); `'dense'` does not skip (1, 1, 2). `rank` has no row-number method (`'ordinal'` is refused), so the example sorts the frame by `amount` descending and then `rep`, and `cumCount().over('region')` counts the rows of each region in that order: every row gets its own number, and `rep` breaks the tie, so the numbers are fixed.
- `descending: true` ranks the largest value first. It does not sort the result: the last `sort` does.
- Without `over`, the rank is over every row: `di` is third overall but first in `south`.
- The rank is a column, so keeping only some ranks is a `filter` on it after `withColumns`, as the third frame does: rank 1 keeps both north reps, since they tie.
- `toArrow()` gives an `apache-arrow` `Table`. A rank, and a row number, is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.

## Related

- How do I get the top N rows per group? (rank 47)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I compute each row's percent of its group total?](../50-percent-of-group-total/page.md) (rank 50)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
