# How do I join two tables on a key?

Join one frame to the other with `orders.join(customers, on="customer_id")`, and `how="left"` to keep the rows that find no match.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `how` is `"inner"` (the default), `"left"`, `"right"`, `"full"`, `"semi"`, `"anti"` or `"cross"`. Keys named differently on the two sides take `left_on=` and `right_on=`, and several keys a list: `on=["id", "day"]`.
- Order 13 has customer 4, whom the customers file does not list: the inner join drops it, and the left join keeps it with a NULL name. A NULL key matches nothing.
- The columns are polars': this frame's, then the other's. An inner or left join keeps one key column, and a name both frames have besides the key, `city` here, takes the suffix `_right` on the other frame's side, or the one `suffix=` gives. `alias` gives each its own name.
- A join gives its rows in no order; `sort("order_id")` gives them one.

## Related

- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I join where a value falls between two bounds?](../75-join-value-falls-two-bounds/page.md) (rank 75)
