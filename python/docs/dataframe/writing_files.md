# Writing files

```python
df.to_parquet("out/readings.parquet")                       # Snappy
df.to_csv("out/readings.csv.gz")                            # gzip, from the extension
df.to_json("out/readings.jsonl", orient="records", lines=True)
```

`df.to_parquet(path, *, compression="snappy", partition_cols=None)`, `df.to_csv(path_or_buf, *,
sep=",", header=True, compression="infer", index=True)` and `df.to_json(path_or_buf, *, orient=None,
lines=False, compression="infer")` run the plan once and write all of the
frame's rows (in its order when it is sorted, see [row order](row_order.md)) to
a local file, all or nothing, and return `None` once the file is complete. An
existing file at the path is replaced. With `partition_cols`, `to_parquet`
writes a directory instead, as [a partitioned dataset](#a-partitioned-dataset)
says. The format follows the verb, not the
extension: `to_csv("x.parquet")` writes CSV. A relative path is resolved against
the working directory at the call, and `~` is expanded.

- `to_parquet` takes `compression` `"snappy"`, `"gzip"`, `"zstd"`, `"lz4"` or
  `None`. `to_csv` writes a header line and `,` between cells: `sep=","` and
  `header=True` are taken (newer than 0.1.1623), and another `sep`,
  `header=False` or a list of header names raises `UnsupportedOperation`
  naming the argument; `index` is accepted and has no effect, as a frame has no
  index. `to_json` writes only `orient="records",
  lines=True`, one object per line.
- `to_csv` and `to_json` take `compression` `"infer"` (gzip for a path ending
  `.gz`, zstd for `.zst`, otherwise none), `"gzip"`, `"zstd"` or `None`. `bz2`,
  `zip`, `xz` and `tar`, named or inferred, raise `UnsupportedOperation`, as do
  `"brotli"` for Parquet, a dict of options, any other `to_json` form and
  `to_csv(None)`. A keyword the verb does not have is a `TypeError`.
- The engine refuses a URL destination (`UnsupportedOperation`,
  `STORAGE_URL_REFUSED`, step `bind`), a missing directory (`StorageError`,
  `STORAGE_NOT_FOUND`) and a column type the writer does not write, a binary
  column among them (`UnsupportedOperation`, `COPY_TYPE_UNSUPPORTED`), and a
  refused write leaves the destination as it was.

## A partitioned dataset

```python
df.to_parquet("out/sales_by_month", partition_cols=["year", "month"])
# out/sales_by_month/year=2027/month=1/data_0.parquet, ...
```

`partition_cols`, a column name or a list of them, writes `path` as a
Hive-partitioned directory instead of one file: the tree SQL `COPY ...
(PARTITION_BY (...))` writes. Each name is one level of `column=value`
directories, in the list's order, and each directory holds one file,
`data_0.parquet`, with the rows of that value and the columns that are not
partition columns, compressed with `compression`. A value is escaped as
DuckDB escapes it (`a/b` is `a%2Fb`) and NULL is
`__HIVE_DEFAULT_PARTITION__`. `komira.read_parquet("out/sales_by_month/**/*.parquet")`
reads the tree back, the partition columns after the files' own, as pyarrow
and DuckDB do with Hive partitioning.

- `path` must not exist or must be an empty directory, and its parent must
  exist: a target that is a file or holds anything raises
  `UnsupportedOperation` (`COPY_TARGET_EXISTS`, step `bind`), a missing parent
  `StorageError` (`STORAGE_NOT_FOUND`), and nothing is written.
- A name the frame does not have raises `KeyError` naming it and the frame's
  columns; an empty list and a name given twice raise `ValueError`; a value
  that is not a str or a list of str `TypeError`; and naming every column
  raises `UnsupportedOperation`, since each file holds the other columns. Each
  is raised before anything runs.
- A partition column may be an integer, a boolean, a string, a date or a
  decimal; a float, timestamp or other column raises `UnsupportedOperation`
  (`COPY_TYPE_UNSUPPORTED`) before anything is written.
- Each file is written whole, but the tree is not written as one unit: a
  failure part way leaves the files written so far.

The polars-shaped frame writes with [`sink_csv`, `sink_parquet` and
`sink_ndjson`](../pl/writing_files.md). Back to [the DataFrame overview](overview.md).
