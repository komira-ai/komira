# How do I filter rows where a text column contains a substring?

Filter in the SQL text with `LIKE '%text%'` (`ILIKE` to ignore case), or with `contains(column, 'text')`, which takes the text literally.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('products.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- In `LIKE`, `%` matches any run of text and `_` one character; `contains(name, 'text')` and `starts_with(name, 'text')` take the text literally, so `(` and `.` need no escaping.
- `LIKE` is case-sensitive, so `'%Widget%'` misses `blue widget`; `ILIKE` matches it.
- `LIKE` reads `%` and `_` in its pattern as wildcards, so to find a text that holds them, use `contains()`, which takes it literally.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I filter rows where a value is in a list?](../29-filter-rows-value-list/page.md) (rank 29)
- [How do I extract part of a string with a regex?](../40-extract-part-string-regex/page.md) (rank 40)
- How do I lowercase, trim and replace text in a column? (rank 42)
