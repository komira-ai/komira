# How do I read a partitioned dataset and skip partitions you do not need?

Scan the dataset by a glob over its files with `scanParquet("sales/**/*.parquet", { hivePartitioning: true })`: the `key=value` directories become columns, and a `filter` on one of them leaves the other directories unread.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The dataset is made in the example itself: one directory per `yr` and `region`, made with `mkdirSync`, each holding a Parquet file of that partition's rows, which `scanCsv("orders.csv").filter(...).select("order_id", "amount").sinkParquet("<file>")` writes. The Python example writes the same files with pyarrow. Every file must have the same columns in the same types, which reading them all from one CSV file gives.
- The partition columns (`yr`, `region`) come after the data columns, typed from their values: whole numbers as integers, dates as dates, timestamps as timestamps, other text as strings.
- `scanParquet` also takes one directory (every Parquet file under it, with the key columns), or a glob such as `sales/yr=2029/*/*.parquet`; for a glob, `hivePartitioning: true` reads the key columns, and without it they are left out.
- A glob that matches no file, and files whose schemas differ, are refused by name.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the frame is sorted, so every query that returns more than one row ends in `sort`.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
- How do I read Parquet or CSV files from S3? (rank 31)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)
