# How do I find and fill missing values?

Find missing values with `isNull()`, count them with `col("city").isNull().sum()`, and fill them with `fillNull(value)`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv("readings.csv")`, and the frame is run by `collect()`. An empty field of the file reads as a null.
- `isNull()` is a boolean per row and `sum()` adds the true ones, so it counts the missing values: 1 for city, 2 for score and 3 for qty.
- `filter(col("score").isNull())` keeps the rows whose score is missing. A comparison such as `col("score").eq(null)` is never true, so it finds nothing.
- `fillNull(value)` gives the column's value unless it is null, then `value`. A string given to `fillNull` is a text, not a column, and the integer 0 beside a float column is read as a float, so `fillNull(0)` on score is a float column.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. A float column gives a `number`, and `String` writes 8.0 as `8` and 0.0 as `0`, where the Python example prints `8.0` and `0.0`; 12.5 prints as `12.5`.
- Rows come back in no promised order unless the frame is sorted, so every frame that returns more than one row ends in `sort("id")`.

## Related

- [How do I drop rows with missing values?](../7-drop-rows-missing-values/page.md) (rank 7)
- [How do I replace specific values such as 'N/A' with null?](../55-replace-values-with-null/page.md) (rank 55)
- How do I change a column's data type? (rank 12)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
