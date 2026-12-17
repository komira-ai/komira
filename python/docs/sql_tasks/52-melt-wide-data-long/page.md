# How do I melt (unpivot) wide data to long?

Use `UNPIVOT (score FOR quarter IN (q1, q2, q3))`: one row per listed column, the column's name in `quarter` and its value in `score`. `UNPIVOT INCLUDE NULLS` also keeps the rows whose value is NULL.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'scores.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (3). Bo's `q2` is `NULLIF(0, 0)`, an integer NULL, which COPY writes as an empty field and `read_csv` reads back as NULL.
- `UNPIVOT` keeps every column it does not list (`name`, and `q3` in the third statement), then adds the name column (`quarter`, holding each listed column's name, or its `AS` label) and the value column (`score`).
- `UNPIVOT` leaves out a NULL value (Bo has no `q2` row), as DuckDB does. `UNPIVOT INCLUDE NULLS (...)` keeps it as a row with a NULL score, and so does the `UNION ALL` form.
- The listed columns must be of one type: `UNPIVOT` over columns of different types is refused by name, where DuckDB would cast them to a common type. Cast them to one type first.
- The `UNPIVOT` statement, `UNPIVOT t ON c1, c2 INTO NAME n VALUE v`, is refused by name; the `UNPIVOT` clause above does the same.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY`.
- The scores are `BIGINT`; the Python lines and the TypeScript lines print them as their digits.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
