# How do I select or drop columns?

Name the columns you want in the `SELECT` list, in the order you want them. To drop columns and keep the rest, write `SELECT * EXCLUDE (...)`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also selects and drops columns with the pandas-shaped and polars-shaped frames; the TypeScript package has no frame API, so the example does both in SQL.
- `LIMIT 0` answers the columns of a query and no row, so `print` writes the file's column names alone.
- `SELECT * EXCLUDE (region, note)` is every column but those named, in the table's order, as in DuckDB; one name may go without the parentheses (`* EXCLUDE note`), and the names match in any case. Over a join, `* EXCLUDE (k)` drops the column `k` of both sides.
- A name the star does not have, and a list that names every column, are refused: `sql` rejects with a `KomiraError` that names them. DuckDB's `* REPLACE (...)` and `* RENAME (...)` are not built and are refused by name with `UnsupportedOperation`: write the column with its expression or `AS` instead.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns rows ends in `ORDER BY order_id`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- [How do I reorder columns?](../66-reorder-columns/page.md) (rank 66)
