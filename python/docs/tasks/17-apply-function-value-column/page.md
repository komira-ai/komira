# How do I apply a function to every value in a column?

Write the function as an expression over the column: arithmetic and `.str` methods on a pandas-shaped Series, or expressions in `with_columns` on the polars-shaped frame. A Python function of your own runs on every value through `Series.apply(f)` or `Series.map(f)` on the pandas-shaped frame, or `Expr.map_elements(f)` and `Expr.map_batches(f, is_elementwise=True)` on the polars-shaped one (newer than the PyPI release 0.1.1623).

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The pandas-shaped Series has arithmetic, comparisons, `astype`, `isin`, `round`, the `.str` and `.dt` accessors, and the cumulative and window verbs. The polars-shaped `Expr` has arithmetic, `abs`, `cast`, `fill_null`, `is_in`, `when/then/otherwise`, the `.str` and `.dt` namespaces and the aggregate and window verbs.
- A Python function of your own over each value is `df.assign(y=df["x"].apply(f))`, as pandas' `Series.apply` calls it: once per value. `f` is declared with `@komira.udf` or is a plain function, defined at the top level of a `.py` module (a lambda is refused, and so is a function in the script you run); the engine calls it in worker processes when the frame runs, so the example writes `pricing.py` and imports `with_tax` from it. `df["x"].map(f)` is the same column.
- The column's type is the function's return type, from its hint (`-> float`) or `@komira.udf(return_dtype=...)`; pandas infers it from the values instead. A frame of no rows with such a column fails when it runs: komira-ai/komira#2944. A value the type cannot hold fails the run with `UDF_RETURN_TYPE_MISMATCH`, naming the row and the value, and a function that raises fails it with `UDF_RAISED`.
- A missing value is given to a plain function as `None`, where pandas gives `NaN` in a float column. A `@komira.udf` gives a missing value for a missing value without calling the function, where pandas calls it with `NaN`, unless it says `null_mode="manual"`, which calls it with `None`.
- `Series.apply` takes one function of the value: `args=`, keyword arguments for the function, `by_row=False`, a method name such as `"sum"` and a list or dict of functions are refused by name. `DataFrame.apply` does not exist.
- On the polars-shaped frame, `pl.col("price").map_elements(f, return_dtype="float64")` is the column of `f` over each value, under the column's name unless aliased, and `f` is a plain function or a `komira.udf` of a `.py` module, as for `Series.apply`. `return_dtype` is a dtype name or a `pyarrow.DataType` (komira.pl has no `pl.Float64`); without it the type is the function's return hint. As in polars, `skip_nulls=True` (the default) gives a null for a null without calling `f`, and `skip_nulls=False` calls it with `None`. `strategy="threading"` is refused by name: the engine calls `f` in worker processes.
- `map_batches(f, return_dtype=..., is_elementwise=True)` calls `f` with the column in batches, each a `pyarrow.Array` with its nulls, and `f` returns an array of the same length. polars gives `f` the whole column unless `is_elementwise=True`, so komira takes only `is_elementwise=True`, where the two answer the same.
- The example's last part builds the frame with `map_elements` and prints its columns and the new column's type, which komira knows before the frame runs; `taxed.collect()` runs `with_tax` on each price, as the `Series.apply` part does.
- Some everyday functions have no method or no form yet: `Series.abs` and `Expr.round` do not exist: komira-ai/komira#2383.
- The `.str` accessor of the pandas-shaped Series is newer than the PyPI release 0.1.1623.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12, works)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16, works)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3, works)
