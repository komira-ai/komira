# How do I cross join two tables?

Join with `how="cross"` and no keys: `sizes.join(colors, how="cross")` pairs every size with every color.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; it passes no SQL text.
- The result has a row per pair, so its rows are the product of the two frames' rows: 3 sizes and 2 colors give 6. Keep one side small; two large frames give a very large result.
- A cross join takes no keys; giving it `on` or `left_on` is refused. Its columns are this frame's, then the other's, a name both have taking the suffix `_right`.
- If either frame has no rows, the cross join has none either, as the last table shows.
- To keep only the pairs that meet a condition, `join_where` is a cross join under a filter of its conditions.
- A join gives its rows in no order; `sort` gives them one.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I join where a value falls between two bounds?](../75-join-value-falls-two-bounds/page.md) (rank 75)
