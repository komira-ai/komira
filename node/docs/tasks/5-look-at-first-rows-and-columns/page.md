# How do I look at the first rows, row count and columns of a dataset?

Count the rows with `count(*)`, take the first rows with `ORDER BY ... LIMIT n`, and read the column names from a `LIMIT 0` query over the file.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is written with `writeFileSync` and read in the query, with `read_csv('<file>')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `count(*)` counts the rows and `count(fare)` counts the values that are not NULL, so it shows the missing fare: 4 values in 5 rows. The count is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- `LIMIT` with no `ORDER BY` returns some rows, not the first ones. Sort first, with keys that leave no ties among the rows you keep.
- `SELECT * FROM read_csv('trips.csv') LIMIT 0` returns no rows, so the printed result is the line of column names alone. `DESCRIBE` is not supported today.
- `fare` is a double. `String` writes the double 20.0 as `20`, where Python prints `20.0`; 12.5 prints as `12.5` in both.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
