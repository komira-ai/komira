# How do I validate data: nulls, uniqueness, ranges?

Write each rule as a lazy frame that filters to the rows breaking it and counts them with `select(len())`, collect them one by one, then list the rows that break them.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `scanCsv("people.csv")` reads the file when a frame is collected.
- Each check is a `filter` (nulls, ranges) followed by `select(len().alias("bad"))`, or, for uniqueness, `groupBy("id").agg(len())` filtered to the ids seen more than once; a count of 0 means the rule holds. `len()` is a 64-bit integer, which a row gives as a `bigint`, so the example compares it with `0n`; `table.get(0)` is the result's first row. A frame whose filter keeps no row still gives one row, with the count 0.
- `id is null` holds, so it prints `ok`. A comparison such as `col("age").lt(0)` is null for a null age, and `filter` drops a null, so row 2 is counted by `age is null` alone. The range is inclusive: row 7, aged 120, breaks no rule. An empty cell of the file reads as null, as the name of row 5 and the age of row 2 do.
- The id 3 appears twice, so `id repeated` counts one id; the last query lists both of its rows, from `col("id").count().over("id")`, a count over the rows of the same id.
- To stop a pipeline on a failure, throw when a count is not `0n`, or set `process.exitCode` when any rule prints `FAIL`.
- Rows come back in no promised order unless the frame sorts them, so each frame that lists rows ends in `sort`.

## Related

- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57)
- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- How do I convert a column to numbers, turning bad values into null? (rank 60)
- [How do I detect outliers?](../56-detect-outliers/page.md) (rank 56)
