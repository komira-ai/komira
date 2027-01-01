# How do I drop rows with missing values?

`drop_nulls()` drops the rows with a NULL in any column, and `drop_nulls("score")` or `drop_nulls(["name", "city"])` those with one in the columns named.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The program builds a polars-shaped `LazyFrame`; the package takes no SQL text.
- An empty field of the CSV file reads as NULL. A NaN is a float value, not NULL, so `drop_nulls` keeps it.
- `drop_nulls` keeps a row only when every column it tests has a value. To keep a row that has a value in at least one column, filter with `is_not_null()` joined by `|`, as the last frame does.
- An empty list, `drop_nulls(List[String]())`, tests no column and keeps every row.
- Rows come back in no promised order unless the frame is sorted, so every frame ends in `sort("id")`.

## Related

- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- How do I replace specific values such as 'N/A' with null? (rank 55, no Mojo page yet)
- How do I remove duplicate rows? (rank 13, no Mojo page yet)
- How do I validate data: nulls, uniqueness, ranges? (rank 59, no Mojo page yet)
