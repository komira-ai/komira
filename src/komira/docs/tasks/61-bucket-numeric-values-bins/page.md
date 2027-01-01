# How do I bucket numeric values into bins?

For bins of your own edges, pick a label with `when(score >= 90).then("A").when(score >= 70).then("B").otherwise("C")`; for bins of equal width, `score // 20 * 20` is the lower edge of each value's bin.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `when` tests its conditions in order and the first true one gives the value, so the highest edge comes first. Each bin holds its lower edge and not its upper one: a score of 70 is a B, 90 an A.
- A NULL score makes no comparison true, so it falls to `otherwise`; add `.when(score.is_null()).then(None)` first to keep it NULL (see [rank 30](../30-add-column-if-else-logic/page.md)).
- `//` and `%` floor as Python's do, so `score // 20 * 20` and `score - score % 20` are the same edge, for negative values too.
- Group by the edge and count with `komira.len()` to get how many values fall in each bin; a bin with no values has no row. The label of a bin is built from its edge: `cast("string")` and `+` join text.
- There is no `cut` or `qcut` in the Mojo package: `when` and `//` are how it bins.

## Related

- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
