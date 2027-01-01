# How do I reorder columns?

Name the columns in the order you want: `select("amount", "customer", "order_id")`.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- `select` keeps the columns in the order you name them; `column_names()` of a collected frame lists them, and `head(0)` collects no rows, only the names.
- `select` takes names written in the program, so moving one column to the front names the others too. A `List[String]` made at run time cannot be passed to it, as polars' `select` takes a list: komira-ai/komira#3086 records that limit. Until it lands, pass the names one by one, as `select(names[0], names[1], names[2])` does after `sort(names)`, which needs the program to know how many columns there are.
- A column that `with_columns` adds goes last; `select` moves it where you want it.

## Related

- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3)
