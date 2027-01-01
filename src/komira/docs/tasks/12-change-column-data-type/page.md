# How do I change a column's data type?

Cast it in `with_columns`: `col("price").cast("float64")`, to `"int32"`, `"int64"`, `"float32"`, `"float64"` or `"string"`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- Each column of `items.ndjson` is a JSON string, so it reads as a `str` column; the casts turn text into numbers, and the last frame numbers into text and an integer into a float. The type row of each printed table shows the new types.
- `with_columns` puts a cast column in place of the one it replaces, under the same name, so the column order stays.
- A float becomes an integer by truncation, as in polars: 2.25 gives 2. SQL's `CAST` rounds instead.
- A value that does not convert, such as `"n/a"` to an integer, fails the query; with `strict=False` it is NULL.
- Another type name, a date for one, is refused when the frame is collected.

## Related

- How do I rename columns? (rank 16, no Mojo page yet)
- How do I apply a function to every value in a column? (rank 17, no Mojo page yet)
- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
