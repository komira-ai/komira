# How do I lowercase, trim and replace text in a column?

Call `str.toLowerCase()`, `str.stripChars()` and `str.replaceAll(...)` on the column; they chain, so one expression does all three: `col("name").str.stripChars().str.toLowerCase().str.replaceAll("-", " ", true)`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `scanCsv` reads the file when the frame is collected, with `collect()`, on the default session.
- The quotes around `"  Ana SMITH "` and `" cy   LEE"` in the CSV text keep the spaces at their ends in the values.
- `str.stripChars()` takes the whitespace off both ends of a value and leaves the ones inside, as the second frame shows: `' cy   LEE'` keeps its three inner spaces. `str.stripCharsStart()` and `str.stripCharsEnd()` take it off one end only; given a text, `stripChars(characters)` takes off those characters instead.
- `str.replaceAll(pattern, value, literal)` replaces every occurrence; with `literal` true, as here, `pattern` is plain text, and without it a pattern is a regular expression. `str.replace` replaces the first one. `str.toLowerCase()` and `str.toUpperCase()` change the case of every letter.
- `str.lenChars()` counts characters, so the lengths include the spaces.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the frame sorts them, so each frame sorts by `id` before it selects.

## Related

- How do I filter rows where a text column contains a substring? (rank 41)
- [How do I concatenate string columns?](../43-concatenate-string-columns/page.md) (rank 43)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44)
