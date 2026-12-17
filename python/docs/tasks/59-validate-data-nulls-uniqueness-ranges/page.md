# How do I validate data: nulls, uniqueness, ranges?

Write each rule as a SQL query that counts the rows breaking it, then list those rows.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- Each check is a plain `count(*)` with a `WHERE` (nulls, ranges) or a `GROUP BY ... HAVING count(*) > 1` (uniqueness); a count of 0 means the rule holds. A comparison such as `age < 0` is never true for a NULL age, so nulls are counted by their own rule.
- The id 3 appears twice, so the uniqueness rule counts one repeated id; the final query lists the rows that break the null and range rules, ordered by `id, name`.
- To stop a pipeline on a failure, test the counts in Python (`assert bad == 0`) or exit when any rule prints `FAIL`.
- The pandas-shaped frame can filter by a range (`df[(df["age"] < 0) | (df["age"] > 120)]`), find the nulls (`df[df["name"].isna()]`) and mark the rows of a repeated id (`df.duplicated("id", keep=False)`); the rules here are written in SQL.

## Related

- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57, works)
- How do I find and fill missing values? (rank 6, works; no page yet)
- [How do I convert a column to numbers, turning bad values into null?](../60-convert-column-to-numbers/page.md) (rank 60, partial)
- [How do I detect outliers?](../56-detect-outliers/page.md) (rank 56, partial)
