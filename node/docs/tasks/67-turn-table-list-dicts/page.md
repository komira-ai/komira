# How do I turn a table into a list of dicts?

Read the answer with `toArrow()`, then `table.toArray().map((row) => row.toJSON())` gives an array of plain objects, one per row, keyed by column name.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('people.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also gets the rows from the pandas-shaped and polars-shaped frames; the TypeScript package has no frame API, so the example reads them from SQL.
- `toArray()` gives the rows as `apache-arrow` row objects, which read a column by name (`row["id"]`) but are views over the `Table`; `toJSON()` copies a row into a plain object, which outlives the `Table` and goes anywhere an object does. Each object has the columns of the answer, in their order.
- An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`, and `JSON.stringify` refuses a `bigint`: the example's `json` writes it as a number, which is exact up to `Number.MAX_SAFE_INTEGER` (2^53 - 1). To keep larger values exact, write them as strings instead, or cast them in the query (`CAST(id AS VARCHAR)`).
- The other shape, one array per column, is each column's `Vector` spread into an array: `[...table.getChild(name)]`.
- An answer with no row is an empty array. A `Result` is read once: `toArrow()` reads it, so keep the `Table` if you need both shapes.
- `toArray()` builds an object for every row; for a large answer, filter or `LIMIT` it in the query first.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY id`.

## Related

- [How do I turn a query result into pandas, polars or Arrow?](../33-turn-query-result-pandas-polars-arrow/page.md) (rank 33)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- [How do I take the first or last N rows?](../65-take-first-last-n-rows/page.md) (rank 65)
- [How do I reorder columns?](../66-reorder-columns/page.md) (rank 66)
- [How do I loop over the rows of a table?](../68-loop-over-rows-table/page.md) (rank 68)
