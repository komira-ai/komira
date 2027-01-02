# How do I melt (unpivot) wide data to long?

Use `UNPIVOT (score FOR quarter IN (q1, q2, q3))`: one row per listed column, the column's name in `quarter` and its value in `score`. `UNPIVOT INCLUDE NULLS` also keeps the rows whose value is NULL.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'scores.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (3). Bo's `q2` is `NULLIF(0, 0)`, an integer NULL, which COPY writes as an empty field and `read_csv` reads back as NULL.
- `UNPIVOT` keeps every column it does not list (`name`, and `q3` in the third statement), then adds the name column (`quarter`, holding each listed column's name, or its `AS` label) and the value column (`score`).
- `UNPIVOT` leaves out a NULL value (Bo has no `q2` row), as DuckDB does. `UNPIVOT INCLUDE NULLS (...)` keeps it as a row with a NULL score, and so does the `UNION ALL` form.
- The listed columns must be of one type: `UNPIVOT` over columns of different types is refused by name, where DuckDB would cast them to a common type. Cast them to one type first.
- The `UNPIVOT` statement, `UNPIVOT t ON c1, c2 INTO NAME n VALUE v`, is refused by name; the `UNPIVOT` clause above does the same.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY`.
- The scores are `BIGINT`; the example prints them as their digits.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
