# How do I find (not drop) duplicate rows?

Count each row's group and keep the rows whose group has more than one; the pandas-shaped frame does it with a grouped count or `duplicated(keep=False)`, and the polars-shaped frame with a window count over the key.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The first frame groups by `email`, counts the rows of each group as `n` and keeps the groups with `n > 1`, so it lists each duplicated key with how many rows share it. The second keeps every row of a duplicated group with `df.groupby("email")["id"].transform("count")`. The third keeps only the later copies: `groupby(["name", "email"])["id"].rank(method="min")` numbers the rows of each group by `id` from 1, and the rows numbered above 1 are kept, so the first row of each group is not reported. The ids are unique, so no two rows of a group share a number; `method="first"` is refused by name, because a frame has no row order to break ties by.
- Name the columns of the key in `groupby` or `duplicated`: `email` alone finds rows 1 and 3 as duplicates, while `["name", "email"]` together does not.
- `df[df.duplicated("email", keep=False)]` keeps the same rows as the grouped count. The polars-shaped frame has no `is_duplicated()`, so it uses `pl.len().over("email")`.
- Rows come back in no promised order unless the frame is sorted: add `sort_values` / `sort`.

## Related

- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13, works)
- How do I count how many times each value appears? (rank 9, works; no page yet)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59, works)
- [How do I standardize inconsistent category spellings?](../58-standardize-inconsistent-category-spellings/page.md) (rank 58, works)
