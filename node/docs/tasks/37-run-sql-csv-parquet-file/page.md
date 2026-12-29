# How do I run SQL on a CSV or Parquet file (or a DataFrame)?

Read each file as a frame, with `scanCsv("sales.csv")` or `scanParquet("targets.parquet")`, and build the query from the frame's verbs (`filter`, `groupBy`, `join`, `select`, `sort`); `collect()` runs it.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The Parquet file is made in the example itself: `scanCsv("targets.csv").sinkParquet("targets.parquet")` writes one file and resolves with the number of rows it wrote (3), which the example prints under the heading `Count`. The CSV files are written with `writeFileSync`.
- `scanCsv` and `scanParquet` take a path; `scanParquet` also takes a glob or a directory of many files (rank 19), and `scanNdjson` reads a JSON Lines file. Nothing is read until `collect()` or a sink runs the frame.
- Two files join as two frames: `sales.join(targets, { on: "region", how: "inner" })`. The join keeps one `region` column, and a `filter` on `col("amount").gt(col("target"))` keeps the rows over their region's target.
- A frame is a query you keep building on: each verb returns a new frame and changes none, so `sales` serves the group, the join and the last filter alike.
- The Python example also prints the average amount of each region. `mean()` answers a float, which `String` writes as `200` where Python writes `200.0`; this example prints `min` and `max`, which keep the integer type.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the frame sorts them, so every frame that returns more than one row ends in `sort`.

## Related

- [How do I read a CSV file?](../1-read-csv-file/page.md) (rank 1)
- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- How do I write a table to Parquet? (rank 27)
