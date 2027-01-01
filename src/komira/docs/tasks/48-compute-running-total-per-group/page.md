# How do I compute a running total per group?

Pair each row with the rows of its group that come up to it, with `join_where` of the frame and a renamed copy of it, and sum the paired amounts per row with `group_by(...).agg(...)`. polars' `cum_sum().over(...)` is not in the Mojo package yet, so this page is partial.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- `join_where` pairs every row of one frame with every row of the other for which every condition holds; here the second frame is the same rows under other names, so the conditions can name both sides. The pairs of a row are the rows of its store on an earlier day, and the rows of the same day whose amount is not larger: amount breaks the tie between south's two day-2 rows, so each running total is fixed.
- `group_by("store", "day", "amount")` then gives one row per input row, with the sum of its pairs. That holds only while no two rows are equal in every key column: two such rows would be one group, with each other's amounts paired twice. Give the file a column that tells the rows apart if two can be equal.
- A row whose amount is NULL comes last on its day, as in SQL's ascending order: the tie condition holds where the amount is not larger, or where the row's own amount is NULL (`col("amount").is_null()`). So north's day-4 row pairs with itself and the rows before it, and its running total is 60, as SQL's `SUM(...) OVER` gives; a row with no pair would leave the inner join.
- Pairing with the rows up to the day alone, as the second table does, gives both of south's day-2 rows the total through day 2, as SQL's window does without `ROWS`.
- What is missing is a running window: polars' `col("amount").cum_sum().over("store", order_by="day")` has no Mojo counterpart (komira-ai/komira#3092). The self-join compares every pair of rows within a store, so its work grows with the square of a store's rows. There is no probe beside this page, because a probe must compile and a call of a method the package does not have does not.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- [How do I get the top N rows per group?](../47-get-top-n-rows-per-group/page.md) (rank 47)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
- [How do I compute each row's percent of its group total?](../50-percent-of-group-total/page.md) (rank 50, partial)
- [How do I join where a value falls between two bounds?](../75-join-value-falls-two-bounds/page.md) (rank 75)
