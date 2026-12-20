# How do I detect outliers?

Flag the values far from the mean with a z-score in the SQL text: join every row to one row of statistics and keep the rows more than a chosen number of standard deviations away. Round the z-score in TypeScript, with `toFixed`, when printing. The quartiles the interquartile-range rule needs are not served yet.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example's statistics come from SQL too; the TypeScript package has no frame API.
- The `stats` query is one row, the mean and the standard deviation, and `FROM read_csv('orders.csv'), stats` puts it beside every row. The first query keeps the rows more than 1.5 standard deviations from the mean; the sample is small, so the cut-off is 1.5, where a common choice on larger data is 3. The second query uses 3 and finds no row, so it prints its column names alone.
- The standard deviation is written as `sqrt(avg(x * x) - avg(x) * avg(x))`, the population standard deviation, as in the Python example. komira-ai/komira#2367 tracks the statistics aggregates of a column: the standard deviation, the variance and the quantiles.
- This form is partial: the interquartile-range rule (below Q1 - 1.5 * IQR or above Q3 + 1.5 * IQR) needs the quartiles of the column, and `quantile_cont` is refused at bind today (komira-ai/komira#2367). `probe_quantile.ts` beside this page tries it and must fail with the line in `probe_quantile.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- The z-score is a `DOUBLE`, which a row gives as a `number`, and `toFixed(2)` writes it with two decimals, as the Python example formats it with `:.2f`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV, and `count(*)`, is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- The mean is itself pulled by the outliers, so a large outlier can hide a smaller one; the rule here is a first look, not a verdict.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
