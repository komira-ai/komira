# How do I count rows per group?

Group by the keys and count the rows of each group: `group_by("region").agg(komira.len().alias("orders"))`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `komira.len()` counts the rows of each group, as polars' `pl.len()`, and `col("amount").count()` counts the values that are not NULL: west has 3 rows and 2 amounts. `import komira` and `komira.len()` keep Mojo's own `len` usable; `from komira import len` hides it.
- polars' `group_by(...).len()` is not in the Mojo package; `agg(komira.len())` gives the same count under the name `alias` gives.
- Rows whose key is NULL form a group of their own, as in polars. `sort` puts the NULL key first unless `nulls_last=True`.
- A group's rows come in no order. To list the busiest first, `orders` downwards and `region` upwards, the count is ranked from the top into a column to sort by (see [rank 8](../8-sort-rows-by-columns/page.md)); `head(2)` then keeps the first two.
- `group_by("region", "customer")` counts each pair that occurs; a pair with no rows has no row.

## Related

- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
