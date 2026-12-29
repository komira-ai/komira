# How do I cross join two tables?

Call `join(other, { how: "cross" })` on a lazy frame, with no keys: every row of one frame is paired with every row of the other.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `scanCsv("<file>")` reads a CSV file lazily, and nothing is read until `collect()`, where the Python example reads the files with `komira.read_csv` and `pl.scan_csv`.
- The result has as many rows as the two frames multiplied: 3 sizes by 2 colors is 6 rows, and a side with no rows gives none. A cross join of two large frames is very large, so filter first, or ask whether a join on a key is what you want.
- A cross join takes no `on`: giving one is an error. A column name both frames have takes the `suffix` in the result.
- The Python example also pairs the rows with the pandas-shaped `merge(how="cross")`; the TypeScript package has the polars-shaped `join` only.
- Rows come back in no promised order unless the frame is sorted: add `sort`, with keys that leave no ties among the rows you print.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.

## Related

- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
- [How do I join where a value falls between two bounds?](../75-join-value-falls-two-bounds/page.md) (rank 75)
