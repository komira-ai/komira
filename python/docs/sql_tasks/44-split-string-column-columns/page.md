# How do I split a string column into several columns?

Take each part with its own `regexp_extract`, one capture group of the same pattern per column.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- This form is partial: it splits with a pattern, not on a separator. `split_part(s, ' ', 2)`, which DuckDB defines over a list subscript (`string_split(s, ' ')[2]`), is refused by name today (`probe_split_part.sql` holds the refusal), and so is the subscript itself: the engine has no expression that indexes a list yet (komira-ai/komira#2375). `string_split` alone works, and gives the pieces as one list per row.
- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.csv' (FORMAT csv, HEADER true)` writes the file and answers one column, `Count`, with the number of rows it wrote (3).
- `regexp_extract(s, pattern, group)` gives the text that capture group `group` matched, and `''` when the pattern does not match or the group matched nothing. In `^(\S+) ?(.*)$` group 1 is the first run of non-space characters and group 2 is everything after the space that follows it, so a name of three words puts the last two in `last`.
- Cy has one name only, so its `last` is the empty string, printed as a blank cell.
- Every value the example prints is an integer or a string.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY`.

## Related

- How do I filter rows where a text column contains a substring? (rank 41)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42)
- [How do I concatenate string columns?](../43-concatenate-string-columns/page.md) (rank 43)
