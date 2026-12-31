# How do I get the distinct values of a column?

Call `unique()` on the column's frame, `orders.select("region").unique()`, and `col("region").count()` on the unique values for how many there are; read the values into a TypeScript array from the result's `Table`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv('orders.csv')`. Order 6's empty `region` field reads as a null.
- `unique` gives the values in no promised order: sort the frame before you rely on the order, as the example does. `sort("region", false, true)` is ascending with `nullsLast` true, so the null comes last.
- Over several columns, `select("customer", "region").unique()` keeps one row per combination that occurs, not the distinct values of each column on its own. `unique("region")` with a subset keeps one row per value of that column, with every column of the frame.
- Null is one of the distinct values of the frame, and `count()` does not count it, so the count is 3 where the list has 4 rows. `nUnique()` counts a null as one value and would give 4.
- `table.toArray()` gives the rows; `row["region"]` is a string, or `null` for a null, which `JSON.stringify` writes as `null`. `count()` answers a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.

## Related

- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- How do I find (not drop) duplicate rows? (rank 57)
