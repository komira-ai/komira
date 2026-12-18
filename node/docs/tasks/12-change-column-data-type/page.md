# How do I change a column's data type?

Cast it: `CAST(col AS type)` or `col::type`, to `INTEGER`, `BIGINT`, `REAL`, `DOUBLE` or, from an integer, `VARCHAR`. Text to a number is not served yet.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- This form is partial: it changes a number's type, and not text into a number. `CAST` from a string to `BIGINT` is refused by name today (`probe_text_to_number.ts` holds the refusal); the engine does not yet round a fractional text the way DuckDB does, so it refuses every string operand rather than answer differently. Cast a numeric column, or convert the text in TypeScript before the query.
- The CSV file is read in the query, with `read_csv('items.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `CAST(x AS type)` and `x::type` are the same cast. `INTEGER`, `BIGINT`, `REAL` and `DOUBLE` are served as targets, and `VARCHAR` from an integer or a string operand. `CAST(<float or decimal> AS VARCHAR)` is refused by name today.
- A cast from a float to an integer rounds half to even, as DuckDB does: 2.5 gives 2 and 3.5 gives 4. Check a float column before casting it down.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. A `DOUBLE` column gives a `number`, which `String` writes as `3` where the Python example prints `3.0`, so the example casts back to `BIGINT` before it prints.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- [How do I apply a function to every value in a column?](../17-apply-function-value-column/page.md) (rank 17)
