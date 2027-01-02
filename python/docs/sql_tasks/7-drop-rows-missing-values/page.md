# How do I drop rows with missing values?

Keep the rows with `WHERE column IS NOT NULL`: join the tests with `AND` to drop a row missing any of the columns, or with `OR` to drop it only when all of them are missing.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (4).
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as an empty field and `read_csv` reads back as NULL. A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value.
- The file is read in the query, with `read_csv('people.csv')`.
- `IS NOT NULL` keeps a row whose value is present. `AND` of the tests drops a row that is missing any of the columns; `OR` drops a row only when every one of the columns is missing, so the third query keeps ids 1, 2 and 3 and drops 4.
- Every value the example prints is an integer or a string. A float would print as `7.0`, and `CAST(<float> AS VARCHAR)` is refused by name today, so the example's numbers are whole. A NULL prints as `NULL`.
- Rows come back in no promised order unless the query sorts them, so every query here ends in `ORDER BY id`.

## Related

- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- [How do I replace specific values such as 'N/A' with null?](../55-replace-values-with-null/page.md) (rank 55)
- How do I remove duplicate rows? (rank 13)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
