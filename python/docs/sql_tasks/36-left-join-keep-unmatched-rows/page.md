# How do I left join and keep unmatched rows?

Write `LEFT JOIN ... ON`: every row of the left table stays, and the right table's columns are NULL where nothing matched.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The two input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (3 and 4). The files are read in the query, with `read_csv('<file>')`.
- Order 13 belongs to customer 9, who is not in `customers.csv`: a left join drops right rows with no left match. `FULL JOIN` keeps the unmatched rows of both sides; `RIGHT JOIN` keeps every order but drops Bo.
- To find the unmatched rows, add `WHERE o.order_id IS NULL`, a column of the right table that is never NULL where a row matched. The test goes in `WHERE`, after the join; in `ON` it would only change which orders match.
- `count(o.order_id)` skips NULLs, so a customer with no order counts 0; `count(*)` counts the one row the left join gives Bo, so it answers 1.
- A NULL key matches nothing in an `ON` equality.
- A join gives rows in no promised order. Sort them with `ORDER BY`, using keys that leave no ties among the rows you print.
- Each query gives every column its own output name with `AS`; the output of one query must not repeat a column name.
- Every value the example prints is an integer, a string or NULL.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
