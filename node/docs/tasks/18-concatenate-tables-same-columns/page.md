# How do I concatenate (stack) tables with the same columns?

Use `UNION ALL`: it puts the rows of one `SELECT` after the rows of the other.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read in the query, with `read_csv('jan.csv')`, where the Python example registers them with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. An empty field of a file reads as NULL, and the stack keeps it.
- `UNION ALL` keeps every row; `UNION` (the same as `UNION DISTINCT`) drops the rows that repeat, as the two counts show: 4 rows with `UNION ALL` and 2 with `UNION` when a file is stacked on itself. `INTERSECT` and `EXCEPT` work too; `INTERSECT ALL` and `EXCEPT ALL` are refused by name.
- The columns of a set operation match by position, not by name, so put the column list in the same order in every `SELECT`. DuckDB's `UNION ALL BY NAME` is not supported today.
- A literal beside the columns, such as `'jan' AS month`, tags each row with the table it came from; the later `SELECT`s of the chain need only the literal, since the column names come from the first.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- `ORDER BY` after the last `SELECT` sorts the whole stack. Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
