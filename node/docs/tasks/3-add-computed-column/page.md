# How do I add a new column computed from other columns?

Write the arithmetic as a `SELECT` expression with an alias: `SELECT item, qty + spare AS stock FROM read_csv('orders.csv')` returns the new column beside the others.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- A computed column is any expression in the `SELECT` list; `AS name` names it. A column of the same `SELECT` cannot be used by another expression there, so the second query selects `stock` in a subquery and uses it in the outer query.
- `String()` writes a value as JavaScript does, which differs from Python for a float: `24.0` prints as `24` and `3.0` as `3`, while `21.75` and `1.5` print as they are. The Python output shows `24.0` and `3.0`.
- An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- The pandas-shaped `assign` and the polars-shaped `with_columns` of the Python page have no TypeScript form; the `SELECT` expression is the form shown here.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- How do I add a column with if/else (case when) logic? (rank 30)
- How do I change a column's data type? (rank 12)
- How do I apply a function to every value in a column? (rank 17)
