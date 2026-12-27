- **Frames write a partitioned Parquet dataset.** `df.to_parquet(path, partition_cols=[...])` and
  `komira.pl`'s `lf.sink_parquet(kpl.PartitionBy(path, key=[...], include_key=False))`, polars' own
  spelling (each also takes one name as a str), write
  `path` as a Hive-partitioned directory, the tree `COPY ... (PARTITION_BY (...))` writes: one
  `column=value` level per name, in order, one `data_0.parquet` in each directory, the partition
  columns kept out of the files. A name the frame does not have raises `KeyError` naming it, and an
  empty list, a name given twice and a list of every column are refused, each before anything runs. The
  target must not exist or be an empty directory (`COPY_TARGET_EXISTS`).
