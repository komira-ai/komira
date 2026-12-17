# How do I add a column with if/else (case when) logic?

Use `CASE WHEN ... THEN ... ELSE ... END` in SQL, or `when(...).then(...).otherwise(...)` in `komira.pl`, or `Series.case_when([...])` on the pandas-shaped frame.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `CASE` tries its `WHEN` branches in order and takes the first that holds; a row no branch holds for gets the `ELSE` value, or NULL if there is no `ELSE`.
- A comparison with NULL is not true, so a missing amount falls through to the next branch. The SQL example catches it with `WHEN amount IS NULL`; the `komira.pl` example has no such branch, so row 5 gets `small`.
- `komira.pl` chains more branches with `.when(...).then(...)` before `.otherwise(...)`; the values are numbers or strings, and boolean values are not supported yet.
- On the pandas-shaped frame, `Series.case_when([(condition, value), ...])` is the same chain: the first pair whose condition holds wins, and a row none holds for keeps the Series' own value, so the example starts the column at `small` and the `isna()` pair names the missing amount. The example checks its rows equal the SQL rows. `Series.where` and `mask` are the one-condition forms; `apply` is not supported.

## Related

- [How do I filter rows where a value is in a list?](../29-filter-rows-value-list/page.md) (rank 29, works)
- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2, works)
- How do I find and fill missing values? (rank 6, works; no page yet)
