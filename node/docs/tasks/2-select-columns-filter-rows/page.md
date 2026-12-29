# How do I select columns and filter rows?

Call `filter(...)` on the frame with the condition, and `select(...)` with the columns you want: `scanCsv("orders.csv").filter(col("amount").gt(100)).select("order_id", "customer", "amount")`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `scanCsv` reads the file when the frame is collected, with `collect()`, on the default session.
- Combine conditions with `and` and `or`; `isIn([...])` keeps rows whose value is in a list. A string given to `lit(...)` is a value; a bare string is a column name.
- The frame sorts before it selects, so the sort key `order_id` need not be among the selected columns, and each frame ends in `sort("order_id")` because rows come back in no promised order otherwise.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. The selected columns are integers and strings.

## Related

- How do I filter rows where a value is in a list? (rank 29)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41)
- How do I filter rows by a date range? (rank 83)
