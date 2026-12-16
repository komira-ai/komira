# How do I filter rows where a value is in a list?

Use `WHERE col IN (...)` in SQL, or `df[df["col"].isin([...])]` on a pandas-shaped frame; negate with `NOT IN` or `~`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `IN (...)` and `isin` keep the rows whose value equals one of the list; `NOT IN` and `~isin` keep the others.
- `isin` takes a Python list or tuple of at most 64 values. For a longer list, put the values in a table and filter with a join.
- `isin` also takes a column of another frame of the same session, which keeps the rows with a matching key (a semi join); that form is newer than release 0.1.1623.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY` or `sort_values`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2, works)
- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41, works)
- How do I filter rows by a date range? (rank 83, works; no page yet)
