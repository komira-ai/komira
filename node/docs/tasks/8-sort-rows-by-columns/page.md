# How do I sort rows by one or more columns?

Name the keys in `sort`, with a `descending` flag for each: `sort(["team", "score"], [false, true], true)` sorts by team, then by score from high to low within each team, with a missing score last.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `scanCsv("scores.csv")` reads the file when the frame is collected; the first line names the columns.
- `sort(by, descending, nullsLast)` takes one key or an array of keys, and `descending` and `nullsLast` are one boolean for every key or an array with one per key. Both default to false, so the keys run upwards and a null comes first.
- A null sorts where `nullsLast` says, for each key: the first and third frames of the example pass true, so Cy's missing score is last; the second passes false, so it is first, in front of the descending scores.
- Rows that tie on every key come out in no promised order, and `maintainOrder: true` is refused because no sort is stable. Add a key that breaks the ties, as `name` is added in the second and third frames.
- `toArrow()` gives an `apache-arrow` `Table`. The score column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`, and a missing value is `null`, which `print` writes as `NULL`.

## Related

- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
- [How do I take the first or last N rows?](../65-take-first-last-n-rows/page.md) (rank 65)
- How do I get the top N rows per group? (rank 47)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
