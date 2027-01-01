# How do I detect outliers?

Compute the column's statistics in one row, put them beside every row with a cross join, and filter the rows outside a band: `orders.join(stats, how="cross").filter(~(col("total") - col("mean")).is_between(col("sd") * -1.5, col("sd") * 1.5))`. The Mojo package has no `abs`, `round` or true division `/` yet, so the example writes the z-score with `//` and integers, and this page is partial.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- `std` and `quantile` are not computed beside the rows, as a mean can be: the statistics are aggregated in a `select` of one row, which a cross join puts beside every order.
- The z-score rule flags a value more than 1.5 population standard deviations, `std(ddof=0)`, from the mean: not `is_between` the two bounds, which count as inside. With a cut-off of 3 no value is flagged, and the second table has its columns and no row.
- The interquartile-range rule flags a value below Q1 - 1.5 * IQR or above Q3 + 1.5 * IQR. `quantile(q, interpolation="linear")` is SQL's `quantile_cont`, so Q1 is 10.25 here.
- The package computes `+`, `-`, `*`, `//` and `%`, but has no `/`, `abs` or `round` (komira-ai/komira#3075 names `abs` and `round`). `//` of two Float64s is the floor of their quotient, so `(d * 100 + sd * 0.5) // sd`, with `d` the distance from the mean, is the z-score in hundredths rounded half up, written as text with `cast("string")` and `+`. There is no probe beside this page, because a probe must compile and a call of a method the package does not have does not.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24, partial)
- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57)
- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
