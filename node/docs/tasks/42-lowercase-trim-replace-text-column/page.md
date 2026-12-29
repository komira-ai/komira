# How do I lowercase, trim and replace text in a column?

Call `lower`, `trim` and `replace` on the column in the SQL text you pass to `s.sql(...)`; they nest, so one expression does all three.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('people.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The quotes around `"  Ana SMITH "` and `" cy   LEE"` in the CSV text keep the spaces at their ends in the values.
- The pandas-shaped `.str.lower()` and `.str.replace()` of the Python example have no counterpart in this package, so the example shows only the SQL.
- `trim(s)` takes the spaces off both ends of a value and leaves the ones inside, as the second query shows: `' cy   LEE'` keeps its three inner spaces. `ltrim` and `rtrim` take them off one end only. With a second argument, `trim(s, chars)`, `ltrim(s, chars)` and `rtrim(s, chars)` take off any of the characters of `chars` instead of spaces, as DuckDB does.
- `replace(s, from, to)` replaces every occurrence of `from`, and matches it as plain text, not as a pattern. `lower` and `upper` change the case of every letter.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY`.

## Related

- How do I filter rows where a text column contains a substring? (rank 41)
- [How do I concatenate string columns?](../43-concatenate-string-columns/page.md) (rank 43)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44)
