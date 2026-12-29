# How do I look at the first rows, row count and columns of a dataset?

Count the rows with `count(*)`, take the first rows with `ORDER BY ... LIMIT n`, and read the column names from a `LIMIT 0` query over the file.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'trips.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (5).
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as an empty field and `read_csv` reads back as NULL. A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value.
- The CSV file is read in the query, with `read_csv('<file>')`.
- `count(*)` counts the rows. `count(fare)` counts the values that are not NULL, so it shows the missing fare: 4 values in 5 rows.
- `LIMIT` with no `ORDER BY` returns some rows, not the first ones. Sort first, with keys that leave no ties among the rows you keep.
- `SELECT * FROM read_csv('trips.csv') LIMIT 0` returns no rows, so the output is the line of column names alone.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes. A float would print as `7.0` in Python and `7` in JavaScript, and `CAST(<float> AS VARCHAR)` is refused by name today, so the example's numbers are whole.
- `DESCRIBE` fails with a syntax error today; the `LIMIT 0` query gives the column names. A column's type is not printed: `typeof` is refused by name today.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
