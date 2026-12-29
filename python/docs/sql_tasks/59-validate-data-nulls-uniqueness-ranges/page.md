# How do I validate data: nulls, uniqueness, ranges?

Write each rule as a query that counts the rows breaking it, put the counts in one result, a row per rule, with `UNION ALL`, then list the rows that break them.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (7).
- Each check is a plain `count(*)` with a `WHERE` (nulls, ranges) or a `GROUP BY ... HAVING count(*) > 1` (uniqueness); a count of 0 means the rule holds, and the `CASE` writes `ok` or `FAIL` beside it. `UNION ALL` promises no order, so the outer query sorts by the rule's name.
- A comparison such as `age < 0` is never true for a NULL age, so row 2 is counted by `age is null` alone. The range is inclusive: row 7, aged 120, breaks no rule.
- The id 3 appears twice, so `id repeated` counts one id; the last query lists both of its rows, from a window count over the id.
- The name of every row is given, so `name is null` holds and prints `ok`. A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value, where the Python example's has a missing name.
- To stop a pipeline on a failure, test the counts in the program that runs the statements, or fail when any line says `FAIL`.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57)
- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- How do I convert a column to numbers, turning bad values into null? (rank 60)
- [How do I detect outliers?](../56-detect-outliers/page.md) (rank 56)
