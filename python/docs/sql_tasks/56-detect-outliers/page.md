# How do I detect outliers?

Flag the values far from the mean with a z-score: join every row to one row of statistics and keep the rows more than a chosen number of standard deviations away. The quartiles the interquartile-range rule needs are not served yet.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (10).
- The `stats` query is one row, the mean and the standard deviation, and `FROM read_csv('orders.csv'), stats` puts it beside every row. The first query keeps the rows more than 1.5 standard deviations from the mean; the sample is small, so the cut-off is 1.5, where a common choice on larger data is 3. The second query uses 3 and finds no row, so it prints its column names alone.
- The standard deviation is written as `sqrt(avg(x * x) - avg(x) * avg(x))`, the population standard deviation, as in the Python example. komira-ai/komira#2367 tracks the statistics aggregates of a column: the standard deviation, the variance and the quantiles.
- This form is partial: the interquartile-range rule (below Q1 - 1.5 * IQR or above Q3 + 1.5 * IQR) needs the quartiles of the column, and `quantile_cont` is refused at bind today (komira-ai/komira#2367). `probe_quantile.sql` beside this page tries it and must fail with the line in `probe_quantile.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- A z-score is a `DOUBLE`, which Python and JavaScript do not always write alike (Python writes `7.0` where JavaScript writes `7`), and `CAST(<float> AS VARCHAR)` and `round(x, 2)` are refused by name today. So the first query rounds the z-score in hundredths to a whole number, casts it to `BIGINT`, and writes it as text with `concat`: the sign, the whole part, a point and two digits, with a `0` before a single digit. The Python lines and the TypeScript lines then print the same bytes.
- The mean is itself pulled by the outliers, so a large outlier can hide a smaller one; the rule here is a first look, not a verdict.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
