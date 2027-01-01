# How do I join many tables in one query?

Chain one `join` per extra frame: `orders.join(customers, on="customer_id").join(products, on="product_id").join(regions, on="region_id")`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; it passes no SQL text.
- Each join's key must be a column of the frame built so far: `region_id` comes in with the customers, so the regions join after them.
- The chain is one lazy frame: nothing is read until `collect`, and the engine runs the joins as one plan.
- The joined frame takes any other verb: `group_by(...).agg(...)` sums the units per region and product.
- A name two frames share besides the key takes the suffix `_right`, or the one `suffix=` gives; give the frames distinct names, or `select` with `alias`, to keep the output clear.
- Each join here is inner, so an order whose customer, product or region is missing leaves the result; `how="left"` keeps it with NULLs.
- A join gives its rows in no order; `sort` gives them one.

## Related

- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
