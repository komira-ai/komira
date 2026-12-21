# How do I find (not drop) duplicate rows?

Group by the columns that define a duplicate and keep the groups with `count(*) > 1`, or put a window count on every row and filter on it, in the SQL text; `row_number()` keeps only the extra copies.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('people.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also uses the pandas-shaped `groupby(...).transform("count")` and the polars-shaped `pl.len().over(...)`; the TypeScript package has no frame API, so the example does it in SQL.
- The first query lists each duplicated key with how many rows share it. The third keeps every row of a duplicated group; the fourth numbers the rows of a group with `row_number()` and keeps only the later copies, so the first row of each group is not reported.
- Name the columns of the key in `GROUP BY` / `PARTITION BY`: `email` alone finds rows 1 and 3 as duplicates, while `name, email` together does not, as the second query shows.
- Rows 7 and 8 have no email: an empty cell of the file reads as NULL. `GROUP BY` puts every row whose key is NULL in one group, so the first query reports them as duplicates of each other (`NULL 2`, last, since `ORDER BY` puts NULL after the values). The third query leaves them out with `WHERE email IS NOT NULL`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV, and `count(*)`, is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
- [How do I standardize inconsistent category spellings?](../58-standardize-inconsistent-category-spellings/page.md) (rank 58)
