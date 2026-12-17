# How do I validate data: nulls, uniqueness, ranges?

Write each rule as a SQL query that counts the rows breaking it, run them one by one, then list the rows that break them.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('people.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- Each check is a plain `count(*)` with a `WHERE` (nulls, ranges) or a `GROUP BY ... HAVING count(*) > 1` (uniqueness); a count of 0 means the rule holds. `count(*)` is a 64-bit integer, which a row gives as a `bigint`, so the example compares it with `0n`; `table.get(0)` is the result's first row.
- `id is null` holds, so it prints `ok`. A comparison such as `age < 0` is never true for a NULL age, so row 2 is counted by `age is null` alone. The range is inclusive: row 7, aged 120, breaks no rule. An empty cell of the file reads as NULL, as the name of row 5 and the age of row 2 do.
- The id 3 appears twice, so `id repeated` counts one id; the last query lists both of its rows, from a window count over the id.
- To stop a pipeline on a failure, throw when a count is not `0n`, or set `process.exitCode` when any rule prints `FAIL`.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57)
- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- How do I convert a column to numbers, turning bad values into null? (rank 60)
- [How do I detect outliers?](../56-detect-outliers/page.md) (rank 56)
