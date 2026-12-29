# How do I write a dataset partitioned by a column?

Pass `partition_cols=[<columns>]` to a pandas-shaped frame's `to_parquet`: it writes one `column=value` directory per distinct value, one file in each. Read the tree back with `komira.read_parquet` over a glob of its files, and the directory names are columns again.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The tree is the one DuckDB's `COPY ... PARTITION_BY` writes: one directory level per listed column, in the list's order, and one file per directory named `data_0.parquet`. `partition_cols` takes a column name or a list of them.
- The partition columns are not stored in the files; a reader takes them from the directory names. komira, DuckDB and pyarrow read the tree back with Hive partitioning (`komira.read_parquet("<dir>/**/*.parquet")`, as `example.py` does). `to_parquet` returns None; the example counts the rows of the tree it reads back.
- A directory name is escaped as DuckDB escapes it: every byte but letters, digits and `- _ . ~` becomes `%XX` (`a/b` is `a%2Fb`). NULL is `__HIVE_DEFAULT_PARTITION__` and the empty string an empty name (`k=`). DuckDB and pyarrow read both back; komira's reader refuses a NULL or empty partition by name, as it did before this write existed.
- The target must not exist or be an empty directory; its parent directory must exist. A target that is a file or holds anything is refused with `COPY_TARGET_EXISTS`.
- A partition column may be an integer, a boolean, a string, a date or a decimal. A float, timestamp or other column is refused with `COPY_TYPE_UNSUPPORTED` before anything is written. A name the frame does not have is a `KeyError` naming it, an empty list or a name given twice a `ValueError`, and naming every column is refused, each before anything is written.
- The whole result is computed in memory and then grouped. Each file is written whole, but the tree is not written as one unit: a failure part way leaves the files written so far.
- On the polars-shaped frame, `komira.pl`'s `sink_parquet(kpl.PartitionBy(path, key=..., include_key=False))` writes the same tree.

## Related

- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27, works)
- [How do I read a partitioned dataset and skip partitions you do not need?](../98-read-partitioned-dataset-skip-partitions-need/page.md) (rank 98, works)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11, works)
