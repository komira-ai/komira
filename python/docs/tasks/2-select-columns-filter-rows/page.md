# How do I select columns and filter rows?

Index a pandas-shaped frame with a boolean Series to pick the rows and with a list of column names to pick the columns, in either order.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- Combine conditions with `&` / `|`, each side in parentheses.
- `Series.isin([...])` keeps the rows whose value is in a list.
- Rows come back in no promised order unless the frame is sorted: add `sort_values`.

## Related

- [How do I filter rows where a value is in a list?](../29-filter-rows-value-list/page.md) (rank 29, works)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34, works)
- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41, works)
- [How do I filter rows by a date range?](../83-filter-rows-date-range/page.md) (rank 83, works)
