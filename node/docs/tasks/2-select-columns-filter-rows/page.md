# How do I select columns and filter rows?

Name the columns in `SELECT` and the condition in `WHERE` of the SQL text you pass to `s.sql(...)`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- Combine conditions with `AND` and `OR`; `IN (...)` keeps rows whose value is in a list. The pandas-shaped frame of the Python example has no counterpart in this package, so the example shows only the SQL.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY order_id`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. Python prints the same values with no difference here, since the selected columns are integers and strings.

## Related

- How do I filter rows where a value is in a list? (rank 29)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41)
- How do I filter rows by a date range? (rank 83)
