# How do I concatenate string columns?

Add them with `+`: `col("first") + " " + col("last")` joins two columns with a space between.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- `+` of two strings, or of a string and a literal on either side, joins them. A number is made a string first with `cast("string")`, as the `label` column does: `+` of a string and a number is refused when the frame is collected (`EXPRESSION_UNSUPPORTED`).
- `+` gives NULL when either side is NULL, as SQL's `||` does: Bo has no middle initial, so his whole name in the second table is NULL.
- To skip a missing part with its separator, as SQL's `concat_ws` does, join the separator to the part first, `" " + col("middle")`, which is NULL where the part is, and make that empty with `fill_null("")`, as the third table does.
- polars' `concat_str([...], separator=..., ignore_nulls=...)` is not in the Mojo package: write the same with `+` and `fill_null` as above.
- The CSV reader reads an empty field as NULL.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- [How do I lowercase, trim and replace text in a column?](../42-lowercase-trim-replace-text-column/page.md) (rank 42, partial)
- How do I split a string column into several columns? (rank 44, no Mojo page yet)
- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
