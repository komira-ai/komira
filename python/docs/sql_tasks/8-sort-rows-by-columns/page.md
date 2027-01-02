# How do I sort rows by one or more columns?

Name the keys in `ORDER BY`, each with `DESC` where it should run downwards: `ORDER BY team, score DESC` sorts by team, then by score from high to low within each team.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'scores.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (6). Cy's score is `NULLIF(0, 0)`, an integer NULL, so it is an empty field in the file and reads back as `NULL`; a bare `NULL` in a `SELECT` list is refused by name today. The CSV file is read in the query, with `read_csv('scores.csv')`.
- Every key has its own direction: `ORDER BY team, score DESC` sorts team upwards and score downwards, and `ORDER BY team DESC, score, name` mixes the two the other way round.
- A `NULL` sorts last in both directions. `NULLS FIRST` on a key moves the NULLs of that key to the front, as the second query does for score; `NULLS LAST` states the default.
- Rows that tie on every key come out in no promised order. Add a column that breaks the ties, as `name` is added in the second and third queries; every query here has keys that leave no ties.
- Every value the example prints is an integer or a string.

## Related

- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
- [How do I take the first or last N rows?](../65-take-first-last-n-rows/page.md) (rank 65)
- How do I get the top N rows per group? (rank 47)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
