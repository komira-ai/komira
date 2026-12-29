# How do I convert a column to numbers, turning bad values into null?

Use `col("count").cast(DataType.Int64, false)`: the second argument, `strict`, is false, so a value that is not a number becomes null instead of failing the frame.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv('readings.csv')`. A column with a value that is not a number, `oops` or `n/a`, is read as text, and so is the whole column; an empty field is null.
- `cast(DataType.Int64, false)` reads the text as polars does: `12` is 12, and a value such as `2.5` or `oops` is null. `cast(DataType.Float64, false)` reads `12.5` and `7` as doubles. With `strict` true (the default) the first such value fails `collect()` with an error that names the cast.
- The converted columns are numbers, so they aggregate: `sum` and `mean` skip the nulls. A double is a `number`, which `String` writes as `7` for `7.0`; the mean is written with `toFixed(2)`. A 64-bit integer is a `bigint`, which `String` writes without the `n`.
- Rows come back in no promised order unless the frame sorts them, so the frames that return several rows end in `sort("sensor")`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- How do I replace specific values such as 'N/A' with null? (rank 55)
- How do I validate data: nulls, uniqueness, ranges? (rank 59)
