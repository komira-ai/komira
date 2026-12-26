# How do I add a column with if/else (case when) logic?

Use `Series.case_when([...])` on the pandas-shaped frame, or `when(...).then(...).otherwise(...)` in `komira.pl`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `Series.case_when([(condition, value), ...])` tries the pairs in order and the first whose condition holds wins; a row none holds for keeps the Series' own value, so the example starts the column at `small`. `Series.where` and `mask` are the one-condition forms; `apply` is not supported.
- A comparison with a missing value is not true, so a missing amount falls through to the next branch. The pandas-shaped example catches it with the `amount.isna()` pair; the `komira.pl` example has no such branch, so order 5 gets `small`.
- `komira.pl` chains more branches with `.when(...).then(...)` before `.otherwise(...)`, and a row no branch holds for gets the `otherwise` value; the values are numbers or strings, and boolean values are not supported yet.

## Related

- [How do I filter rows where a value is in a list?](../29-filter-rows-value-list/page.md) (rank 29, works)
- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2, works)
- How do I find and fill missing values? (rank 6, works; no page yet)
