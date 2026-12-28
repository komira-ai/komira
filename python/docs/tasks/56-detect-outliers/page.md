# How do I detect outliers?

Flag the values far from the mean with a z-score, or outside the quartile fences with the interquartile-range rule, whose quartiles come from `Series.quantile`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The z-score rule adds a column `z`, the value less the mean over the standard deviation, with `with_columns(z=...)`, and keeps the rows where `pl.col("z").abs()` is above 1.5. The mean is `pl.col("total").mean()`, which the polars-shaped frame computes over the whole column for each row. The sample is small, so the cut-off is 1.5; a common choice on larger data is 3.
- The standard deviation is the population one, `df["total"].std(ddof=0)`, which runs at once and gives a Python float that the expression then divides by. `ddof=1`, the default, gives the sample standard deviation.
- The interquartile-range rule takes the quartiles with `df["total"].quantile(0.25)` and `quantile(0.75)`, by pandas' linear interpolation. Each call runs a query at once and gives a Python float (NaN for a column with no values), so the fences are plain numbers that the filter then uses.
- `Series.quantile` takes one fraction from 0 to 1 and `interpolation="linear"`; a list of fractions and another interpolation are refused by name.
- The mean is itself pulled by the outliers, so a large outlier can hide a smaller one; the quartiles are not, so the interquartile-range rule is the steadier of the two. Either is a first look, not a verdict.
- The frame's `df.mean()`, `df.std()`, `df.median()` and `df.quantile(0.75)` give one row each, as in the page on summary statistics; `df["total"].std()` and `df["total"].median()` give a float at once, like `Series.quantile`.

## Related

- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24, partial)
- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57, works)
- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2, works)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59, works)
