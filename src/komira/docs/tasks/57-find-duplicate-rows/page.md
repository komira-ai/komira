# How do I find (not drop) duplicate rows?

Count the rows of each key and keep the keys seen more than once, `group_by("email").agg(komira.len().alias("n")).filter(col("n") > 1)`, or keep every row of such a key with a window count, `filter(komira.len().over("email") > 1)`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- The key is the columns named: email alone finds Ana's and Bo's addresses, name and email together only Bo's.
- `komira.len().over("email")` gives every row the number of rows of its email, so the filter keeps each duplicated group whole, the first row included.
- For the extra copies only, `rank("ordinal")` inside `over("name", "email", order_by=["id"])` numbers the rows of each group by id, and the rows numbered after 1 are the copies. The rank is a column of its own first, and the filter reads it.
- `len` is polars' name, so the example imports `komira` and calls `komira.len()`, which keeps Mojo's own `len`. polars' `is_duplicated()` is not in the Mojo package; the window count gives the same rows.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
- [How do I standardize inconsistent category spellings?](../58-standardize-inconsistent-category-spellings/page.md) (rank 58)
