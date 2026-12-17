# How do I find (not drop) duplicate rows?

Group by the columns that define a duplicate and keep groups with `count(*) > 1`, or put a window count on every row and filter on it; the pandas-shaped and polars-shaped frames do the same with a grouped count.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The first query lists each duplicated key with how many rows share it. The second keeps every row of a duplicated group; the third numbers the rows of a group with `row_number()` and keeps only the later copies, so the first row of each group is not reported.
- Name the columns of the key in `GROUP BY` / `PARTITION BY`: `email` alone finds rows 1 and 3 as duplicates, while `name, email` together does not.
- The pandas-shaped example counts each row's group with `df.groupby("email")["id"].transform("count")` and filters on it; `df[df.duplicated("email", keep=False)]` keeps the same rows. The polars-shaped frame has no `is_duplicated()`, so it uses `pl.len().over("email")`.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY` or `sort_values` / `sort`.

## Related

- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13, works)
- How do I count how many times each value appears? (rank 9, works; no page yet)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59, works)
- [How do I standardize inconsistent category spellings?](../58-standardize-inconsistent-category-spellings/page.md) (rank 58, works)
