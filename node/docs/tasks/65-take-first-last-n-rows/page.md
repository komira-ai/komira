# How do I take the first or last N rows?

Sort with `ORDER BY` and keep N rows with `LIMIT N` in the SQL text; for the last N, sort the other way. For a `Table` already in hand, `slice(begin, end)` keeps rows by position.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('scores.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also takes rows with the pandas-shaped `head` and `tail` and the polars-shaped `head`; the TypeScript package has no frame API, so the example does it in SQL, and with `slice` on the `Table` it read.
- A table has no row order of its own, so "first" and "last" mean first and last by a sort. A `LIMIT` with no `ORDER BY` keeps some N rows, not promised to be the same on every run.
- The last N are the first N of the reversed sort, so `ORDER BY id DESC LIMIT 2` answers them last first; the third query puts that in a subquery and sorts it back.
- `slice` works on rows already read: `slice(0, 2)` keeps the first two, and `slice(table.numRows - 2)` the last two. A slice that runs past the end keeps the rows there are. To read only N rows of a large file, let `LIMIT` do it, so the other rows are never read into memory.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows that tie on the sort key at the cut come out in no promised order: add a column to break the ties (`ORDER BY score DESC, id`).

## Related

- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- [How do I get the top N rows per group?](../47-get-top-n-rows-per-group/page.md) (rank 47)
- [How do I count the rows of a table?](../62-count-rows-table/page.md) (rank 62)
