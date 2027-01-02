# How do I count how many times each value appears?

Group by the column and count the rows: `SELECT city, count(*) AS n FROM read_csv('visits.csv') GROUP BY city ORDER BY n DESC, city` gives one row per value with its count.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'visits.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (7). The CSV file is read in the query, with `read_csv('visits.csv')`.
- Every value the example prints is an integer or a string. `count(*)` and `count(DISTINCT city)` are `BIGINT`, so no `CAST` to text is needed.
- No `GROUP BY` promises a row order, so the query sorts. Rows with the same count have no promised order among themselves, so the city is a second sort key, as the example does: Pune and Rome both appear once.
- `count(*)` counts every row of a group, and `count(DISTINCT city)` the distinct values, as the second query shows. `count(city)` counts the rows where `city` is not NULL.
- `GROUP BY` counts NULL as a value of its own, so a row with no city appears as one group with a `NULL` city.

## Related

- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- How do I remove duplicate rows? (rank 13)
- [How do I compute several aggregates at once with named outputs?](../25-compute-aggregates-once-named-outputs/page.md) (rank 25)
