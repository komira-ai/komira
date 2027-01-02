# How do I convert a column to numbers, turning bad values into null?

Keep each value that matches a number's pattern (`regexp_full_match`) and an empty string for the rest, write the result to a file with `COPY`, and read that file back: `read_csv` reads the column as numbers, with NULL in the empty fields.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- This form is partial: it converts plain integer and decimal spellings, through a file, and leaves the one-query conversion and DuckDB's other number spellings (such as `1e3`) undone.
- So the example converts through a file: the `CASE` keeps the text of a value that matches the pattern and writes an empty string for the rest, and `read_csv` infers the new file's `count` as `BIGINT` and its `level` as `DOUBLE`, an empty field as NULL. The `CASE` needs its `ELSE ''`: a `CASE` over text with no `ELSE` (a NULL `ELSE`) is refused by name today, and so is `NULLIF` over text.
- The patterns take an optional sign, digits and, for `level`, an optional point with digits. Widen them if your data spells numbers another way, such as `1e3` or ` 7` with a space.
- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'readings.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (5). Because `oops` and `n/a` are not numbers, `read_csv` reads `count` and `level` as text, and sensor d's empty fields as NULL.
- `sum` and `avg` skip the NULLs: the count sum is 22 and the mean of 12.5, 7 and 3.25 is 7.58.
- A `DOUBLE` value prints as `7.0`, so the example prints `level` and the mean in hundredths, `CAST(round(x * 100) AS BIGINT)`. The mean is rounded in an outer query: a cast around an aggregate (`CAST(round(avg(level) * 100) AS BIGINT)`) is refused by name today.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- How do I replace specific values such as 'N/A' with null? (rank 55)
- How do I validate data: nulls, uniqueness, ranges? (rank 59)
