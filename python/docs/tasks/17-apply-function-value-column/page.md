# How do I apply a function to every value in a column?

Write the function as an expression over the column: a built-in SQL function in `SELECT`, arithmetic and `.str` methods on a pandas-shaped Series, or expressions in `with_columns` on the polars-shaped frame. A Python function of your own runs through `Series.map(f)` on the pandas-shaped frame or `Expr.map_elements(f)` and `Expr.map_batches(f, is_elementwise=True)` on the polars-shaped one, on the Linux wheels (newer than the PyPI release 0.1.1623); `Series.apply` is not available yet.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- In SQL, the built-in scalar functions work as in DuckDB: `upper`, `lower`, `length`, `substr`, `replace`, `concat`, `abs`, `sqrt`, `power`, `exp`, `ln`, `floor`, `ceil`, `round(x)`, `CASE WHEN`, `CAST`, and arithmetic. Pick the one that does what your function does, and the engine runs it over every value.
- The pandas-shaped Series has arithmetic, comparisons, `astype`, `isin`, `round`, the `.str` and `.dt` accessors, and the cumulative and window verbs. The polars-shaped `Expr` has arithmetic, `abs`, `cast`, `fill_null`, `is_in`, `when/then/otherwise`, the `.str` and `.dt` namespaces and the aggregate and window verbs.
- A Python function of your own over each value is `df.assign(y=df["x"].map(f))`, where `f` is declared with `@komira.udf` or is a plain function, defined at the top level of a `.py` module (a lambda is refused); the engine calls it in worker processes when the frame runs. The macOS wheel does not carry those workers yet. `Series.apply` and `DataFrame.apply` do not exist: `probe_series_apply.py` beside this page tries `df["price"].apply(...)` and must fail with the line in `probe_series_apply.error.txt`.
- On the polars-shaped frame, `pl.col("price").map_elements(f, return_dtype="float64")` is the column of `f` over each value, under the column's name unless aliased, and `f` is a plain function or a `komira.udf` of a `.py` module, as for `Series.map`. `return_dtype` is a dtype name or a `pyarrow.DataType` (komira.pl has no `pl.Float64`); without it the type is the function's return hint. As in polars, `skip_nulls=True` (the default) gives a null for a null without calling `f`, and `skip_nulls=False` calls it with `None`. `strategy="threading"` is refused by name: the engine calls `f` in worker processes.
- `map_batches(f, return_dtype=..., is_elementwise=True)` calls `f` with the column in batches, each a `pyarrow.Array` with its nulls, and `f` returns an array of the same length. polars gives `f` the whole column unless `is_elementwise=True`, so komira takes only `is_elementwise=True`, where the two answer the same.
- The example's last part builds the frame with `map_elements` and prints its columns and the new column's type, which komira knows before the frame runs. It does not collect, so it prints the same on the macOS wheel, which does not carry the workers; on a Linux wheel `taxed.collect()` runs `with_tax` on each price.
- SQL cannot call a Python function: komira-ai/komira#2330.
- Some everyday functions have no method or no form yet: `Series.abs` and `Expr.round` do not exist: komira-ai/komira#2383.
- The day a probe runs to the end, this page's check goes red, and the page and the catalogue status change with it.
- The `.str` accessor of the pandas-shaped Series is newer than the PyPI release 0.1.1623.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12, works)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16, works)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3, works)
