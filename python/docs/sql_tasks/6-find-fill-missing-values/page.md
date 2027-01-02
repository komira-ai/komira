# How do I find and fill missing values?

Find missing values with `IS NULL` and `count(*) - count(column)`, and fill them with `COALESCE(column, value)`.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'readings.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (4).
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as an empty field and `read_csv` reads back as NULL. A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value.
- A missing value is NULL. `count(*)` counts the rows and `count(column)` the values that are not NULL, so their difference is the number of missing values: 0 for city, 2 for score and 3 for qty.
- `WHERE score IS NULL` keeps the rows whose score is missing; `IS NOT NULL` keeps the others. A comparison such as `score = NULL` is never true, so it finds nothing.
- `COALESCE(a, b)` gives `a` unless it is NULL, then `b`, so `COALESCE(score, 0)` puts 0 where the score is missing. `IFNULL(a, b)` is the same for two arguments.
- `CASE WHEN score IS NULL THEN 'no' ELSE 'yes' END` makes a column that says whether a value is present, as text.
- Every value the example prints is an integer or a string. A float would print as `7.0`, and `CAST(<float> AS VARCHAR)` is refused by name today, so the example's numbers are whole.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I drop rows with missing values?](../7-drop-rows-missing-values/page.md) (rank 7)
- [How do I replace specific values such as 'N/A' with null?](../55-replace-values-with-null/page.md) (rank 55)
- How do I change a column's data type? (rank 12)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
