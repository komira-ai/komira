# How do I read a partitioned dataset and skip partitions you do not need?

Read the dataset with `komira.read_parquet` over a glob of its files, or over its folder: the `key=value` directories become columns, and a filter on one of them keeps only the rows of the matching directories. To leave directories unread, name only them in the glob (`sales/yr=2029/*/*.parquet`).

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The partition columns (`yr`, `region`) come after the data columns, typed from their values: whole numbers as integers, dates as dates, timestamps as timestamps, other text as strings.
- `komira.read_parquet` also takes one directory (every Parquet file under it, as the last line of `example.py` reads it) or a narrower glob such as `sales/yr=2029/*/*.parquet`, which names only the directories it reads. `komira.pl.scan_parquet(root)` reads the folder the same way, with the keys as columns ([rank 19](../19-read-many-files-matching-pattern-table/page.md)).
- A glob that matches no file, and files whose schemas differ, are refused by name.
- Rows come back in no promised order unless the frame is sorted: add `sort_values`.

## Related

- [How do I read a Parquet file?](../15-read-parquet-file/page.md) (rank 15, works)
- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19, partial)
- [How do I read Parquet or CSV files from S3?](../31-read-parquet-csv-files-s3/page.md) (rank 31, partial)
- [How do I write a dataset partitioned by a column?](../97-write-dataset-partitioned-column/page.md) (rank 97, works)
