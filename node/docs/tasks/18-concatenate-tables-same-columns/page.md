# How do I concatenate (stack) tables with the same columns?

Use `concat([jan, feb])`: it puts the rows of one lazy frame after the rows of the other. `unique()` on the stack drops the rows that repeat.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read with `scanCsv('jan.csv')` and `scanCsv('feb.csv')`. An empty field of a file reads as null, and the stack keeps it.
- `concat` keeps every row; `unique()` keeps one of each distinct row, as the two counts show: 4 rows from the stack and 2 after `unique()` when a file is stacked on itself.
- The frames of a `concat` have the same column names in the same order and the same types, or `collect()` rejects: nothing is cast to a common type. The columns match by position, so list them in the same order in every frame.
- A literal beside the columns, `lit("jan").alias("month")` in a `select`, tags each row with the table it came from; each frame of the stack carries its own literal.
- `len()` counts the rows of the frame, as the column `union_all_rows` or `union_rows`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- `sort("id")` after the `concat` sorts the whole stack. Rows come back in no promised order unless the frame sorts them, so every frame that returns more than one row ends in `sort`.

## Related

- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
