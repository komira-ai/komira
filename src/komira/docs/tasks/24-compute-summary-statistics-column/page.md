# How do I compute summary statistics of a column?

Select the aggregates of the column, each named with `alias`: `col("price").mean()`, `min()`, `max()`, `median()`, `std()`, `var()`, `quantile(q, interpolation="linear")` and the rest.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- A `select` of aggregates only gives one row. `count()` counts the values that are not NULL and `komira.len()` the rows: the file has 6 rows and 5 prices, and every statistic skips the missing one.
- `mean()`, `median()`, `std()`, `var()` and `quantile()` are Float64s over integer and float columns; `sum()`, `min()` and `max()` keep the column's type.
- `std()` and `var()` are the sample ones (`ddof=1`, NULL over one value); `ddof=0` gives the population ones, and another `ddof` is refused.
- `quantile(q)` interpolates linearly between the two nearest values, and takes only `interpolation="linear"`: polars' default, `"nearest"`, is refused, so the example says `"linear"`. A `q` outside 0 to 1 is refused.
- The same aggregates work per group in `group_by(...).agg(...)`, as the last table shows.
- This page shows part of the task: polars' `describe()`, every statistic in one call, is not in the Mojo package; ask for each statistic as above.

## Related

- [How do I compute several aggregates at once with named outputs?](../25-compute-aggregates-once-named-outputs/page.md) (rank 25)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
- [How do I get the distinct values of a column?](../63-get-distinct-values-column/page.md) (rank 63)
