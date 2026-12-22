# How do I split a string column into several columns?

Take each part with its own `regexp_extract`, one capture group of the same pattern per column.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- This form is partial: it splits with a pattern, not on a separator. `split_part(s, ' ', 2)`, which DuckDB defines over a list subscript (`string_split(s, ' ')[2]`), is refused by name today (`probe_split_part.sql` holds the refusal), and so is the subscript itself: the engine has no expression that indexes a list yet (komira-ai/komira#2375). `string_split` alone works, and gives the pieces as one list per row.
- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'people.csv' (FORMAT csv, HEADER true)` writes the file and answers one column, `Count`, with the number of rows it wrote (3).
- `regexp_extract(s, pattern, group)` gives the text that capture group `group` matched, and `''` when the pattern does not match or the group matched nothing. In `^(\S+) ?(.*)$` group 1 is the first run of non-space characters and group 2 is everything after the space that follows it, so a name of three words puts the last two in `last`.
- Cy has one name only, so its `last` is the empty string, printed as nothing between two tabs.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY`.

## Related

- How do I filter rows where a text column contains a substring? (rank 41)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42)
- [How do I concatenate string columns?](../43-concatenate-string-columns/page.md) (rank 43)
