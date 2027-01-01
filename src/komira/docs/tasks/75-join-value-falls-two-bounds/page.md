# How do I join where a value falls between two bounds?

Join the two frames with `join_where` and give it the range as conditions: `col("reading").is_between(col("lo"), col("hi"))` keeps each reading with the band whose bounds contain its value.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs its two joins and compares what they print with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library.
- `is_between` keeps both ends, so reading 19 matches the `mid` band (10 to 19). The second frame gives two conditions, `>=` the lower bound and `<` the upper one, to leave the upper bound out; `is_between(..., closed="left")` says the same.
- A reading that falls in no band (id 5) has no match, so `join_where` drops it. If bands overlap, a reading matches every band that contains it and appears once for each.
- `join_where` is a cross join under a filter of its conditions, so it compares every reading with every band: fine for a small lookup table such as bands, slow when both sides are large.
- A join gives its rows in no order; `sort("id")` gives them one.

## Related

- [How do I cross join two tables?](../71-cross-join-two-tables/page.md) (rank 71)
- How do I match each row to the nearest earlier timestamp (as-of join)? (rank 72, gap; no page yet)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
