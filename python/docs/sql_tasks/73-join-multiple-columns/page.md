# How do I join on multiple columns?

Name every key in `ON`, joined with `AND` (`ON a.x = b.x AND a.y = b.y`), or list the keys spelled alike on both sides in `USING (x, y)`.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The two input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (4 and 4). The files are read in the query, with `read_csv('<file>')`.
- A row joins only when every key matches: west pear has no price and north apple has no sale, so the inner join leaves both out. The left join keeps west pear, with a NULL price.
- Joining on one key of two pairs rows that differ in the other: on `product` alone, each apple sale meets all three apple prices, 8 rows where the right answer has 3.
- `ON` keeps both copies of each key, so the query names the columns it wants with `AS`; the output of one query must not repeat a column name. `USING` keeps one copy of each key, so `SELECT region, product` needs no table name.
- `USING` works for inner and left joins; for a right or full join write the keys in `ON`.
- A NULL key matches nothing in an `ON` equality.
- Rows come back in no promised order unless the query sorts them, so every query that lists rows ends in `ORDER BY`.
- Every value the example prints is an integer, a string or NULL.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I cross join two tables?](../71-cross-join-two-tables/page.md) (rank 71)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
- [How do I join where a value falls between two bounds?](../75-join-value-falls-two-bounds/page.md) (rank 75)
