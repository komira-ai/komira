# How do I detect outliers?

Flag the values far from the mean with a z-score: `col("total").sub(mean).div(sd)` with `mean` and `sd` aggregates of the column, which the frame broadcasts to every row, and keep the rows with `filter(...)` more than a chosen number of standard deviations away. Round the z-score in TypeScript, with `toFixed`, when printing. The quartiles the interquartile-range rule needs come from a quantile of the column, which the frame does not have yet.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv('orders.csv')`, which reads it when `collect()` runs.
- `mean` is `col("total").mean()` and `sd` is `sqrt(mean(x * x) - mean(x) * mean(x))`, the population standard deviation, as in the Python example. An aggregate beside the columns of a frame is computed over the frame it is applied to and used on every row, so the example adds the z-score, the squared distance from the mean and the variance as columns with `withColumns` before it filters: a mean taken after a filter would be the mean of the rows kept. The filter compares squares, `(x - mean)^2 > k^2 * variance`, which is the same rule as `|x - mean| > k * sd`. The first query keeps the rows more than 1.5 standard deviations from the mean; the sample is small, so the cut-off is 1.5, where a common choice on larger data is 3. The second query uses 3 and finds no row, so it prints its column names alone.
- This form is partial: the interquartile-range rule (below Q1 - 1.5 * IQR or above Q3 + 1.5 * IQR) needs the quartiles of the column, which the Python example takes with `Series.quantile`; the TypeScript frame has `median` but no quantile, so the rule is not shown here.
- The z-score is a `Float64`, which a row gives as a `number`, and `toFixed(2)` writes it with two decimals, as the Python example formats it with `:.2f`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- The mean is itself pulled by the outliers, so a large outlier can hide a smaller one; the rule here is a first look, not a verdict.
- Rows come back in no promised order unless the frame is sorted, so every query ends in `sort("id")`.

## Related

- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
