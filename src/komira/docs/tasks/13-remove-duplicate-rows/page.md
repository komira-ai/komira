# How do I remove duplicate rows?

Call `unique()` on the frame: it keeps one row of each set of equal rows; `unique("name")` compares only the columns named.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `unique()` compares every column, and a NULL equals a NULL here. `unique(["a", "b"])` or `unique("a")` keeps any one row of each value of those columns.
- `keep="none"` keeps only the rows that no other row equals. polars' `keep="first"` and `"last"` pick a row by row order, which a frame has none of, and are refused: to choose which row of a name stays, rank the rows, as the example does with `rank("min").over("name")`, and keep rank 1.
- The rank is computed in `with_columns` and the filter reads its column; `select` then drops it.
- The rows come out in no order; `sort` gives them one.

## Related

- [How do I drop rows with missing values?](../7-drop-rows-missing-values/page.md) (rank 7)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
