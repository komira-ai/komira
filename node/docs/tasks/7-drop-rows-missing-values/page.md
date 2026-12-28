# How do I drop rows with missing values?

Keep the rows with `WHERE column IS NOT NULL`: join the tests with `AND` to drop a row missing any of the columns, or with `OR` to drop it only when all of them are missing.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('people.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- An empty CSV field reads as NULL, which the print function writes as `NULL`. `IS NOT NULL` keeps a row whose value is present; `AND` of the tests drops a row missing any of the columns, and `OR` drops it only when every tested column is missing.
- A NaN in a float column is a value in SQL, not NULL, so `IS NOT NULL` keeps it.
- `String` writes a double without a trailing zero, so the score 7.0 prints as `7` where the Python example prints `7.0`; 9.5 prints as `9.5`.
- Rows come back in no promised order unless the query sorts them, so every query here ends in `ORDER BY id`.

## Related

- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- [How do I replace specific values such as 'N/A' with null?](../55-replace-values-with-null/page.md) (rank 55)
- How do I remove duplicate rows? (rank 13)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
