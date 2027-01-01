# How do I validate data: nulls, uniqueness, ranges?

Count, for each rule, the rows that break it: `people.filter(col("age").is_null()).select(komira.len().alias("bad"))`, with the rule's name added by `with_columns(lit("age is null").alias("rule"))`, one frame per rule stacked with `concat`, where 0 means the rule holds. The same filters give the offending rows themselves.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- `komira.len()` of a frame with no rows is 0, so a rule that holds still gives its row, as name is null does.
- `col("age").is_between(0, 120)` counts both bounds as inside, so Flo's 120 passes. It is NULL for a NULL age, and `~` of NULL is NULL, which `filter` does not keep: a missing age breaks no range rule, and the nulls are counted by a rule of their own.
- Uniqueness is a count per id: the ids with more than one row are the repeated ones, and `komira.len().over("id") > 1` keeps each of their rows.
- A `select` of an aggregate beside a literal is refused, so `count_rule` in the example counts first and adds the name with `with_columns`. Each rule's frame has the same columns, `rule` and `bad`, as `concat` requires, and `when(col("bad") == 0).then("ok").otherwise("FAIL")` writes the verdict.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- [How do I find (not drop) duplicate rows?](../57-find-duplicate-rows/page.md) (rank 57)
- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- How do I convert a column to numbers, turning bad values into null? (rank 60, no Mojo page yet)
- [How do I detect outliers?](../56-detect-outliers/page.md) (rank 56, partial)
