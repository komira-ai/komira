# How do I find (not drop) duplicate rows?

Group by the columns that define a duplicate and keep the groups with `count(*) > 1`, or put a window count on every row and filter on it; `row_number()` keeps only the extra copies.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (6).
- The first query lists each duplicated key with how many rows share it. The third keeps every row of a duplicated group; the fourth numbers the rows of a group with `row_number()` and keeps only the later copies, so the first row of each group is not reported.
- Name the columns of the key in `GROUP BY` / `PARTITION BY`: `email` alone finds rows 1 and 3 as duplicates, while `name, email` together does not, as the second query shows.
- A window function cannot be filtered in the `WHERE` of its own `SELECT`, so the window count and the row number are computed in a subquery and filtered outside it.
- `GROUP BY` puts every row whose key is NULL in one group, so rows with no email are reported as duplicates of each other; add `WHERE email IS NOT NULL` to leave them out.
- A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
- [How do I standardize inconsistent category spellings?](../58-standardize-inconsistent-category-spellings/page.md) (rank 58)
