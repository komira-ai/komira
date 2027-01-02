# How do I count the rows of a table?

Run `SELECT count(*)`; `count(column)` counts the rows where that column is not NULL, and `GROUP BY` counts per group.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'items.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (5). Item 3's score is `NULLIF(0, 0)`, an integer NULL, which COPY writes as an empty field and `read_csv` reads back as NULL.
- `count(*)` counts every row; `count(score)` skips the rows where `score` is NULL, so the two differ when a column has gaps: 5 and 4 here.
- A count with no `GROUP BY` is always one row. When no row passes the `WHERE`, that row holds 0, never NULL and never no row.
- Per group, `GROUP BY region` with `count(*)` gives one row per region that occurs; a region with no rows has no row.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I get the distinct values of a column?](../63-get-distinct-values-column/page.md) (rank 63)
