# How do I melt (unpivot) wide data to long?

Call `unpivot("name", ["q1", "q2", "q3"], { variableName: "quarter", valueName: "score" })` on the lazy frame: one row per listed column, the column's name in `quarter` and its value in `score`. `dropNulls("score")` then leaves out the rows whose value is NULL.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- Bo's `q2` field is empty in the file, and `scanCsv` reads it as NULL.
- `scanCsv("<file>")` reads a CSV file lazily, and nothing is read until `collect()`, where the Python example reads the files with `komira.read_csv` and `pl.scan_csv`.
- The Python example also melts with the pandas-shaped `melt`; the TypeScript package has the polars-shaped `unpivot` only.
- `unpivot` keeps the id columns (`name`, and `q3` in the third program), then adds the name column (`quarter`, holding each listed column's name) and the value column (`score`).
- `unpivot` keeps a NULL value as a row (Bo's `q2` has a row with a NULL score), as does the `concat` of one frame per column. `dropNulls("score")` leaves it out.
- A `when(...).then(...).otherwise(...)` over `quarter` gives the rows of a column a label of its own, as the third program does for `q1` and `q2`.
- The listed columns must be of one type: `collect()` rejects columns of different types, as komira casts none to a supertype. Cast them to one type first.
- Rows come back in no promised order unless the frame is sorted: add `sort`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`, and `String` writes it without the `n`.

## Related

- [How do I make a pivot table?](../51-make-pivot-table/page.md) (rank 51)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
- [How do I cross-tabulate two columns?](../54-cross-tabulate-two-columns/page.md) (rank 54)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
