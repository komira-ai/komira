# How do I melt (unpivot) wide data to long?

On the pandas-shaped frame call `df.melt(id_vars=..., var_name=..., value_name=...)`, and on `komira.pl` `lf.unpivot(on, index=..., variable_name=..., value_name=...)`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `melt` keeps every column in `id_vars` (`name`), then adds the name column (`quarter`, holding `'q1'`, `'q2'`, `'q3'`) and the value column (`score`); `unpivot` does the same for `index`.
- `melt` turns every column not in `id_vars` into rows when `value_vars` is left out; `unpivot` does the same for every column not in `index` when `on` is None. The new columns are named `variable` and `value` unless `var_name` and `value_name` (`variable_name` and `value_name` in `komira.pl`) say otherwise. `komira.melt(df, ...)` is the same as `df.melt(...)`.
- The melted columns must be of one type: pandas would make an object column of an int and a float, and polars would cast some pairs to a common type, while komira refuses them by name; cast them first with `astype` or `cast`.
- `melt` and `unpivot` keep a missing value as a row with a missing score, as pandas and polars do; drop those rows with `dropna(subset=["score"])` or `drop_nulls("score")` (`Bo` has no `q2` row after that).
- The same rows by hand: one frame per melted column, with a literal `quarter` column from `assign(quarter="q1")` and the value column renamed to `score`, stacked with `komira.concat(parts)`. `concat` takes frames with the same columns, each of one type; a missing score stays a row.
- Rows come back in no promised order unless the frame sorts them: add `sort_values` or `sort`.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51, works)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53, works)
- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54, works)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16, works)
