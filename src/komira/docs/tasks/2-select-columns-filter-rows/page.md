# How do I select columns and filter rows?

Give the condition to `filter`, as `col("amount") > 100`, and the columns you want to `select`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The program builds a polars-shaped `LazyFrame`; the package takes no SQL text.
- `filter(a, b)` keeps the rows where every condition is true; `&` and `|` join two conditions into one, and `~` negates one. Put each comparison in parentheses before `&` or `|`: in Mojo, as in Python, they bind tighter than `==` and `>`.
- A NULL is not true, so a row whose value is NULL fails every comparison and `filter` drops it.
- The frame has no `is_in` yet, so a list of allowed values is written as comparisons joined with `|`.
- A number or a string beside a column, as in `col("region") == "east"`, is a literal, as `lit("east")` is.
- The order of `filter`, `select` and `sort` does not change the answer, as long as each verb names only columns the frame still has at that point.

## Related

- [How do I filter rows where a value is in a list?](../29-filter-rows-value-list/page.md) (rank 29)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3)
