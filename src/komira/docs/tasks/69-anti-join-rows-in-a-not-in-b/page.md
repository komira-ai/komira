# How do I find rows in A that are not in B (anti-join)?

Join with `how="anti"`: `customers.join(orders, left_on="id", right_on="customer_id", how="anti")` keeps the customers that no order names.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; it passes no SQL text.
- An anti join keeps this frame's columns only, and each of its rows at most once, however many rows of the other frame there are. `how="semi"` keeps the other rows: the customers that have an order, once each.
- A left join kept where the other side's column is NULL, `filter(col("order_id").is_null())`, finds the same rows; test a column of the other frame that is never NULL there and is not its key, such as `order_id`: a left join keeps one copy of the key, this frame's.
- A NULL key matches nothing, so order 14, which has no customer, is kept by the anti join of the orders against the customers.
- SQL's `NOT IN` over a list that holds a NULL keeps no row; an anti join has no such trap, and the Mojo package has no `is_in` yet.
- Keys named the same on both sides take `on="id"`; several keys take a list.
- A join gives its rows in no order; `sort` gives them one.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I compare two datasets and show the differences?](../70-compare-two-datasets-show-differences/page.md) (rank 70)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
