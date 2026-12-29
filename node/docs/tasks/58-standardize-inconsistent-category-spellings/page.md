# How do I standardize inconsistent category spellings?

Trim and lower-case the column with `col('category').str.stripChars().str.toLowerCase()`, then map the remaining misspellings with a lookup table joined in or with `when(...).then(...).otherwise(...)`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are scanned with `scanCsv('sales.csv', { session: s })` and `scanCsv('fixes.csv', { session: s })`; a frame joins only frames of one session.
- The quotes around `"  books"` and `"BOOKS "` in the CSV text keep the spaces at their ends in the values.
- The first frame shows the spellings as they are, each between brackets so that its spaces show: eight values for three categories.
- `str.stripChars()` removes the whitespace at both ends and `str.toLowerCase()` fixes the case, so `Books`, `  books` and `BOOKS ` become `books` and group together.
- A lookup table (`fixes.csv`, joined with `join(..., { how: 'left', leftOn, rightOn })` and `coalesce`) turns known misspellings into the right value and leaves every other value as cleaned; `when(...).then(...).otherwise(...)` does the same for a few fixes. A text value is written `lit('toys')`, since a string operand of a frame is a column name.
- The `sum()` of an integer column is a 64-bit integer, and both the Python lines and the TypeScript lines print it as its digits.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV, and `count()`, is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the frame sorts them, so every frame ends in `sort`.

## Related

- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42)
- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57)
- How do I replace specific values such as 'N/A' with null? (rank 55)
