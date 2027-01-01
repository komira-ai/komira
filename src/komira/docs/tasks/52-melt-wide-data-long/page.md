# How do I melt (unpivot) wide data to long?

Select each wide column as one frame of the same three columns, the row key, the column's name as a literal and its value, and stack the frames with `concat`: `concat([scores.select(col("name"), lit("q1").alias("quarter"), col("q1").alias("score")), ...])`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- Each part has the same column names in the same order and of the same types, as `concat` requires: `lit("q1")` is a String column of one value on every row, and the value columns are all Int64.
- A missing value stays a row with a NULL score, as the second table shows. `drop_nulls("score")` drops those rows, as the first table does, which is what SQL's `UNPIVOT` gives without `INCLUDE NULLS`.
- The label is any text, and a column left out of the stack, q3 in the third table, stays a column, repeated on each row of its name.
- polars' `unpivot(on, index=..., variable_name=..., value_name=...)` is not in the Mojo package. The `concat` of one `select` per column gives the same rows for the columns listed.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18)
