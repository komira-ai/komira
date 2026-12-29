# How do I remove duplicate rows?

Use `SELECT DISTINCT` to drop the rows that are equal on every column. To keep one whole row per value of some columns, use `SELECT DISTINCT ON (...)` with an `ORDER BY`, or `QUALIFY row_number() OVER (PARTITION BY ...) = 1`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('people.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. Rows 1 and 2 are written twice in the file.
- `SELECT DISTINCT id, name, city` compares every column, so the two copies of row 1 and of row 2 become one each and four rows are left. Rows 1 and 4 share a name but differ in city, so both stay.
- `SELECT DISTINCT ON (name) ... ORDER BY name, id DESC` keeps one whole row per name: the first row of each name under the query's whole `ORDER BY`, as DuckDB does, here the highest id, so Ana keeps row 4. The `ORDER BY` need not begin with the `DISTINCT ON` columns; without an `ORDER BY` any one row of each name is kept.
- `QUALIFY row_number() OVER (PARTITION BY name ORDER BY id) = 1` keeps the row of each name that the window numbers 1: here the lowest id, so Ana keeps row 1. QUALIFY filters after the window functions and before `DISTINCT`, `ORDER BY` and `LIMIT`, and may name a window written inline, a SELECT alias, or any column of the input. The same window in a derived table, filtered on its number in the outer query, gives the same rows.
- `GROUP BY` on every column with `HAVING count(*) = 1` keeps only the rows that no other row equals: rows 3 and 4, since rows 1 and 2 each have a copy.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I drop rows with missing values?](../7-drop-rows-missing-values/page.md) (rank 7)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I concatenate (stack) tables with the same columns?](../18-concatenate-tables-same-columns/page.md) (rank 18)
- [How do I validate data: nulls, uniqueness, ranges?](../59-validate-data-nulls-uniqueness-ranges/page.md) (rank 59)
