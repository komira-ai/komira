# How do I make a pivot table?

Group by the row key and give each new column a conditional aggregate: `group_by("region").agg(when(col("product") == "pen").then(col("amount")).otherwise(0).sum().alias("pen"), ...)`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- Each listed product is one `when(...).then(...).otherwise(...)` inside the aggregate: the amount where the row is of that product, else 0 for a sum, so a pair that never occurs sums to 0, as the first table shows.
- For a count, `otherwise(None)` leaves the other products' amounts NULL, and `count()` counts the values that are not NULL, as the second table does.
- SQL's `PIVOT` gives NULL for a pair that never occurs. A `sum` of no values is 0, as in polars, so the third table aggregates the sum and the count of each product and keeps the sum where the count is not 0.
- The new columns are the products the program lists; a product it does not list, south's caps, makes no column, and south's row is all 0 or NULL.
- polars' `pivot(on=..., index=..., values=..., aggregate_function=...)` is not in the Mojo package. The conditional aggregates above give the same table for the columns listed.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I melt (unpivot) wide data to long?](../52-melt-wide-data-long/page.md) (rank 52)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54)
