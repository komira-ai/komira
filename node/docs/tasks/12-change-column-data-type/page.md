# How do I change a column's data type?

Cast it: `col("x").cast(DataType.Int64)`, to `DataType.Int32`, `Int64`, `Float32`, `Float64` or, from an integer, `Utf8`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `scanCsv('items.csv')` reads the file lazily; nothing runs until `collect()`.
- `DataType.Int32`, `Int64`, `Float32` and `Float64` are the numeric targets, and `Utf8` (also named `String`) is the text one.
- A cast from a float to an integer drops the fraction, so 3.5 gives 3. The example rounds first with `round(0)`, which rounds half to even, so 2.5 gives 2 and 3.5 gives 4. Check a float column before casting it down.
- `toArrow()` gives an `apache-arrow` `Table`. An `Int64` column is a 64-bit integer, which a row gives as a `bigint`, and an `Int32` column a `number`; `String` writes both without an `n`. A `Float64` column gives a `number`, which `String` writes as `3` where the Python example prints `3.0`, so the example casts back to `Int64` before it prints.
- `sort("id")` comes first, before `select` drops the column, because rows come back in no promised order unless the frame sorts them.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- [How do I apply a function to every value in a column?](../17-apply-function-value-column/page.md) (rank 17)
