# How do I melt (unpivot) wide data to long?

In SQL, `UNPIVOT (score FOR quarter IN (q1, q2, q3))` turns the listed columns into a name column and a value column; on the pandas-shaped frame call `df.melt(id_vars=..., var_name=..., value_name=...)`, and on `komira.pl` `lf.unpivot(on, index=..., variable_name=..., value_name=...)`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `UNPIVOT` keeps every column it does not list (`name`), then adds the name column (`quarter`, holding `'q1'`, `'q2'`, `'q3'`) and the value column (`score`). `q1 AS 'first'` writes `first` in place of the column name.
- `melt` turns every column not in `id_vars` into rows when `value_vars` is left out; `unpivot` does the same for every column not in `index` when `on` is None. The new columns are named `variable` and `value` unless `var_name` and `value_name` (`variable_name` and `value_name` in `komira.pl`) say otherwise. `komira.melt(df, ...)` is the same as `df.melt(...)`.
- The melted columns must be of one type: pandas would make an object column of an int and a float, and polars and DuckDB would cast some pairs to a common type, while komira refuses them by name; cast them first with `astype`, `cast` or SQL `CAST`.
- `UNPIVOT` leaves out a NULL value (`Bo` has no `q2` row), as DuckDB does; `UNPIVOT INCLUDE NULLS (...)` keeps it. `melt`, `unpivot` and the `UNION ALL` form keep it as a row with a missing score, as pandas and polars do; drop those rows with `dropna(subset=["score"])` or `drop_nulls("score")`.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY`, `sort_values` or `sort`.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51, works)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53, works)
- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54, works)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16, works)
