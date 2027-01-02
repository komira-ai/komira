# How do I get the top N rows per group?

Number the rows of each group with `ROW_NUMBER() OVER (PARTITION BY ... ORDER BY ...)`, then keep the rows numbered up to N, in an outer query or with `QUALIFY`.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes the file and answers one column, `Count`, with the number of rows it wrote (8).
- `rn <= 2` keeps the first two rows of each group; a group with fewer rows (north) keeps what it has. Rows tied on every `ORDER BY` key are numbered in no promised order, in DuckDB too: add a key that tells them apart (`ORDER BY amount DESC, rep`) when the cut can fall inside a tie. `RANK()` in place of `ROW_NUMBER()` keeps every row tied within the first two places.
- The subquery needs an alias (`ranked` above). `QUALIFY` filters on a window function's result the way `HAVING` filters on an aggregate's, so the second query needs no subquery.
- Every value the example prints is an integer or a string.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY`.

## Related

- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- How do I compute a running total per group? (rank 48)
- How do I rank rows within a group? (rank 49)
