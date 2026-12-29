# How do I join where a value falls between two bounds?

Put the range in the join's `ON`: `JOIN read_csv('bands.csv') AS b ON r.reading BETWEEN b.lo AND b.hi` pairs each row with the row whose bounds contain its value.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The two input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (5 and 3). The row order in a CSV file does not matter here, because both joins end in `ORDER BY`.
- The CSV files are read in the query, with `read_csv('<file>')`.
- Every value the example prints is an integer or a string.
- `BETWEEN lo AND hi` keeps both ends, so reading 19 matches the `mid` band (10 to 19). Write the two comparisons to exclude an end, as the second query does.
- A reading that falls in no band (id 5) has no match, so an inner join drops it. If bands overlap, a reading matches every band that contains it and appears once for each.
- An inner `JOIN ... ON` with a range is bound as a cross join filtered by the condition, so it compares every reading with every band: fine for a small lookup table such as bands, slow when both sides are large.
- A `LEFT`, `RIGHT` or `FULL` join whose `ON` has no equality (`ON r.reading BETWEEN b.lo AND b.hi`) is refused by name today. Add an equality on a shared key if there is one, or use the inner join.

## Related

- [How do I cross join two tables?](../71-cross-join-two-tables/page.md) (rank 71)
- How do I match each row to the nearest earlier timestamp (as-of join)? (rank 72, gap; no page yet)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
