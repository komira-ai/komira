# How do I left join and keep unmatched rows?

Join with `how="left"`: `customers.join(orders, on="customer_id", how="left")` keeps every customer, with NULL in the order columns where nothing matched.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- Bo has no order, so Bo's row has NULL `order_id` and `amount`. Order 13 is for customer 9, who is not listed: a left join keeps the rows of the left frame only, so it is left out.
- To find the unmatched rows, filter the joined frame where a column of the right side is NULL (`col("order_id").is_null()`), or join with `how="anti"`, which keeps the rows of the left frame that match nothing.
- `col("order_id").count()` counts the values that are not NULL, so a customer with no order counts 0; `komira.len()` counts the joined row and gives 1.
- `how="full"` keeps the unmatched rows of both sides; `coalesce=True` merges the two key columns into one. A NULL key matches nothing, so order 14, which has no customer, stays on its own row.
- The columns are polars': the left frame's, then the right frame's but the key. A join gives its rows in no order; `sort` gives them one, with NULLs first.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
