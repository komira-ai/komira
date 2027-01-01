# How do I reshape long data to wide?

Group by the row key and give each new column an aggregate of the values of its key alone: `group_by("name").agg(when(col("quarter") == "q1").then(col("score")).otherwise(None).max().alias("q1"), ...)`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- `otherwise(None)` leaves the values of the other keys NULL, and `max()` skips NULLs, so a name with no row for a quarter gets NULL, as SQL's `PIVOT` gives, and a name with two rows for one quarter gets the larger value.
- The aggregate says what two rows of one cell become: `max` keeps one of them, `sum` adds them, as the second table does with Cy's two q2 scores.
- A `sum` of no values is 0, as in polars, so in the second table a pair that never occurs, and q4, a listed quarter that no row has, are 0, where SQL's `PIVOT` gives NULL. [How do I make a pivot table?](../51-make-pivot-table/page.md) keeps the sum where a count is not 0, for NULL there.
- The new columns are the quarters the program lists. polars' `pivot(on, index=..., values=..., aggregate_function=...)` is not in the Mojo package; the conditional aggregates give the same table for the columns listed.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51)
- [How do I melt (unpivot) wide data to long?](../52-melt-wide-data-long/page.md) (rank 52)
- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
