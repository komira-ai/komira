# How do I compute summary statistics of a column?

Aggregate the column in one `SELECT`: `count`, `count(DISTINCT ...)`, `min`, `max`, `sum` and `avg`. The median is not run yet.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- This form is partial: `median` is not run yet (komira-ai/komira#2367). `probe_median.sql` beside this page asks for the median and must fail with the line in `probe_median.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.
- A missing value (an empty cell of the CSV file) is skipped by every statistic: `count(*)` counts the 6 rows, `count(price)` the 5 values.
- `sum` of an integer column is a `DECIMAL(38, 0)` (DuckDB's is a 128-bit integer, which Arrow has no type for), and both runs print its digits.
- `avg` is a `DOUBLE`. The Python lines print a whole double as `26.0` and the TypeScript lines as `26`, and a cast around an aggregate (`CAST(avg(price) AS BIGINT)`) or from a `DOUBLE` to `VARCHAR` is refused today. So the example takes the mean in an inner query and casts it in the outer one, to whole hundredths, which both runs print the same: 2620 is a mean of 26.20. The cast rounds half to even.
- The query of a single row needs no `ORDER BY`.

## Related

- [How do I compute several aggregates at once with named outputs?](../25-compute-aggregates-once-named-outputs/page.md) (rank 25)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
- [How do I get the distinct values of a column?](../63-get-distinct-values-column/page.md) (rank 63)
