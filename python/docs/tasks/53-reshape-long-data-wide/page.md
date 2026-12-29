# How do I reshape long data to wide?

On the pandas-shaped frame, `df.pivot(index="name", columns="quarter", values="score")` makes one column per quarter, or a merge of one filtered frame per new column does; on `komira.pl`, `lf.pivot("quarter", on_columns=[...], index="name", values="score", aggregate_function="max")`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `df.pivot(index="name", columns="quarter", values="score")` reads the quarters from the data: it runs two small queries at the call, one for the distinct quarters and one that checks no name has two rows for a quarter (`ValueError: Index contains duplicate entries, cannot reshape`, as in pandas). The frame it returns reads the file again when it runs, with one row per name in ascending order, the `name` column, then a column per quarter. A missing quarter value, or `index` and `values` given as lists, is refused by name; for several rows per cell use `pivot_table` with an `aggfunc`. A name with no row for a quarter gets a null (`Bo` has no `q2`, `Cy` has no `q3`).
- The same table by hand is a left `merge` of each quarter's rows onto the distinct row keys, then `sort_values("name")`.
- `lf.pivot` is given the new columns' values in `on_columns`, so it runs no query when it is called; the new column names are those values. `aggregate_function` is `"len"`, `"max"`, `"mean"`, `"min"` or `"sum"`; with more than one row per name and quarter, use `"sum"` or another aggregate in place of `"max"`. `None` is refused by name.
- Rows of a `komira.pl` pivot come back in no promised order: `sort("name")` puts them in order.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51, works)
- [How do I melt (unpivot) wide data to long?](../52-melt-wide-data-long/page.md) (rank 52, works)
- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54, works)
- How do I group by a column and sum another column? (rank 4, works; no page yet)
