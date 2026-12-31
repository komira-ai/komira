# How do I apply a function to every value in a column?

Write the function as an expression over the column in `select`, `filter` or an aggregate, such as `col("name").str.toUpperCase()`, and the engine runs it over every value of the column. A function of your own is not available yet, so this form is partial.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv("items.csv")`, and the frame is run by `collect()`.
- A function of a column is an expression: `col("name").str.toUpperCase()`, `str.lenChars()`, `str.replaceAll("a", "4", true)` (the `true` reads "a" as the text, not a pattern), `col("qty").sub(10).abs()`, `col("price").mul(2)` and `when(...).then(...).otherwise(...)` each give one value per row. The same expression can sit in `filter`, as in `col("name").str.lenChars().gt(2)`, or inside an aggregate, as in `col("qty").sub(10).abs().sum()`.
- A string where an expression is taken is a column name, so a text value is written `lit("high")`.
- What is missing is a function of your own run by the engine. The expression has no `mapElements`, and `probe_map_elements.ts` beside this page checks that and must fail with the line in `probe_map_elements.error.txt`. A JavaScript function applied to the rows after `toArrow()` is possible, but it runs in Node and not in komira, so it does not count as this form. A Python function called from SQL is komira-ai/komira#2330.
- The day the probe runs to the end, this page's check goes red, and the page and the catalogue status change with it.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes a bigint without the `n`. Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the frame is sorted, so every frame that returns more than one row ends in `sort`.

## Related

- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3)
- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
