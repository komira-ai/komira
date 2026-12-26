# How do I reorder columns?

Name the columns in the order you want: in a list index `df[["b", "a"]]` on a pandas-shaped frame, or in `select(...)` on a polars-shaped frame.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- Every form gives a new frame; nothing changes in place. Columns you leave out are dropped, so list all of them to keep them all.
- `df.columns` is the list of names, so a list built from it moves one column and keeps the rest in order, as `front` does.
- `sorted(df.columns)` is the alphabetical order; pass it as the list, `df[sorted(df.columns)]`, to put every column in that order.
- A frame has no index, so `reindex`, `sort_index` and `set_index` are refused: reorder the columns with a list of names instead.
- Rows come back in no promised order unless the frame is sorted: add `sort_values` or `sort`.

## Related

- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34, works)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16, works)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8, works)
- How do I turn a table into a list of dicts? (rank 67, works)
