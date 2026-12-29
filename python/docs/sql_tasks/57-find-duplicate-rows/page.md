# How do I find (not drop) duplicate rows?

Group by the columns that define a duplicate and keep the groups with `count(*) > 1`, or put a window count on every row and filter on it; `row_number()` keeps only the extra copies.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (6).
- The first query lists each duplicated key with how many rows share it. The third keeps every row of a duplicated group; the fourth numbers the rows of a group with `row_number()` and keeps only the later copies, so the first row of each group is not reported.
- Name the columns of the key in `GROUP BY` / `PARTITION BY`: `email` alone finds rows 1 and 3 as duplicates, while `name, email` together does not, as the second query shows.
- A window function cannot be filtered in the `WHERE` of its own `SELECT`, so the window count and the row number are computed in a subquery and filtered outside it.
- `GROUP BY` puts every row whose key is NULL in one group, so rows with no email are reported as duplicates of each other; add `WHERE email IS NOT NULL` to leave them out.
- A bare `NULL` in a `SELECT` list is refused by name today: komira's SQL has a typed NULL for an integer or a float column only, so the example's file holds no missing text value.
- Every value the example prints is an integer or a string.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
- [How do I standardize inconsistent category spellings?](../58-standardize-inconsistent-category-spellings/page.md) (rank 58)
