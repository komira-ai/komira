# How do I extract part of a string with a regex?

`col("contact").str.extract(pattern, group)` returns the text of one capture group of a regular expression.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv('contacts.csv')`.
- A string the pattern does not match gives null, as in polars: row 3 shows it in `name` and `domain`. The example turns it into an empty string with `fillNull(lit(""))`, which prints as an empty cell; without it the cell prints `NULL`.
- `group` is an integer: 1 is the first pair of parentheses, and 0 is the whole match. A pattern is a string or a `RegExp`; in a string a backslash is written twice, and `[.]` matches a dot without one.
- `str.contains(pattern)` is true when the pattern matches anywhere in the text, so it keeps the matching rows in `filter`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the frame sorts them, so every frame that returns more than one row ends in `sort`.

## Related

- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41)
- How do I lowercase, trim and replace text in a column? (rank 42)
- How do I split a string column into several columns? (rank 44)
