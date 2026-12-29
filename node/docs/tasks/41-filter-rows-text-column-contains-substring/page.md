# How do I filter rows where a text column contains a substring?

Filter with `col("name").str.contains("text", true)`, which takes the text literally; lower the column first with `str.toLowerCase()` to ignore case, and use `str.startsWith("text")` for the start of the text.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `scanCsv("<file>")` reads a CSV file lazily, and nothing is read until `collect()`, where the Python example reads the files with `komira.read_csv` and `pl.scan_csv`.
- `str.contains(pattern, true)` and `str.startsWith(text)` take the text literally, so `(` and `.` need no escaping. Without `true`, `contains` reads its pattern as a regular expression, where `(` and `.` mean something.
- `contains` is case-sensitive, so `"Widget"` misses `blue widget`; lowering the column with `str.toLowerCase()` and searching for `"widget"` finds it.
- `not()` on the predicate keeps the rows that do not match.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the frame is sorted, so every query that returns more than one row ends in `sort`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I filter rows where a value is in a list?](../29-filter-rows-value-list/page.md) (rank 29)
- [How do I extract part of a string with a regex?](../40-extract-part-string-regex/page.md) (rank 40)
- How do I lowercase, trim and replace text in a column? (rank 42)
