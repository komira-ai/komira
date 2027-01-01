# How do I compute several aggregates at once with named outputs?

Give `group_by("region").agg(...)`, or a `select` over the whole frame, one aggregate per output, each named with `.alias("name")`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `agg` takes any number of aggregates: `sum`, `mean`, `min`, `max`, `count` (the values that are not NULL), `komira.len()` (the rows), and `median`, `std`, `var` and `quantile`. The key columns come first, then one column per aggregate, in order.
- Without `group_by`, a `select` of aggregates reduces the frame to one row.
- An aggregate keeps its input's name, so two aggregates of one column need an alias each: two outputs of one name are refused, and the program prints the refusal.
- Groups come back in no promised order: the frame ends in `sort("region")`.

## Related

- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
