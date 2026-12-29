# How do I melt (unpivot) wide data to long?

Use `UNPIVOT (score FOR quarter IN (q1, q2, q3))` in the SQL text: one row per listed column, the column's name in `quarter` and its value in `score`. `UNPIVOT INCLUDE NULLS` also keeps the rows whose value is NULL.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('scores.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- Bo's `q2` field is empty in the file, and `read_csv` reads it as NULL.
- The Python example also melts with the pandas-shaped `melt` and the polars-shaped `unpivot`; the TypeScript package has no frame API, so the example unpivots in SQL.
- `UNPIVOT` keeps every column it does not list (`name`, and `q3` in the third statement), then adds the name column (`quarter`, holding each listed column's name, or its `AS` label) and the value column (`score`).
- `UNPIVOT` leaves out a NULL value (Bo has no `q2` row), as DuckDB does. `UNPIVOT INCLUDE NULLS (...)` keeps it as a row with a NULL score, and so does the `UNION ALL` form.
- The listed columns must be of one type: `UNPIVOT` over columns of different types is refused by name, where DuckDB would cast them to a common type. Cast them to one type first.
- The `UNPIVOT` statement, `UNPIVOT t ON c1, c2 INTO NAME n VALUE v`, is refused by name; the `UNPIVOT` clause of example.ts does the same.
- Rows come back in no promised order unless the query sorts them: add `ORDER BY`.
- `toArrow()` gives an `apache-arrow` `Table`. A `BIGINT` is a 64-bit integer, which a row gives as a `bigint`, and `String` writes it without the `n`.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
