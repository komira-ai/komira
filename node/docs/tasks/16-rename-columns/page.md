# How do I rename columns?

Give a column a new name with `AS` in `SELECT`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `expr AS name` names a column of the result, whether it is a column of the file or a computed value, and `ORDER BY` can use the new name.
- `(SELECT ...) d (x, y)` gives the columns of a subquery new names by position.
- `SELECT * RENAME (...)` is refused by name, with the advice to select the columns and rename with `AS`; the column list of a table alias (`FROM t AS x(a, b)`) and `ALTER TABLE ... RENAME COLUMN` are not supported today.
- An alias is a plain name: a double-quoted identifier such as `AS "Total Amount"` is refused (komira-ai/komira#2382).
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I apply a function to every value in a column?](../17-apply-function-value-column/page.md) (rank 17)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- How do I lowercase, trim and replace text in a column? (rank 42)
