# How do I cross-tabulate two columns?

Group by the first column and count, in one column per value of the second, the rows of that value: `group_by("team").agg(when(col("priority") == "high").then(1).otherwise(None).count().alias("high"), ...)`. The long form, one row per pair that occurs, is `group_by("team", "priority").agg(komira.len())`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- `count()` counts the values that are not NULL, and `otherwise(None)` makes the rows of the other values NULL, so each column counts its own value's rows and a pair that never occurs counts 0.
- `komira.len()` counts every row of the group, the team's total. `len` is polars' name, so the example imports `komira` and calls `komira.len()`, which keeps Mojo's own `len`.
- The wide table's columns are the values the program lists. pandas' `crosstab` and polars' `pivot` find them from the data and are not in the Mojo package; the long form needs no list, and holds the same counts for the pairs that occur.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- How do I count rows per group? (rank 35, no Mojo page yet)
