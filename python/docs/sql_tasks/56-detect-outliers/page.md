# How do I detect outliers?

Flag the values far from the mean with a z-score: join every row to one row of statistics and keep the rows more than a chosen number of standard deviations away. Or flag the values outside the quartile fences with the interquartile-range rule, whose quartiles come from `quantile_cont`.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (10).
- The `stats` query is one row, the mean and the standard deviation, and `FROM read_csv('orders.csv'), stats` puts it beside every row. The first query keeps the rows more than 1.5 standard deviations from the mean; the sample is small, so the cut-off is 1.5, where a common choice on larger data is 3. The second query uses 3 and finds no row, so it prints its column names and `(0 rows)`.
- `stddev_pop` is the population standard deviation, as in the Python example; `stddev_samp` (also `stddev`) is the sample one.
- The interquartile-range rule flags a value below Q1 - 1.5 * IQR or above Q3 + 1.5 * IQR. `quantile_cont(total, 0.25)` and `quantile_cont(total, 0.75)` are the quartiles by linear interpolation, as pandas' `quantile` gives them; a `quartiles` query of one row puts them beside every row, as `stats` does the mean. The third query prints them in whole hundredths: Q1 is 10.25 and Q3 is 12, so the fences are 7.625 and 14.625.
- A z-score is a `DOUBLE`, which prints as `7.0` for a whole value, and `CAST(<float> AS VARCHAR)` and `round(x, 2)` are refused by name today. So the first query rounds the z-score in hundredths to a whole number, casts it to `BIGINT`, and writes it as text with `concat`: the sign, the whole part, a point and two digits, with a `0` before a single digit.
- The mean is itself pulled by the outliers, so a large outlier can hide a smaller one; the quartiles are not, so the interquartile-range rule is the steadier of the two. Either is a first look, not a verdict.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
