# How do I apply a function to every value in a column?

Write the function as an expression over the column in `with_columns`, `filter` or an aggregate, and the engine computes it for every value. A Mojo function of your own cannot be applied yet, so this page is partial.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs it and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses its polars-shaped frame; it passes no SQL text.
- An expression gives one value per row: `col("name").str.to_uppercase()`, `str.len_chars()`, `col("price") * 2`, `col("price") // 100` and `when(...).then(...).otherwise(...)` in the first table. The same expression can filter rows, as `filter(col("name").str.len_chars() > 2)` does, or sit inside an aggregate, as `(col("price") * col("qty")).sum()` does.
- The functions there are: `+`, `-`, `*`, `//` and `%`, the comparisons, `&`, `|` and `~`, `is_between`, `is_null`, `fill_null`, `cast`, `when/then/otherwise`, the `.str` functions (`to_lowercase`, `to_uppercase`, `len_chars`, `starts_with`, `ends_with`, `contains`, `strip_chars`) and the `.dt` functions. [The package's README](../../../README.md) lists them.
- What is missing is a function of your own: polars' `map_elements(f)` has no Mojo counterpart, and neither do `abs`, `round` and `str.replace` (komira-ai/komira#3075). There is no probe beside this page, because a probe must compile and a call of a method the package does not have does not.
- The prices are whole numbers of cents, so every number the example prints is an integer.
- Rows come back in no promised order, so the example sorts before it prints.

## Related

- How do I add a new column computed from other columns? (rank 3, no Mojo page yet)
- How do I change a column's data type? (rank 12, no Mojo page yet)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
