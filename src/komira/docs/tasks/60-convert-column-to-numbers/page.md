# How do I convert a column to numbers, turning bad values into null?

Cast the text column with `strict=False`: `col("count").cast("int64", strict=False)` (or `"float64"`) makes every value that is not a number NULL.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- This page shows part of the task: the program names the type to convert to, and an `int64` cast of text reads more than polars does (below). A conversion that reads the column and picks `int64` or `float64` from its values, as pandas' `to_numeric(errors="coerce")` does, is not in komira yet: komira-ai/komira#2402.
- A column with a value that is not a number, `oops` or `n/a`, reads from the CSV file as text, and so does the whole column; an empty field is NULL. The first table shows the columns as read.
- As a `float64`, the cast reads text as polars does: `7` is 7.0, `2.5` is 2.5 and `1e3` is 1000.0, as the last table shows. As an `int64`, polars reads digits with a sign and nothing else, so `2.5` and `1e3` are NULL; the Mojo package gives 3 and 1000 for them today (komira-ai/komira#3111), so the example casts only whole numbers to `int64`. `probe_fraction_as_int.mojo` beside this page casts the two and must fail with the line in `probe_fraction_as_int.error.txt`; the day the cast gives NULL, its check goes red, and the page and the catalogue record change with it.
- The converted columns are numbers, so they aggregate: `sum` and `mean` skip the NULLs.
- Without `strict=False`, a value that is not a number fails the query, and the error names the value and the type.
- Rows come in no promised order unless the frame sorts them, so each frame that prints several rows ends in `sort("sensor")`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- How do I replace specific values such as 'N/A' with null? (rank 55, no Mojo page yet)
- How do I validate data: nulls, uniqueness, ranges? (rank 59, no Mojo page yet)
