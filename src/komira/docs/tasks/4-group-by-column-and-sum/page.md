# How do I group by a column and sum another column?

Group with `group_by("region")` and sum in `agg(col("amount").sum().alias("total"))`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The program builds a polars-shaped `LazyFrame`; the package takes no SQL text.
- `agg` gives one row per group, in no order, so the example sorts by the key before it prints.
- `sum` of a float column is a float and of an int column an int, and a group with only NULLs sums to 0, as in polars. `mean`, `min`, `max` and `count` are aggregates too.
- `komira.len()` counts the rows of each group, and `col("amount").count()` the values that are not NULL. `len` is polars' name, so the example writes `komira.len()` to keep Mojo's own `len`.
- Give each aggregate a name with `alias`: without one, an aggregate takes its column's name, and two of one name in one `agg` are refused (`NAME_DUPLICATED`).

## Related

- How do I count how many times each value appears? (rank 9, no Mojo page yet)
- How do I sort rows by one or more columns? (rank 8, no Mojo page yet)
- [How do I compute several aggregates at once with named outputs?](../25-compute-aggregates-once-named-outputs/page.md) (rank 25)
- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
