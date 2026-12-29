# How do I filter rows where a text column contains a substring?

Filter with `LIKE '%text%'` (`ILIKE` to ignore case), or with `contains(column, 'text')`, which takes the text literally.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- In `LIKE`, `%` matches any run of text and `_` one character; `contains(name, 'text')` and `starts_with(name, 'text')` take the text literally, so `(` and `.` need no escaping.
- `LIKE` is case-sensitive, so `'%Widget%'` misses `blue widget`; `ILIKE` matches it.
- `LIKE` reads `%` and `_` in its pattern as wildcards, so to find a text that holds them, use `contains()`, which takes it literally.
- A `NULL` name matches neither `LIKE` nor `NOT LIKE`, so such a row is in neither answer.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I filter rows where a value is in a list?](../29-filter-rows-value-list/page.md) (rank 29)
- [How do I extract part of a string with a regex?](../40-extract-part-string-regex/page.md) (rank 40)
- How do I lowercase, trim and replace text in a column? (rank 42)
