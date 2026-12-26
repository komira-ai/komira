# How do I find and fill missing values?

Find missing values with `IS NULL` and `count(*) - count(column)`, and fill them with `COALESCE(column, value)`.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'readings.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (4).
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as an empty field and `read_csv` reads back as NULL. A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value.
- A missing value is NULL. `count(*)` counts the rows and `count(column)` the values that are not NULL, so their difference is the number of missing values: 0 for city, 2 for score and 3 for qty.
- `WHERE score IS NULL` keeps the rows whose score is missing; `IS NOT NULL` keeps the others. A comparison such as `score = NULL` is never true, so it finds nothing.
- `COALESCE(a, b)` gives `a` unless it is NULL, then `b`, so `COALESCE(score, 0)` puts 0 where the score is missing. `IFNULL(a, b)` is the same for two arguments.
- `CASE WHEN score IS NULL THEN 'no' ELSE 'yes' END` makes a column that says whether a value is present, as text.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes. A float would print as `7.0` in Python and `7` in JavaScript, and `CAST(<float> AS VARCHAR)` is refused by name today, so the example's numbers are whole.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I drop rows with missing values?](../7-drop-rows-missing-values/page.md) (rank 7)
- [How do I replace specific values such as 'N/A' with null?](../55-replace-values-with-null/page.md) (rank 55)
- How do I change a column's data type? (rank 12)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
