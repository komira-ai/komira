# How do I rename columns?

Call `rename(columns={"old": "new"})` on a pandas-shaped frame or `rename({"old": "new"})` on a polars-shaped one, or name an expression with `alias`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `rename` takes a dict of old to new names or a function of each name (`str.upper`, `str.lower`, a lambda), and returns a new frame: frames do not change in place, so `rename(inplace=True)` and `df.columns = [...]` are refused with a message naming what to write instead.
- A name the frame lacks is skipped, as pandas does; pass `errors="raise"` to the pandas-shaped `rename`, or leave the polars-shaped `strict=True` default, to have it refused. Two columns given the same name are refused.
- `rename(index=...)` renames row labels, and komira frames have no index, so it is refused by name.
- Not built: `set_axis`, a Series `rename`, and `pl.all().name.prefix(...)` and the other `name` namespace methods. Rename with the frame's `rename`, `add_prefix` or `alias` instead.
- `DataFrame.rename` and `add_prefix` are newer than the PyPI release 0.1.1623.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12, works)
- [How do I apply a function to every value in a column?](../17-apply-function-value-column/page.md) (rank 17, partial)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34, works)
- How do I lowercase, trim and replace text in a column? (rank 42, works; no page yet)
