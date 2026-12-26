# How do I detect outliers?

Flag the values far from the mean in SQL with a z-score, or outside the quartile fences with the interquartile-range rule, whose quartiles come from `Series.quantile`.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The z-score query joins each row to one row of statistics (`avg` and a standard deviation) and keeps the rows more than 1.5 standard deviations from the mean. The sample is small, so the cut-off is 1.5; a common choice on larger data is 3.
- The standard deviation is written as `sqrt(avg(x * x) - avg(x) * avg(x))`, which is the population standard deviation; the pandas-shaped `df[["total"]].std(ddof=0)` gives the same number as a frame.
- The interquartile-range rule takes the quartiles with `df["total"].quantile(0.25)` and `quantile(0.75)`, by pandas' linear interpolation. Each call runs a query at once and gives a Python float (NaN for a column with no values), so the fences are plain numbers that the filter then uses.
- `Series.quantile` takes one fraction from 0 to 1 and `interpolation="linear"`; a list of fractions and another interpolation are refused by name.
- The mean is itself pulled by the outliers, so a large outlier can hide a smaller one; the quartiles are not, so the interquartile-range rule is the steadier of the two. Either is a first look, not a verdict.
- The frame's `df.mean()`, `df.std()`, `df.median()` and `df.quantile(0.75)` give one row each, as in the page on summary statistics; `df["total"].std()` and `df["total"].median()` give a float at once, like `Series.quantile`.

## Related

- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24, partial)
- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57, works)
- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2, works)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59, works)
