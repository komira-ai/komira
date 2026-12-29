# How do I split a string column into several columns?

Take each part with its own `col("full_name").str.extract(pattern, group)`, one capture group of the same pattern per column.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The pattern is written `\\S` in the TypeScript string, which is `\S` to the regular expression.
- `str.extract(pattern, group)` gives the text that capture group `group` matched, null where the pattern does not match, and `''` where the group took no part in the match. In `^(\S+) ?(.*)$` group 1 is the first run of non-space characters and group 2 is everything after the space that follows it, so a name of three words puts the last two in `last`.
- This form splits with a pattern, not on a separator. `str.split(' ')` cuts at a separator and gives the pieces as one list per row.
- Cy has one name only, so its `last` is the empty string, printed as nothing between two tabs.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the frame sorts them, so the frame is sorted by `id`.

## Related

- How do I filter rows where a text column contains a substring? (rank 41)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42)
- [How do I concatenate string columns?](../43-concatenate-string-columns/page.md) (rank 43)
