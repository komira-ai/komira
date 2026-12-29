# How do I extract part of a string with a regex?

`regexp_extract(text, pattern, group)` returns the text of one capture group of a regular expression.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- A string the pattern does not match gives an empty string `''`, as in DuckDB, where pandas gives `NaN`: row 3 shows it in `name` and `domain`. `nullif(..., '')`, which would turn it into `NULL`, is refused today for a text column, so the example prints `contact` after the parts, where an empty value is easy to see.
- `group` is an integer literal: 1 is the first pair of parentheses, and 0 (or leaving it out) is the whole match. The pattern is a string literal too. To ignore case, pass DuckDB's option letter `'i'` as a fourth argument.
- `regexp_matches(text, pattern)` is true when the pattern matches anywhere in the text, so it keeps the matching rows in `WHERE`. `[.]` matches a dot itself.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41)
- How do I lowercase, trim and replace text in a column? (rank 42)
- How do I split a string column into several columns? (rank 44)
