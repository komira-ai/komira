# How do I join on multiple columns?

Name every key in `ON`, joined with `AND` (`ON a.x = b.x AND a.y = b.y`), or list the keys spelled alike on both sides in `USING (x, y)`.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The two input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (4 and 4). The files are read in the query, with `read_csv('<file>')`.
- A row joins only when every key matches: west pear has no price and north apple has no sale, so the inner join leaves both out. The left join keeps west pear, with a NULL price.
- Joining on one key of two pairs rows that differ in the other: on `product` alone, each apple sale meets all three apple prices, 8 rows where the right answer has 3.
- `ON` keeps both copies of each key, so the query names the columns it wants with `AS`; the output of one query must not repeat a column name. `USING` keeps one copy of each key, so `SELECT region, product` needs no table name.
- `USING` works for inner and left joins; for a right or full join write the keys in `ON`.
- A NULL key matches nothing in an `ON` equality.
- Rows come back in no promised order unless the query sorts them, so every query that lists rows ends in `ORDER BY`.
- Every value the example prints is an integer, a string or NULL, so the Python lines and the TypeScript lines print the same bytes.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I cross join two tables?](../71-cross-join-two-tables/page.md) (rank 71)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
- [How do I join where a value falls between two bounds?](../75-join-value-falls-two-bounds/page.md) (rank 75)
