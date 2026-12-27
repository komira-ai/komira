# How do I get the top N rows per group?

Rank the rows of each group with `col("amount").rank("ordinal", true).over("region")` and keep the rows ranked up to N with `filter(...)`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv('sales.csv')`, which reads it when `collect()` runs.
- `rank("ordinal", true).over("region").ltEq(2)` keeps the first two rows of each group by amount, highest first; a group with fewer rows (north) keeps what it has. Rows tied on the ranked column are numbered in no promised order: rank a column that tells them apart when the cut can fall inside a tie. `rank("min", true)` in place of `"ordinal"` keeps every row tied within the first two places.
- The second query sorts first and counts rows per region with `cumCount().over("region")`, which numbers the rows of a group in the sorted order; the filter keeps the first two. The rank form needs no sort before it.
- The result of a filter is sorted again at the end, with `sort(["region", "amount"], [false, true])`: region ascending, amount descending.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the frame is sorted, so each query ends in `sort(...)`.

## Related

- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- How do I compute a running total per group? (rank 48)
- How do I rank rows within a group? (rank 49)
