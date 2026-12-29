# How do I drop rows with missing values?

Drop them with `dropNulls(...columns)`, which keeps the rows with no null in the named columns, or keep the rows with `filter(col("x").isNotNull())`: join the tests with `and` to drop a row missing any of the columns, or with `or` to drop it only when all of them are missing.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv("people.csv")`, and the frame is run by `collect()`.
- An empty CSV field reads as a null, which the print function writes as `NULL`. `dropNulls("name", "score", "city")` drops a row missing any of the three; with no name it tests every column. `isNotNull` keeps a row whose value is present, and `or` of the tests drops a row only when every tested column is missing.
- A NaN in a float column is a value, not a null, so `dropNulls` and `isNotNull` keep it.
- `String` writes a double without a trailing zero, so the score 7.0 prints as `7` where the Python example prints `7.0`; 9.5 prints as `9.5`.
- Rows come back in no promised order unless the frame is sorted, so every frame here ends in `sort("id")`.

## Related

- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- [How do I replace specific values such as 'N/A' with null?](../55-replace-values-with-null/page.md) (rank 55)
- How do I remove duplicate rows? (rank 13)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
