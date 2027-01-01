# How do I add a new column computed from other columns?

Write the column as an expression with a name, `(col("qty") + col("spare")).alias("stock")`, in `select`, or in `with_columns` to keep every other column.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The program builds a polars-shaped `LazyFrame`; the package takes no SQL text.
- `+`, `-` and `*` compute over int64 and float64 columns: two ints give an int, and a float beside an int gives a float, so `price * qty` is a float column and `24.0` prints with its `.0`.
- The frame has no `/` yet. `//` divides and floors, as Python's does, and gives an int over two ints; for a fraction, make the value a float with `cast("float64")` and multiply, as the `half` column does.
- `with_columns` keeps every column of the frame, replaces one of the same name in place and adds the others at the end. The next verb reads the new column, so `doubled` is computed from `stock`.
- An expression's name is its leftmost column's unless `alias` gives one, so two expressions over `qty` in one `select` need an `alias` each: two outputs of one name are refused (`NAME_DUPLICATED`).

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- How do I change a column's data type? (rank 12, no Mojo page yet)
- How do I apply a function to every value in a column? (rank 17, no Mojo page yet)
