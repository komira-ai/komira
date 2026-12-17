# How do I add a new column computed from other columns?

Pass a Series expression to `assign` (or `df["name"] = ...`) on a pandas-shaped frame, or an aliased expression to `with_columns` on a polars-shaped one.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `+`, `-` and `*` of two int64 columns give int64; an int64 column with a float64 one gives float64. `/` is true division and always gives float64, as in Python: `3 / 2` is `1.5`, and `6 / 2` is `3.0`.
- `assign(name=value)` returns a new frame; `df["name"] = value` changes the frame itself. A name that is already a column is replaced in place, and a new name is added after the existing columns.
- `assign` takes a function too, called with the frame as the earlier keywords left it, so `df.assign(a=df["x"] + 1, b=lambda f: f["a"] * 2)` can use the column `a`.
- A value is a Series of the same frame or a single literal (`df["flag"] = 1`). A Series of another frame is refused, since a komira frame has no index to line two frames up by, and so is a Python list of values.
- A polars-shaped expression is named with `.alias("name")`; an expression with no alias is named after its leftmost column, so `kpl.col("qty") + 1` replaces `qty`. `with_columns` adds new names after the existing columns.
- The pandas-shaped and polars-shaped frames only plan the work: the rows are computed at `materialize()` and `collect()`. `columns` and `dtypes` of the pandas-shaped frame answer at once, without running anything.
- `df.eval(...)` and `df.query(...)` are refused, because komira does not parse an expression given as text; write the expression with Series, as example.py does.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2, works)
- How do I add a column with if/else (case when) logic? (rank 30, works; no page yet)
- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12, works)
- [How do I apply a function to every value in a column?](../17-apply-function-value-column/page.md) (rank 17, partial)
