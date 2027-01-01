# How do I find and fill missing values?

Find missing values with `is_null()`, count them by summing `when(col("city").is_null()).then(1).otherwise(0)`, and fill them with `fill_null(value)`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The program builds a polars-shaped `LazyFrame`; the package takes no SQL text.
- An empty field of the CSV file reads as NULL.
- `filter(col("score").is_null())` keeps the rows whose score is missing. A comparison such as `col("score") == 0` is never true for a NULL, so it cannot find one.
- `sum` adds int64 and float64 values, not Booleans, so `is_null().sum()` is refused; the example sums a 1 per NULL instead. `when` with two int literals gives an int32, which `cast("int64")` makes an int64 to sum.
- `fill_null(value)` gives the column's value unless it is NULL, then `value`. A string fills a string column; an int beside a float column takes the column's type, so `fill_null(0)` on score gives `0.0`. A fill from the neighbouring rows (`strategy=`) is refused, since a frame has no row order.
- Rows come back in no promised order unless the frame is sorted, so every frame that returns more than one row ends in `sort("id")`.

## Related

- [How do I drop rows with missing values?](../7-drop-rows-missing-values/page.md) (rank 7)
- [How do I replace specific values such as 'N/A' with null?](../55-replace-values-with-null/page.md) (rank 55, partial)
- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
