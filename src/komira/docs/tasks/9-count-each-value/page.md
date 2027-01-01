# How do I count how many times each value appears?

Group by the column and count the rows of each group: `group_by("city").agg(komira.len().alias("n"))`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `komira.len()` counts the rows of each group, as polars' `pl.len()`; its name is `len` unless `alias` gives another. `col("city").count()` would count the values that are not NULL instead. `import komira` and `komira.len()` keep Mojo's own `len` usable; `from komira import len` hides it.
- A group's rows come in no order. The second frame lists the most common value first: `n` downwards and `city` upwards, two directions, which one `sort` does not take yet, so `n` is ranked from the top into a column to sort by (see [rank 8](../8-sort-rows-by-columns/page.md)).
- There is no `value_counts` or `n_unique` in the Mojo package: the count of distinct values is the row count of the column after `unique()`.

## Related

- How do I group by a column and sum another column? (rank 4, no Mojo page yet)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- [How do I compute several aggregates at once with named outputs?](../25-compute-aggregates-once-named-outputs/page.md) (rank 25)
