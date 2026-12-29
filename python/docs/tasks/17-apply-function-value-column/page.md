# How do I apply a function to every value in a column?

Write the function as an expression over the column: a built-in SQL function in `SELECT`, arithmetic and `.str` methods on a pandas-shaped Series, or expressions in `with_columns` on the polars-shaped frame. A Python function of your own runs on every value through `Series.apply(f)` or `Series.map(f)` on the pandas-shaped frame (newer than the PyPI release 0.1.1623); the polars-shaped `map_elements` is not available yet.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- In SQL, the built-in scalar functions work as in DuckDB: `upper`, `lower`, `length`, `substr`, `replace`, `concat`, `abs`, `sqrt`, `power`, `exp`, `ln`, `floor`, `ceil`, `round(x)`, `CASE WHEN`, `CAST`, and arithmetic. Pick the one that does what your function does, and the engine runs it over every value.
- The pandas-shaped Series has arithmetic, comparisons, `astype`, `isin`, `round`, the `.str` and `.dt` accessors, and the cumulative and window verbs. The polars-shaped `Expr` has arithmetic, `abs`, `cast`, `fill_null`, `is_in`, `when/then/otherwise`, the `.str` and `.dt` namespaces and the aggregate and window verbs.
- A Python function of your own over each value is `df.assign(y=df["x"].apply(f))`, as pandas' `Series.apply` calls it: once per value. `f` is declared with `@komira.udf` or is a plain function, defined at the top level of a `.py` module (a lambda is refused, and so is a function in the script you run); the engine calls it in worker processes when the frame runs, so the example writes `pricing.py` and imports `with_tax` from it. `df["x"].map(f)` is the same column.
- The column's type is the function's return type, from its hint (`-> float`) or `@komira.udf(return_dtype=...)`; pandas infers it from the values instead. A frame of no rows with such a column fails when it runs: komira-ai/komira#2944. A value the type cannot hold fails the run with `UDF_RETURN_TYPE_MISMATCH`, naming the row and the value, and a function that raises fails it with `UDF_RAISED`.
- A missing value is given to a plain function as `None`, where pandas gives `NaN` in a float column. A `@komira.udf` gives a missing value for a missing value without calling the function, where pandas calls it with `NaN`, unless it says `null_mode="manual"`, which calls it with `None`.
- `Series.apply` takes one function of the value: `args=`, keyword arguments for the function, `by_row=False`, a method name such as `"sum"` and a list or dict of functions are refused by name. `DataFrame.apply` does not exist.
- The polars-shaped `Expr.map_elements` does not exist yet: komira-ai/komira#2384. `probe_polars_map_elements.py` must fail with the line in `probe_polars_map_elements.error.txt`.
- SQL cannot call a Python function: komira-ai/komira#2330.
- Some everyday functions have no method or no form yet: `Series.abs` and `Expr.round` do not exist: komira-ai/komira#2383.
- The day a probe runs to the end, this page's check goes red, and the page and the catalogue status change with it.
- The `.str` accessor of the pandas-shaped Series is newer than the PyPI release 0.1.1623.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12, works)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16, works)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3, works)
