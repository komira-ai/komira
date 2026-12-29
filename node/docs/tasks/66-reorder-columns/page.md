# How do I reorder columns?

Name the columns in `select(...)` in the order you want them. For a `Table` already in hand, `select([...])` keeps the columns it names in the order it names them.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv('orders.csv')`, which reads it when `collect()` runs. The Python example also reorders with the pandas-shaped `df[[...]]`; this example uses the frame's `select`, and `select` on the `Table` it read.
- `head(0)` answers the columns of a frame and no row, so `print` writes the file's column names alone, in the file's order.
- To move one column, name it where it goes and the others in their order; `select` takes every name, so a column you leave out is dropped.
- `Table.select` gives a new `Table` and leaves the first as it was; it leaves out a name the `Table` does not have, with no error, as `price` is left out in example.ts. Pass every name to keep every column: `[...names].sort()` puts them in alphabetical order.
- Rows come back in no promised order unless the frame is sorted, so every query that returns rows ends in `sort("order_id")`.

## Related

- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- [How do I turn a table into a list of dicts?](../67-turn-table-list-dicts/page.md) (rank 67)
