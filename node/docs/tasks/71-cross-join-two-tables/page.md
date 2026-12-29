# How do I cross join two tables?

In the SQL text, write `CROSS JOIN`, or a comma between the tables with no join condition: every row of one table is paired with every row of the other.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read in the query, with `read_csv('<file>')`, where the Python example registers them with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also pairs the rows with the pandas-shaped `merge(how="cross")`; the TypeScript package has no frame API, so the example joins in SQL.
- The result has as many rows as the two tables multiplied: 3 sizes by 2 colors is 6 rows, and a side with no rows gives none. A cross join of two large tables is very large, so filter first, or ask whether a join on a key is what you want.
- A cross join takes no `ON` and no `USING`.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY`, with keys that leave no ties among the rows you print.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.

## Related

- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
- [How do I join where a value falls between two bounds?](../75-join-value-falls-two-bounds/page.md) (rank 75)
