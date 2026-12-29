# How do I drop rows with missing values?

Keep the rows with a filter on `notna()`, or call `dropna()` on the pandas-shaped frame or `drop_nulls()` on the polars-shaped one.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- A missing value is NULL, and an empty CSV field reads as NULL. On the pandas-shaped frame a NaN in a float column is missing too, so `dropna()` drops it; on the polars-shaped frame `drop_nulls()` drops NULL only, and a NaN is a value.
- `dropna()` drops a row with a missing value in any column. `subset=` names the columns to look at, as a name or a list of names, and `how="all"` drops a row only when every one of them is missing. As a filter, `&` of the `notna()` tests is `how="any"` and `|` is `how="all"`.
- `thresh=` is refused with `UnsupportedOperation`; for `thresh=2` the message is `dropna(thresh=2) counts the values each row holds, which this release does not build: use how="any" or how="all", or name the columns with subset=`.
- `dropna(axis=1)` and `inplace=True` are refused too: choose the columns you keep with `df[[...]]`, and use the frame `dropna` returns.
- `drop_nulls` takes a column name or a list of names and has no `how` or `thresh`.
- Rows come back in no promised order unless the frame is sorted: add `sort_values` or `sort`.

## Related

- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6, works)
- How do I replace specific values such as 'N/A' with null? (rank 55, works; no page yet)
- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13, works)
- How do I validate data: nulls, uniqueness, ranges? (rank 59, works; no page yet)
