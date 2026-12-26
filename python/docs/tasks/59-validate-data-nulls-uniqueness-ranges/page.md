# How do I validate data: nulls, uniqueness, ranges?

Write each rule as a frame with a boolean column that is true for the rows breaking it, sum that column to count them, then filter to list those rows.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- Each check adds a boolean column `bad` with `assign`, and `frame[["bad"]].sum()` counts the true values; a count of 0 means the rule holds. `isna()` marks the nulls, and a comparison such as `df["age"] < 0` is never true for a null age, so nulls are counted by their own rule.
- Uniqueness is checked on `df.groupby("id").size()`, which has one row per id and the count in a column named `size`; the rule is true for each id whose `size` is above 1. The id 3 appears twice, so one repeated id is counted.
- The final filter joins the null and range conditions with `|` and lists the rows that break them, sorted by `id` and `name`; a null prints as `None`.
- To stop a pipeline on a failure, test the counts in Python (`assert bad == 0`) or exit when any rule prints `FAIL`.
- `df.duplicated("id", keep=False)` marks every row of a repeated id, which counts rows rather than ids.

## Related

- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57, works)
- How do I find and fill missing values? (rank 6, works; no page yet)
- [How do I convert a column to numbers, turning bad values into null?](../60-convert-column-to-numbers/page.md) (rank 60, partial)
- [How do I detect outliers?](../56-detect-outliers/page.md) (rank 56, works)
