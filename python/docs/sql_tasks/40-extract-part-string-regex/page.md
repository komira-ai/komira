# How do I extract part of a string with a regex?

`regexp_extract(text, pattern, group)` returns the text of one capture group of a regular expression.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- A string the pattern does not match gives an empty string `''`, as in DuckDB, where pandas gives `NaN`: row 3 shows it in `name` and `domain`. `nullif(..., '')`, which would turn it into `NULL`, is refused today for a text column, so the example prints `contact` after the parts, where an empty value is easy to see.
- `group` is an integer literal: 1 is the first pair of parentheses, and 0 (or leaving it out) is the whole match. The pattern is a string literal too. To ignore case, pass DuckDB's option letter `'i'` as a fourth argument.
- `regexp_matches(text, pattern)` is true when the pattern matches anywhere in the text, so it keeps the matching rows in `WHERE`. `[.]` matches a dot itself.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41)
- How do I lowercase, trim and replace text in a column? (rank 42)
- How do I split a string column into several columns? (rank 44)
