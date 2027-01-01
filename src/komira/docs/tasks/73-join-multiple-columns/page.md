# How do I join on multiple columns?

Give `join` a list of keys: `sales.join(prices, ["region", "product"])` matches a row where every key is equal.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; it passes no SQL text.
- An inner or left join keeps one copy of each key, under this frame's names.
- Keys named differently on the two sides go in `left_on` and `right_on`, two lists of the same length matched pair by pair; keys of two lengths are refused. Each pair's two columns must have the same type.
- `how="left"` keeps every row of this frame, with NULL where the other frame has no match: west pear's price.
- Joining on fewer keys than the row is identified by multiplies rows: on product alone each sale matches every region's price for it, 8 rows where the two-key join has 3.
- A NULL in any key matches nothing.
- A join gives its rows in no order; `sort` gives them one.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
