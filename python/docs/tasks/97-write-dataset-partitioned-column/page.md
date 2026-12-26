# How do I write a dataset partitioned by a column?

Pass `partition_cols=[<columns>]` to a frame's `to_parquet`, or add `PARTITION_BY (<columns>)` to a `COPY` run through `Session.sql`: each writes one `column=value` directory per distinct value, one file in each, and `COPY` returns the row count.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The tree is the one DuckDB's `COPY ... PARTITION_BY` writes: one directory level per listed column, in the list's order, and one file per directory named `data_0.parquet` (`data_0.csv`, `data_0.csv.gz` or `data_0.csv.zst` with `FORMAT csv`). `PARTITION_BY year` without parentheses names one column.
- The partition columns are not stored in the files; a reader takes them from the directory names. komira, DuckDB and pyarrow read the tree back with Hive partitioning (`read_parquet('<dir>/**/*.parquet', hive_partitioning = true)`, or `register_parquet` over the glob as `example.py` does).
- A directory name is escaped as DuckDB escapes it: every byte but letters, digits and `- _ . ~` becomes `%XX` (`a/b` is `a%2Fb`). NULL is `__HIVE_DEFAULT_PARTITION__` and the empty string an empty name (`k=`). DuckDB and pyarrow read both back; komira's reader refuses a NULL or empty partition by name, as it did before this write existed.
- The target must not exist or be an empty directory; its parent directory must exist. A target that is a file or holds anything is refused with `COPY_TARGET_EXISTS`, and `OVERWRITE`, `OVERWRITE_OR_IGNORE`, `APPEND`, `WRITE_PARTITION_COLUMNS`, `FILE_SIZE_BYTES`, `PER_THREAD_OUTPUT` and `FILENAME_PATTERN` are refused by name. `FORMAT json` with `PARTITION_BY` is refused, as DuckDB refuses it.
- A partition column may be an integer, a boolean, a string, a date or a decimal. A float, timestamp or other column is refused with `COPY_TYPE_UNSUPPORTED` before anything is written. A column the query does not have is a `BindError`.
- The whole result is computed in memory and then grouped, as for a `COPY` to one file. Each file is written whole, but the tree is not written as one unit: a failure part way leaves the files written so far.
- The pandas-shaped `df.to_parquet(path, partition_cols=[...])` and `komira.pl`'s `sink_parquet(path, partition_by=...)` write the same tree as `COPY`, with no SQL: the example writes it from a frame too and checks that it holds the same files and rows. Each takes a column name or a list of them; a name the frame does not have is a `KeyError` naming it, raised before anything is written ([Writing files](../../dataframe/writing_files.md#a-partitioned-dataset)).

## Related

- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27, works)
- [How do I read a partitioned dataset and skip partitions you do not need?](../98-read-partitioned-dataset-skip-partitions-need/page.md) (rank 98, works)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11, works)
