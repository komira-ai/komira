# How do I filter rows where a value is in a list?

Use `WHERE region IN ('east', 'north')` in the SQL text you pass to `s.sql(...)`; `NOT IN` keeps the other rows. A list in a variable is written into the text, each string quoted.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `IN (...)` keeps the rows whose value equals one of the list; `NOT IN (...)` keeps the others.
- `sql()` takes the query as one string, with no parameters, so the list goes into the text. `sqlList` quotes each string and doubles a quote inside it, so a value such as `O'Brien` stays one string; numbers are joined as they are. The pandas-shaped `isin` of the Python example has no counterpart in this package.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY order_id`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I add a column with if/else (case when) logic?](../30-add-column-if-else-logic/page.md) (rank 30)
- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41)
