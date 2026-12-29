# How do I count rows per group?

Write `count(*)` with `GROUP BY` the key: one row per group, with the number of its rows.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (6). Order 6's amount is `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as an empty field and `read_csv` reads back as NULL.
- `count(*)` counts rows; `count(amount)` counts the values of `amount` that are not NULL, so order 6, which has no amount, counts in the first and not in the second.
- `GROUP BY` takes several keys, `GROUP BY region, customer`, and gives one row per pair that occurs in the data; a pair that never occurs has no row.
- `HAVING` filters the groups after they are counted, where `WHERE` filters the rows before.
- A grouped query gives its rows in no promised order. Sort them with `ORDER BY`, by the count to rank the groups, and add the key to break ties, as `ORDER BY orders DESC, region` does; `LIMIT` after it keeps the biggest groups.
- `count` answers an integer, so the Python lines and the TypeScript lines print the same bytes.

## Related

- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
