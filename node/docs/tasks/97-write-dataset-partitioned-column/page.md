# How do I write a dataset partitioned by a column?

Write one file per partition with `sinkParquet`: find the distinct `(year, month)` pairs, then write the rows of each pair, without the partition columns, to `year=Y/month=M/data_0.parquet`. The frame has no partitioned sink.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv('sales.csv')`.
- `select("year", "month").unique()` finds the pairs, and the program writes one file for each, after `mkdirSync` has made its directory. `sinkParquet` resolves with the number of rows it wrote, and the example adds them up to print the `Count` of 4.
- The tree is the one a Hive-partitioned writer makes: one directory level per column, in the order `year`, `month`, named `column=value`, and one file per directory, here `data_0.parquet`. The program writes the names itself, so it is for it to keep them in step with the columns.
- The partition columns are not stored in the files (the `select` leaves them out); a reader takes them from the directory names with `scanParquet(glob, { hivePartitioning: true })`, which gives them back as columns.
- `sinkParquet` replaces a file that exists; the example's directories are new.
- `readdirSync` with `recursive: true` lists the files; the example sorts the names, because a directory listing has no promised order.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the frame sorts them, so every frame that returns more than one row ends in `sort`.

## Related

- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)
- [How do I read a partitioned dataset and skip partitions you do not need?](../98-read-partitioned-dataset-skip-partitions-need/page.md) (rank 98)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11)
