# How do I compute summary statistics of a column?

Aggregate the column in one `SELECT`: `count`, `count(DISTINCT ...)`, `min`, `max`, `sum`, `avg`, `median`, `quantile_cont`, `stddev_samp` and `var_samp`.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- A missing value (an empty cell of the CSV file) is skipped by every statistic: `count(*)` counts the 6 rows, `count(price)` the 5 values.
- `median(x)` is `quantile_cont(x, 0.5)`: both interpolate between the two middle values, and `quantile_cont(x, q)` takes one constant `q` from 0 to 1. They run over integer and double columns and give a `DOUBLE`. `stddev` and `variance` are the sample ones, the same as `stddev_samp` and `var_samp`; `stddev_pop` and `var_pop` are the population ones. Over one value the sample ones are NULL and the population ones 0.
- `sum` of an integer column is a `DECIMAL(38, 0)` (DuckDB's is a 128-bit integer, which Arrow has no type for), and the example prints its digits.
- `avg` is a `DOUBLE`, and so are `median`, `quantile_cont`, `stddev_samp` and `var_samp`. A whole double prints as `26.0`, and a cast around an aggregate (`CAST(avg(price) AS BIGINT)`) or from a `DOUBLE` to `VARCHAR` is refused today. So the example takes the statistics in an inner query and casts them in the outer one, to whole hundredths, so the answer is exact integers: 2620 is a mean of 26.20, and 1556 a standard deviation of 15.56. The cast rounds half to even.
- The query of a single row needs no `ORDER BY`.

## Related

- [How do I compute several aggregates at once with named outputs?](../25-compute-aggregates-once-named-outputs/page.md) (rank 25)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
- [How do I get the distinct values of a column?](../63-get-distinct-values-column/page.md) (rank 63)
