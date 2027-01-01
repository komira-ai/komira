# How do I compare each row with the previous row (lag, lead, change)?

Find each row's previous step with `join_where` of the frame and a renamed copy of it, keep the nearest with `group_by("t").agg(col("o_t").max())`, and join its value back with `how="left"`. polars' `shift` is not in the Mojo package yet, so this page is partial.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- The previous row of a step is the largest step below it, the next row the smallest above it. The first row has no previous row and the last no next one: the left joins give NULL there, as SQL's `lag` and `lead` do, and a change from NULL is NULL.
- The steps need not be consecutive, and their order comes from `t`, not from the file: a frame has no row order of its own.
- The percent rounds half up with integers alone, `(200 * change + prev) // (2 * prev)`: the package computes `//` as a floor, but has no `/` and no `round` (komira-ai/komira#3075 names `round`). It differs from SQL's `round`, which rounds halves away from zero, only for a negative change of exactly half a percent.
- `when(...).then(...).otherwise(...)` names the direction; the first row, whose `prev` is NULL, takes the first arm.
- What is missing is a shift: `col("sales").shift(1)` (lag), `shift(-1)` (lead) and `diff()` have no Mojo counterpart (komira-ai/komira#3106). The self-joins compare every pair of rows, so their work grows with the square of the row count. There is no probe beside this page, because a probe must compile and a call of a method the package does not have does not.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48, partial)
- [How do I compute a rolling average?](../76-compute-rolling-average/page.md) (rank 76, partial)
