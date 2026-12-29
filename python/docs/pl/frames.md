# komira.pl: lazy frames and readers

`komira.pl` is the polars-shaped DataFrame surface
([design](../../../docs/design/dataframe_surface.md)).

```python
import komira.pl as kpl

lf = kpl.scan_parquet("trips.parquet")
out = (
    lf.filter(kpl.col("fare") > 10)
    .with_columns((kpl.col("fare") / kpl.col("miles")).alias("per_mile"))
    .sort("per_mile", descending=True)
    .head(5)
    .collect()
)
out.to_polars()
```

A frame is a plan: no verb runs a query, and `collect()` encodes the plan and
runs it through `komira_plan_stream_run`. Nothing writes SQL text and nothing
imports polars. As `DataFrame.materialize()` does
([overview](../dataframe/overview.md)), `collect()` runs the plan under a run
handle: Ctrl-C while it runs cancels it and raises `KeyboardInterrupt`, and
`collect(progress=callback)` calls `callback(done, total)` with the plan
segments finished and the segments the plan has, on the calling thread, each
time that changes and once more when it answered.

- **Readers.** `scan_parquet`, `scan_ndjson`, `scan_csv` and `scan_ipc` (newer than 0.1.1623; one local Arrow IPC
  file, Feather v2; an Arrow IPC stream is refused; see
  [the pandas readers](../dataframe/readers.md) for the types it reads). `scan_parquet`
  also takes a glob or a folder and polars' `hive_partitioning` (None: the
  `key=value` folders are columns for a folder, not for a glob; True: for a
  glob too; False: never).
- **`LazyFrame`.** `select`, `with_columns`, `filter`, `sort`, `head`,
  `limit`, `slice`, `tail`, `top_k`, `bottom_k`, `drop`, `rename`,
  `drop_nulls`, `unnest` (each named struct column replaced by its fields,
  newer than 0.1.1623), `unpivot`, `columns`, `schema`, `explain` and `collect`;
  [`group_by`, `join` and `unique`](group_by_join_unique.md) (newer than
  0.1.1623).
- **`pivot`** (newer than 0.1.1623).
  `lf.pivot("product", on_columns=["pen", "ink"], index="region",
  values="amount", aggregate_function="sum")` makes one column per listed
  value, named by it (with several `values`, `{value}{separator}{item}`), and
  one row per index key, a missing key a row of its own. The values of the
  `on` column are given, so nothing runs at the call and the frame stays a
  plan; the rows come back in no order, so `sort` them. `aggregate_function`
  is `"sum"` (0 for a cell with no rows), `"mean"`, `"min"` or `"max"` (null
  for none) or `"len"` (0, an Int64 where polars gives a UInt32). Refused by
  name: `aggregate_function=None`, `"first"`, `"last"`, `"median"` and an
  expression, `maintain_order=True`, a `column_naming` other than `"auto"`, and
  an `on_columns` that is a polars Series.
- **Writing.** [`sink_csv`, `sink_parquet` and `sink_ndjson`](writing_files.md)
  (newer than 0.1.1623).
- **Module functions.** `col`, `lit`, `when`, `len`, `concat`.
- **Epoch counts.** [`from_epoch`](expressions.md#dates-and-datetimes) (newer
  than 0.1.1623).
- **String functions.** `concat_str`, on [the expressions page](expressions.md)
  (newer than 0.1.1623).
- **Names it does not define** raise `AttributeError`, with the refusal
  tables' message for the names they hold.

The expressions are on [their own page](expressions.md). Not built yet:

- `from_arrow`
- `join_asof`
- in `.dt`, everything but `truncate(every)` and
  [the date functions](expressions.md#dates-and-datetimes)
- regular expressions
