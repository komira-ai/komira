# How do I read a partitioned dataset and skip partitions you do not need?

Scan the dataset's folder with `scan_parquet("sales")`: its `key=value` directories become columns, and a filter on one of them keeps only the rows of the matching directories. To leave directories unread, name only them in a glob (`sales/yr=2029/region=east/*.parquet`).

The whole program is [example.mojo](example.mojo), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares what it prints with that file byte for byte.

## Notes

- It needs the Mojo package `komira`, which runs the frame through the komira engine's shared library. The example uses the frame, polars-shaped; the package takes no SQL text.
- The example writes its dataset itself, with `sink_parquet(..., partition_by=["yr", "region"])` (rank 97): one directory per yr and region.
- The partition columns come after the data columns, typed from their values: `yr` as Int64, `region` as a string.
- A glob reads only the files it matches, and the keys in their paths are still columns, as the third table shows.
- Rows come back in no promised order unless the frame is sorted.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19, partial)
- [How do I read Parquet or CSV files from S3?](../31-read-parquet-csv-files-s3/page.md) (rank 31, partial)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97)
