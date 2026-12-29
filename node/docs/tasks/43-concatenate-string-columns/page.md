# How do I concatenate string columns?

Call `concatString(["first", "last"], " ")` on the columns, with the text to put between them, and give the result a name with `.alias("name")`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv('people.csv')`. Bo's middle initial is an empty field in the CSV text, which `scanCsv` reads as a null.
- `concatString(exprs, sep)` writes a number as text, joins the values row by row and leaves a null out together with its separator, so Bo's name has one space, not two. The result is named after the first column, so `.alias("name")` names it.
- With `ignoreNulls` false, as `concatString({ exprs, sep, ignoreNulls: false })`, a row with a null in any column is null as a whole; the example does not use it.
- A column whose type is neither a string nor a number is refused by name: cast it first.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- A frame has no promised row order unless it is sorted, so each frame ends in `sort("id")`.

## Related

- How do I filter rows where a text column contains a substring? (rank 41)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44)
