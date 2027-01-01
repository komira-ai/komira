# How do I add a column with if/else (case when) logic?

Add it with `with_columns(when(...).then(...).when(...).then(...).otherwise(...).alias("size"))`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- The first branch whose condition is true gives the value; a row no branch holds for gets the `otherwise` value.
- A comparison with a NULL is not true, so a missing amount falls through to the next branch: the first frame names it with a `col("amount").is_null()` branch, and the second, without one, gives order 5 `small`. `then(None)` gives NULL.
- The values are numbers or strings, literals or expressions, as the discount column shows; strings beside numbers, and a Boolean value, are refused.
- Rows come in no promised order unless the frame sorts them, so each frame ends in `sort`.

## Related

- [How do I filter rows where a value is in a list?](../29-filter-rows-value-list/page.md) (rank 29)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3)
- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
