# How do I sort rows by one or more columns?

Name the keys in `ORDER BY`, each with `DESC` where it should run downwards: `ORDER BY team, score DESC` sorts by team, then by score from high to low within each team.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('scores.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- Every key has its own direction: `ORDER BY team, score DESC` sorts team upwards and score downwards, and `ORDER BY team DESC, score, name` mixes the two the other way round.
- A `NULL` sorts last in both directions. `NULLS FIRST` on a key moves the NULLs of that key to the front, as the second query does for score.
- Rows that tie on every key come out in no promised order. Add a column that breaks the ties, as `name` is added in the second and third queries.
- `toArrow()` gives an `apache-arrow` `Table`. The score column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`, and a missing value is `null`, which `print` writes as `NULL`.
- The pandas-shaped `sort_values` and polars-shaped `sort` calls of the Python example have no TypeScript counterpart; `ORDER BY` is the way to sort here.

## Related

- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
- [How do I take the first or last N rows?](../65-take-first-last-n-rows/page.md) (rank 65)
- How do I get the top N rows per group? (rank 47)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
