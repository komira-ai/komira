# How do I compute each row's percent of its group total?

Put the group total beside each row with `col("amount").sum().over("region")`, then divide. The Mojo package has no `round` and no true division `/` yet, so the example rounds with integers and this page is partial.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- `sum()` inside `over("region")` is the total of the row's region, beside every row of it; `sum()` beside the rows with no `over` is the total of the whole frame, as the third table does.
- The window is a column of its own first, `total` (or `grand`), and the percent reads it in a later `with_columns` or `select`.
- The package computes `+`, `-`, `*`, `//` and `%`, but not `/`, and has no `round` (komira-ai/komira#3075 names both). So the example rounds half up with integers alone, `(200 * amount + total) // (2 * total)`, which is the percent rounded to a whole number for amounts that are not negative. There is no probe beside this page, because a probe must compile and a call of an operator or a method the package does not have does not.
- One decimal is the percent in tenths, `(2000 * amount + total) // (2 * total)`, written as text with `cast("string")` and `+`, with a point before its last digit.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48, partial)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
