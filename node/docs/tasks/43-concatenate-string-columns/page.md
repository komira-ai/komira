# How do I concatenate string columns?

Call `concat` on the columns and the text between them, or `concat_ws` with a separator, in the SQL text you pass to `s.sql(...)`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- This form is partial: the `||` operator, the spelling most SQL uses, is refused by name today (`probe_pipe_operator.ts` holds the refusal). DuckDB's `a || b` is NULL when either side is NULL, and the engine cannot yet return a NULL string to do the same (komira-ai/komira#2373). `concat` gives the same answer wherever no value is NULL.
- The CSV file is read in the query, with `read_csv('people.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- Bo's middle initial is an empty field in the CSV text, which `read_csv` reads as NULL.
- `concat` joins its arguments as they are and skips a NULL one. `concat_ws(sep, ...)` puts `sep` between the values and skips a NULL one together with its separator, so Bo's name has one space, not two.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY`.

## Related

- How do I filter rows where a text column contains a substring? (rank 41)
- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44)
