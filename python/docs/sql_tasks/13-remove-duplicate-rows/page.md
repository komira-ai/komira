# How do I remove duplicate rows?

Use `SELECT DISTINCT` to drop the rows that are equal on every column. To keep one whole row per value of some columns, use `SELECT DISTINCT ON (...)` with an `ORDER BY`, or `QUALIFY row_number() OVER (PARTITION BY ...) = 1`.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (6). Rows 1 and 2 are written twice.
- `SELECT DISTINCT id, name, city` compares every column, so the two copies of row 1 and of row 2 become one each and four rows are left. Rows 1 and 4 share a name but differ in city, so both stay.
- `SELECT DISTINCT ON (name) ... ORDER BY name, id DESC` keeps one whole row per name: the first row of each name under the query's whole `ORDER BY`, as DuckDB does, here the highest id, so Ana keeps row 4. The `ORDER BY` need not begin with the `DISTINCT ON` columns; without an `ORDER BY` any one row of each name is kept.
- `QUALIFY row_number() OVER (PARTITION BY name ORDER BY id) = 1` keeps the row of each name that the window numbers 1: here the lowest id, so Ana keeps row 1. QUALIFY filters after the window functions and before `DISTINCT`, `ORDER BY` and `LIMIT`, and may name a window written inline, a SELECT alias, or any column of the input. The same window in a derived table, filtered on its number in the outer query, gives the same rows.
- `GROUP BY` on every column with `HAVING count(*) = 1` keeps only the rows that no other row equals: rows 3 and 4, since rows 1 and 2 each have a copy.
- `SELECT DISTINCT name` gives the distinct values of one column.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I drop rows with missing values?](../7-drop-rows-missing-values/page.md) (rank 7)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
