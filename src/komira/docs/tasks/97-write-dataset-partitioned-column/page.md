# How do I write a dataset partitioned by a column?

End the frame with `sink_parquet("sales_by_month", partition_by=["year", "month"])`: it writes one `year=.../month=...` directory per pair of values, with one Parquet file in each.

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- The tree is the Hive layout: one directory level per partition column, in the list's order, named `column=value`, and one `data_0.parquet` in each. The partition columns are in the directory names and not in the files. `partition_by="year"` names one column.
- The target must not exist, or be an empty directory, and its parent must exist. A column the frame does not have, a name given twice, or every column of the frame is refused by name before anything is written.
- `scan_parquet` of the directory reads every file under it and gives the directory keys back as columns, typed from their values: here Int64.
- A filter on a partition column keeps the rows of the matching directories.
- Rows come back in no promised order unless the frame is sorted.

## Related

- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27)
- [How do I read a partitioned dataset and skip partitions you do not need?](../98-read-partitioned-dataset-skip-partitions-need/page.md) (rank 98)
- [How do I convert a folder of CSV files to Parquet?](../99-convert-folder-csv-files-parquet/page.md) (rank 99)
