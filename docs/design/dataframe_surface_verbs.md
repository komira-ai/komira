# The Python DataFrame surface: verbs, capabilities and refusals

Status: design, partly built; the pages under [python/docs/](../../python/docs/dataframe/overview.md) say what is built, one page per feature. This document gives each verb's designed spelling, and marks **not built** each one the skin does not define yet. This is the verb half of [the DataFrame surface](dataframe_surface.md):
that document gives the rules. This one has three parts:

- for each capability of the [surface capability matrix](../surface_capability_matrix.md), the verbs of
  each skin that reach it and the plan they build;
- the dtype names a dtype argument accepts;
- the refusal tables that section 5 of the rules document points to.

`km` is `import komira`, the pandas-shaped skin, and `kpl` is `komira.pl`, the polars-shaped skin. `df`
is a `km.DataFrame`, `s` a `km.Series`, `lf` a `kpl.LazyFrame` and `expr` a `kpl.Expr`.

## The capability map

This part has one section per capability of `CAPABILITIES` in
[tests/surface_capability_matrix.bzl](../../tests/surface_capability_matrix.bzl), the sections in name
order, for the matrix's `pandas` and `polars` columns. Each section gives the plan the verbs build, what
the engine does with it today, and each skin's spellings, one per line in byte order (the order
`LC_ALL=C sort` gives).

"Engine today" says what the engine does with the plan, from
[src/lowering/README.md](../../src/lowering/README.md) and [src/sdk_exec/README.md](../../src/sdk_exec/README.md):

- **cut**: lowering cuts the node.
- **refused at lower**: the terminal raises `LOWERING_UNCUTTABLE_NODE`, or `LOWERING_SCAN_NOT_TOTAL`
  for a remote scan.
- **in its node**: an expression, evaluated inside the node that holds it. This design makes no claim
  about which expression kinds lower.
- **not wired**: no door reaches it yet.
- **run by `run_plan_write`**: the plan door writes the plan's rows to a local file and answers `Count`.
- **contract**: a promise, not a node.

A cell of the matrix ledger is filled only by an end-to-end test of that surface (rules document,
section 11). A skin whose section says "none" has no spelling, and the cell stays empty by decision. A
spelling marked **not built** is designed, but the skin does not define it yet: calling it raises
Python's own `AttributeError`, or the refusal its line names.

The pandas-shaped skin leaves these cells empty by decision:

- `between`
- `json_extract`
- `subquery`

The polars-shaped skin leaves these empty:

- `between`
- `subquery`

Each is a section below that says "none" or "the cell stays empty".

### Grounding that no surface reaches

The matrix grounds `between` in `EXPR_BETWEEN`. No builder in this tree makes that kind.
`between_of` (`src/plan_expr/scalar_desugar.mojo`) builds two comparisons, and its comment says
`EXPR_BETWEEN` "carries no payload and no evaluator walks it". The SQL parser builds the same two
comparisons for `BETWEEN`. So the `between` cell is empty for every surface, SQL included.

The skins build the same comparisons, so their bytes match the Mojo surface's. A change to the matrix
ledger that grounds `between` in what the builders make would let all six surfaces fill the cell. That
change is the ledger's, not this design's.

`in_list` is different. `EXPR_IN_LIST` is made by `Expr.in_list_node`, and the optimizer folds an OR of
`=` on one column into it. So a skin's `isin` or `is_in` reaches it through the optimizer, as SQL's
`IN (...)` does.

### `aggregate`

Plan: AGGREGATE with no keys.

Engine today: cut.

pandas-shaped (`km`):

- `df.agg(total=("v", "sum"))`
- `df.sum()` and the other frame reductions
- a one-row frame (rules section 8, ruling 1)

polars-shaped (`kpl`):

- `lf.select(kpl.col("v").sum())`
- `lf.select(kpl.len())`

### `between`

Plan: the two comparisons `between_of` and the SQL parser build, not `EXPR_BETWEEN`. The pandas-shaped
`s.between` builds them with `inclusive` choosing `>=` or `>` and `<=` or `<`.

Engine today: in its node; the cell stays empty (see [Grounding](#grounding-that-no-surface-reaches)).

pandas-shaped (`km`):

- `s.between(lo, hi, inclusive="both")`; missing where the value or a bound is missing

polars-shaped (`kpl`):

- `expr.is_between(lo, hi, closed="both")`

### `case_when`

Plan: `EXPR_WHEN`.

Engine today: in its node.

pandas-shaped (`km`):

- `s.case_when(caselist)`; a row no condition holds for keeps the Series' value
- `s.mask(cond, other=None)`; the value where `cond` is not true, else `other`
- `s.where(cond, other=None)`; the value where `cond` is true, else `other`

polars-shaped (`kpl`):

- `kpl.when(c).then(v).otherwise(w)`; `otherwise` required

### `cast`

Plan: `EXPR_CAST`. The date and timestamp verbs below are relabelling casts between int64 and a
date, timestamp or duration, over integer arithmetic, with the text read by `regexp_extract`
(python/komira/_dates.py); a text that does not match fails the query through the strict cast of
a message, or is null when the verb is told not to be strict.

Engine today: in its node.

pandas-shaped (`km`):

- `df.astype(dtype or {col: dtype})`
- `km.to_datetime(s, format=...)` of text, ISO 8601 when no format, `errors="coerce"` for null
- `km.to_datetime(s, unit=...)` of integer counts
- `s.astype(dtype)`

polars-shaped (`kpl`):

- `expr.cast(dtype)`
- `expr.dt.epoch(time_unit)`
- `expr.str.strptime(dtype, format)`, `dtype` a pyarrow date32 or timestamp
- `expr.str.to_date(format)`
- `expr.str.to_datetime(format, time_unit=...)`
- `kpl.from_epoch(column, time_unit)`

### `computed_column`

Plan: PROJECT of literals, binary and unary ops (`build_with_columns_plan`).

Engine today: cut.

pandas-shaped (`km`):

- `&`
- `abs()` (not built)
- `df.assign(x=...)`
- `df.fillna`
- `df.isna()`
- `df.notna()`
- `df.replace`
- `df["x"] = ...`
- `isnull`, the alias of `isna`
- `notnull`, the alias of `notna`
- `s.dt.days` and `s.dt.total_seconds()` of a duration
- `s.isna()`
- `s.notna()`
- `s.replace`
- `s.round(decimals)`, halves to even, int and float columns
- `|`
- `~`
- comparisons
- operator `%`
- operator `**` (not built)
- operator `*`
- operator `+`
- operator `+` and `-` of a date or a timestamp and a `datetime.timedelta`
- operator `-`
- operator `-` of two dates or two timestamps of one unit, a duration
- operator `//`
- operator `/`
- unary `-`

polars-shaped (`kpl`):

- `&`
- `abs`
- `expr.dt.total_days()` and `expr.dt.total_seconds()` of a Duration
- `fill_nan` (not built)
- `fill_null`
- `is_nan` (not built)
- `is_not_null`
- `is_null`
- `kpl.lit`
- `lf.select(expr)`
- `lf.with_columns(expr)`
- `round` (not built)
- `|`
- `~`
- comparisons
- operator `%`
- operator `**` (not built)
- operator `*`
- operator `+`
- operator `+` and `-` of a Date or a Datetime and a `datetime.timedelta`
- operator `-`
- operator `-` of two Dates or two Datetimes of one unit, a Duration
- operator `//`
- operator `/`
- unary `-`

### `distinct`

Plan: DISTINCT of whole rows; both skins build a `subset` of fewer columns, and pandas `keep=False` and polars `keep="none"` over one, as a PARTITION_BY (`ROW_NUMBER` or `COUNT` per value) under a FILTER, and pandas `duplicated` as that window `> 1` (dataframe_surface.md, rules section 7).

Engine today: whole rows served by lowering for the key coverage of the grouped sinks; a `subset` of fewer columns, and `duplicated`, are cut as a window (`LOWERING_WINDOW_UNSERVED` for a type the window sink does not serve).

pandas-shaped (`km`):

- `df.drop_duplicates()`
- `df.drop_duplicates(subset=..., keep="first"|"last"|False)`
- `df.duplicated(subset, keep)`, a bool `Series`
- `s.unique()`, refused by name (it gives an array of the rows)

polars-shaped (`kpl`):

- `lf.unique()`
- `lf.unique(subset=..., keep="any"|"none")`

### `errors`

Plan: contract.

Engine today: contract.

pandas-shaped (`km`):

- rules section 6

polars-shaped (`kpl`):

- rules section 6

### `filter`

Plan: FILTER.

Engine today: cut.

pandas-shaped (`km`):

- `df[pred]`, where `pred` is a boolean `Series` of `df`

polars-shaped (`kpl`):

- `lf.filter(pred)`

### `group_by`

Plan: AGGREGATE; pandas adds a SORT above it (`sort=True`) and a FILTER of missing keys below it (`dropna=True`).

Engine today: cut, for the group key types the sinks serve; a grouped sum or mean of a float column is refused when the plan runs, naming its step (the grouped sinks fold no float argument).

pandas-shaped (`km`):

- `.count()`
- `.max()`
- `.mean()`
- `.min()`
- `.size()`
- `.sum()`
- `df.groupby(keys).agg(...)`
- `df.resample(rule, on=column)` with `D`, `W` (`W-SUN`), `MS` and `ME` (`M`) groups by the bucket of a date column, labelled as pandas labels it (komira/_resample.py), with no row order and no empty buckets
- the others (rules section 8, ruling 4)

polars-shaped (`kpl`):

- `.len()`
- `.sum()` and the others
- `lf.group_by(keys).agg(...)`
- `lf.group_by_dynamic(index, every="1d"|"1w"|"1mo", group_by=...)` groups by `col(index).dt.truncate(every)` with polars' default windows

### `in_list`

Plan: the OR of `=` that `col_expr.is_in` and the SQL parser build, which the optimizer folds into `EXPR_IN_LIST` (`Expr.in_list_node`); more than 64 values refused, as the Mojo builder refuses them.

Engine today: in its node.

pandas-shaped (`km`):

- `s.isin([...])`

polars-shaped (`kpl`):

- `expr.is_in([...])`

### `join_anti`

Plan: JOIN, `JOIN_ANTI`; left columns only.

Engine today: cut; a key pair the probe does not compare is refused (`LOWERING_JOIN_UNSERVED`).

pandas-shaped (`km`):

- `df[~df["k"].isin(o["k"])]`

polars-shaped (`kpl`):

- `how="anti"`

### `join_asof`

Plan: ASOF_JOIN.

Engine today: cut (`cut_asof`); the verb that builds the node is not built.

pandas-shaped (`km`):

- `km.merge_asof(l, r, on=..., by=..., direction=...)`; `allow_exact_matches=False` refused (not built)

polars-shaped (`kpl`):

- `lf.join_asof(o, on=..., by=..., strategy="backward"|"forward"|"nearest")` (not built)

### `join_cross`

Plan: JOIN, `JOIN_CROSS`.

Engine today: cut; a cross join that names a key is refused (`LOWERING_JOIN_UNSERVED`).

pandas-shaped (`km`):

- `how="cross"`
- `m = l.merge(r, how="cross")`, then `m[m["v"].between(m["lo"], m["hi"])]`: a range join, the
  cross join under a filter

polars-shaped (`kpl`):

- `how="cross"`
- `lf.join_where(o, *predicates, suffix="_right")`: the cross join under a filter of the predicates

### `join_full`

Plan: JOIN, `JOIN_FULL`; pandas coalesces the `on=` keys.

Engine today: cut; a key pair the probe does not compare is refused (`LOWERING_JOIN_UNSERVED`).

pandas-shaped (`km`):

- `how="outer"`

polars-shaped (`kpl`):

- `how="full"`

### `join_inner`

Plan: JOIN, `JOIN_INNER`, under the skin's naming PROJECT (rules section 8, ruling 8).

Engine today: cut; a key pair the probe does not compare is refused (`LOWERING_JOIN_UNSERVED`).

pandas-shaped (`km`):

- `df.merge(o, left_on=..., right_on=..., how="inner")`
- `df.merge(o, on=..., how="inner")`

polars-shaped (`kpl`):

- `lf.join(o, on=..., how="inner")`

### `join_left`

Plan: JOIN, `JOIN_LEFT`.

Engine today: cut; a key pair the probe does not compare is refused (`LOWERING_JOIN_UNSERVED`).

pandas-shaped (`km`):

- `how="left"`

polars-shaped (`kpl`):

- `how="left"`

### `join_right`

Plan: JOIN, `JOIN_RIGHT`.

Engine today: cut; a key pair the probe does not compare is refused (`LOWERING_JOIN_UNSERVED`).

pandas-shaped (`km`):

- `how="right"`

polars-shaped (`kpl`):

- `how="right"`

### `join_semi`

Plan: JOIN, `JOIN_SEMI`; left columns only.

Engine today: cut; a key pair the probe does not compare is refused (`LOWERING_JOIN_UNSERVED`).

pandas-shaped (`km`):

- `df[df["k"].isin(o["k"])]` (rules section 8, ruling 16)

polars-shaped (`kpl`):

- `how="semi"`

### `json_extract`

Plan: `EXPR_JSON_EXTRACT`.

Engine today: in its node.

pandas-shaped (`km`): none; the cell stays empty by decision.

polars-shaped (`kpl`):

- `expr.str.json_path_match(path)` (not built)

### `limit`

Plan: LIMIT, offset 0 unless `slice`.

Engine today: cut; a limit or an offset above a sort is cut as that range of the sort (SINK_TOPN), an offset over no sort is refused.

pandas-shaped (`km`):

- `df.head(n)`

polars-shaped (`kpl`):

- `lf.head(n)`
- `lf.limit(n)`
- `lf.slice(offset, n)` on an ordered frame

### `math_functions`

Plan: `EXPR_MATH_FN`, `EXPR_MATH_FN2`.

Engine today: in its node.

pandas-shaped (`km`):

- NumPy ufuncs on a `Series` (`np.sqrt(s)`, `np.log(s)`) (not built)
- `**` (not built)

polars-shaped (`kpl`):

- `expr.arccos` (not built)
- `expr.arcsin` (not built)
- `expr.arctan` (not built)
- `expr.ceil` (not built)
- `expr.cos` (not built)
- `expr.exp` (not built)
- `expr.floor` (not built)
- `expr.log(base)` (not built)
- `expr.log10` (not built)
- `expr.log1p` (not built)
- `expr.pow` (not built)
- `expr.sin` (not built)
- `expr.sqrt` (not built)
- `expr.tan` (not built)
- the NumPy ufuncs of the same names (not built)

### `nested_access`

Plan: `EXPR_STRUCT_FIELD`.

Engine today: in its node.

pandas-shaped (`km`):

- `s.struct.field(name)`, or a position, `s.struct.field(0)`

polars-shaped (`kpl`):

- `expr.struct.field(name)`, named by the field
- `lf.unnest(columns)`, each struct column replaced in its place by one column per field

### `null_semantics`

Plan: contract.

Engine today: contract.

pandas-shaped (`km`):

- aggregates that skip NaN (not built)
- rules section 8, rulings 2, 3, 5, 7, 10, 11
- ruling 6 (NaN missing in float columns) for `dropna`
- ruling 6 for `fillna`
- ruling 6 for `isna`
- ruling 6 for `notna`

polars-shaped (`kpl`):

- `fill_nan` (not built)
- `is_nan` (not built)
- ruling 6 for `drop_nulls`
- ruling 6 for `fill_null`
- ruling 6 for `is_not_null`
- ruling 6 for `is_null`
- the same rulings

### `output_dtypes`

Plan: contract.

Engine today: contract.

pandas-shaped (`km`):

- `df.materialize().to_arrow()`
- `df.materialize().to_pandas()`

polars-shaped (`kpl`):

- `lf.collect().to_arrow()`
- `lf.collect().to_polars()`

### `output_nan_null`

Plan: contract.

Engine today: contract.

pandas-shaped (`km`):

- `to_arrow` keeps NULL and NaN apart
- `to_pandas` with NumPy dtypes shows a NULL float as NaN, which is pandas' own form

polars-shaped (`kpl`):

- a NULL and a NaN stay distinct in `to_arrow`
- a NULL and a NaN stay distinct in `to_polars`

### `project`

Plan: PROJECT of column references and aliases.

Engine today: cut.

pandas-shaped (`km`):

- `df.add_prefix`
- `df.add_suffix`
- `df.drop(columns=[...])`
- `df.rename(columns=...)`
- `df[["a", "b"]]`

polars-shaped (`kpl`):

- `lf.drop("a")`
- `lf.rename(...)`
- `lf.select("a", "b")`
- `lf.select(kpl.col("a").alias("b"))`

### `regexp`

Plan: `EXPR_REGEXP`.

Engine today: in its node.

pandas-shaped (`km`):

- `s.str.contains(p, regex=True)`
- `s.str.extract(p, expand=False)` (one group)
- `s.str.fullmatch`
- `s.str.match`
- `s.str.replace(p, v, regex=True)` (every match)

polars-shaped (`kpl`):

- `expr.str.contains(p)` (not built): raises `UnsupportedOperation` unless `literal=True`
- `expr.str.extract(p, group_index)` (not built)
- `expr.str.replace(p, v)`: the first match; `n=1` only; `literal=True` escapes the pattern; `$1`, `${1}`, `$0` and `$$` of `v` read as polars reads them
- `expr.str.replace_all(p, v)`: every match; `v` read as for `replace`

### `scan_arrow_ipc`

Plan: SCAN of the `komira.arrow.ipc` binding (`SOURCE_ARROW`).

Engine today: cut (`SOURCE_ARROW_IPC`, one local Arrow IPC file; a stream is refused). The cut reads one local
File-format file (`ARROW1` magic) whose columns are booleans, integers, floats, strings, binary, dates, times of
seconds to nanoseconds, timestamps with or without a timezone, or dictionary-encoded strings; any other column
type is refused when the file is bound.

pandas-shaped (`km`):

- `km.read_feather(path, columns=None, *, session=None)`

polars-shaped (`kpl`):

- `kpl.scan_ipc(source, *, session=None)`

### `scan_avro`

Plan: SCAN, `SOURCE_AVRO`.

Engine today: cut (`SOURCE_AVRO`, one local file).

pandas-shaped (`km`):

- `km.read_avro(path)` (komira's verb; pandas has none) (not built)

polars-shaped (`kpl`):

- `kpl.scan_avro(path)` (komira's verb; polars reads Avro only eagerly) (not built)

### `scan_az`

Plan: SCAN with the `azure` scheme.

Engine today: as `scan_s3`: a plan over a bound name reads through the session's `StoreScanFs`, and a Mojo caller can hand over an `AzureScanFs`; the plan entry refuses the scan.

pandas-shaped (`km`):

- a reader given an `az://` path (not built): the readers take a local path

polars-shaped (`kpl`):

- a reader given an `az://` path (not built): the readers take a local path

### `scan_csv`

Plan: SCAN of the `komira.csv` binding, `source_kind` the binding's columnar or row layout (the hand-built `read_csv` shape of `komira_pandas_door_e2e` leaves it UNSET).

Engine today: cut (`SOURCE_CSV`, one local file); a file with no header row (`header=None`, `has_header=False`) is cut too, its columns named `column0`, `column1`, ... as DuckDB names them.

pandas-shaped (`km`):

- `km.read_csv(path, sep=",", header="infer", skiprows=None)`

polars-shaped (`kpl`):

- `kpl.scan_csv(path, separator=",", has_header=True)`

### `scan_gs`

Plan: SCAN with the `gcs` scheme.

Engine today: cut, and read through `GcsScanFs` only when a Mojo caller hands `run_plan_with` the opener; not wired from libkomira: its plan entry refuses the scan as for `scan_s3`, and `komira_bind_source` (`komira_add_sql_binding` until ABI 2.0, 2027-01-01) refuses a `gs://` location (`STORAGE_URL_REFUSED`).

pandas-shaped (`km`):

- a reader given a `gs://` path (not built): the readers take a local path

polars-shaped (`kpl`):

- a reader given a `gs://` path (not built): the readers take a local path

### `scan_in_memory`

Plan: SCAN of a table the session registered from the Arrow C stream (rules section 4).

Engine today: not wired from a skin: the plan wire has no in-memory source, and its encoder refuses one (`PLAN_WIRE_UNSUPPORTED_SOURCE_IN_MEMORY`). (libkomira's `komira_register_arrow_stream`, which registered such a table for SQL, was removed in ABI 2.0, 2027-01-01.)

pandas-shaped (`km`):

- `km.from_arrow(data)` (not built)

polars-shaped (`kpl`):

- `kpl.from_arrow(data)` (not built)

### `scan_jsonl`

Plan: SCAN, `SOURCE_NDJSON`.

Engine today: cut (`SOURCE_JSONL`, one local file).

pandas-shaped (`km`):

- `km.read_json(path, lines=True)`; `lines=False` reads one JSON array of records

polars-shaped (`kpl`):

- `kpl.scan_ndjson(path)`

### `scan_orc`

Plan: SCAN, `SOURCE_ORC`.

Engine today: cut (`SOURCE_ORC`, one local file) when the scan's columns were bound from the file's footer, as SQL's `read_orc('path')` binds them; a scan bound with no column is refused at lower (`LOWERING_UNCUTTABLE_NODE`).

pandas-shaped (`km`):

- `km.read_orc(path, columns=None, *, session=None)`: the binding of `komira_orc_binding` (ABI 1.16), the one SQL's `read_orc('path')` scans; `columns=` keeps the named columns in the file's order, as pandas' `read_orc` does; `dtype_backend` and `filesystem` refused

polars-shaped (`kpl`):

- `kpl.scan_orc(path)` (komira's verb; polars has none) (not built)

### `scan_parquet`

Plan: SCAN, `SOURCE_PARQUET`, local files (one file, a glob or a directory; Hive columns detected).

Engine today: cut, for one file or several listed files, Hive columns included; a Hive scan that lists its files lazily (a directory or a partition predicate) is refused at lower (`LOWERING_SCAN_NOT_TOTAL`).

pandas-shaped (`km`):

- `km.read_parquet([paths])`, a list (not built)
- `km.read_parquet(directory)`, a directory (`komira_parquet_source`)
- `km.read_parquet(glob)`, a glob (`komira_parquet_source`)
- `km.read_parquet(path)`, one local file
- `km.read_parquet(komira.files(...))`, a local or object-store source bound on the session (`komira_bind_source`)
- Hive columns when every file has the same keys

polars-shaped (`kpl`):

- `kpl.scan_parquet([paths])`, a list (not built)
- `kpl.scan_parquet(directory)`, a directory
- `kpl.scan_parquet(glob)`, a glob
- `kpl.scan_parquet(path, hive_partitioning=None)`, one local file
- `kpl.scan_parquet(komira.files(...))`, a local or object-store source bound on the session (`hive_partitioning=None` only)
- Hive columns as polars reads them (a directory by default, a glob with `hive_partitioning=True`)

### `scan_s3`

Plan: SCAN with the `s3` scheme.

Engine today: cut. The skins' plan entry (`komira_plan_stream`) reads through `LocalOnlyScanFs`, which refuses the scan at step `execute` (`SCAN_FS_UNSERVED`). A plan reads Parquet objects of a name bound with `komira.files` (`komira_bind_source`; `komira_add_sql_binding` and SQL text over the name were removed in ABI 2.0, 2027-01-01) through the session's `StoreScanFs`, and a Mojo caller of `run_plan_with` can hand over an `S3ScanFs`.

pandas-shaped (`km`):

- a reader given an `s3://` path (not built): the readers take a local path

polars-shaped (`kpl`):

- a reader given an `s3://` path (not built): the readers take a local path

### `scan_sqlite`

Not a capability of the matrix yet, so no cell of it is filled; the section lists the readers.
[database_source.md](database_source.md) designs them.

Plan: SCAN, a binding-backed open kind: `komira.sqlite.table` (`path`, `table`) or `komira.sqlite.query`
(`path`, `query`, `arg.<i>`, and with `partition_on` `partition_column`, `partition_num`,
`partition_lo`, `partition_hi`), or `komira.postgres.table` (`host`, `port`, `database`, `tls`, `schema`,
`table`) or `komira.postgres.query` (the same with `query`), or `komira.mysql.table` (`host`, `port`,
`database`, `tls`, `table`) or `komira.mysql.query` (the same with `query`), with `SOURCE_VARIANT_BINDING`
and the columns learned by a zero-row plan (on Postgres, Parse and Describe only; on MySQL, the
`information_schema` rows of a table or a prepared and closed statement of a query). A Postgres or MySQL
scan names its credential in the binding's `access`.

Engine today: cut, for a local SQLite file: one read-only statement, so one snapshot and one split; with
`partition_on`, one statement per range on one connection, read in order inside one read transaction,
so still one snapshot and one split. The projection and a row limit with no filter are passed to the
scan; the frame's filter is kept above it. For Postgres the read is one `REPEATABLE READ READ ONLY`
transaction and one binary `COPY`, one split; the whole filter is kept above the scan. For MySQL the read
is one `START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY` at `REPEATABLE READ` and one text
resultset, one split; a table read takes the projection, the comparisons the collation rule allows and a
row limit with no filter, and a query read takes nothing pushed.

pandas-shaped (`km`):

- `km.read_sql(sql, con)`, a table name is a table read and any other string a query
- `km.read_sql_query(sql, con, params=None)`, SQLite's own SQL with `?` placeholders; on Postgres and MySQL the query is sent as written and `params` is refused
- `km.read_sql_table(table_name, con, columns=None)`, a whole table; `schema` other than `None` refused on SQLite and MySQL, read on Postgres (`public` when left out)

polars-shaped (`kpl`):

- `kpl.read_database(query, connection, schema_overrides=None)`, a `LazyFrame` of the database's own SQL, over a SQLite file,
  a Postgres database or a MySQL database (the strings `km.read_sql_query` reads);
  `iter_batches`, `batch_size`, `execute_options` and an `infer_schema_length` other than 100 refused
- `kpl.read_database_uri(query, uri, partition_on=None, partition_range=None, partition_num=None,
  schema_overrides=None)`, the same, read in `partition_num` ranges of an integer column with
  `partition_on` (on Postgres on several connections that share one exported snapshot; refused on
  MySQL); a list of queries, `protocol`, `engine`, `execute_options` and `pre_execution_query` refused

### `sort`

Plan: SORT, every key with an explicit `nulls_first` (rules section 8, ruling 5).

Engine today: cut.

pandas-shaped (`km`):

- `df.sort_values(by, ascending=True, na_position="last")`

polars-shaped (`kpl`):

- `lf.sort(by, descending=False, nulls_last=False)`

### `string_functions`

Plan: `EXPR_STRING_OP`, `EXPR_STRING_FN`, `EXPR_STRING_FN_N`, `EXPR_SUBSTRING`.

Engine today: in its node.

The joining, trimming and splitting verbs are built from nodes the engine
runs (python/komira/_text.py), and add none: a join is `concat` under a CASE
whose arm for a NULL operand is that operand (the engine's `concat` skips a
NULL; SQL's `||` uses the string-typed NULL literal instead, and both give the
same answer), `concat_str(ignore_nulls=True)`
is `concat_ws`; a strip is a regular-expression replace of every run of the
characters at the end or ends (a regular expression reads a column only,
where `trim(s, chars)` takes any string, and the frames do not use it yet); a
split into columns is one regular-expression extract per piece, NULL past a
string's last piece (a CASE over `like`, `extract` and `substr`); a split into
a list is `split_to_array`; a partition is two extracts and a CASE over
`strpos`. Those that run a regular expression take a column.

pandas-shaped (`km`):

- `+` of strings, a concatenation, NULL where either side is
- `df[[names]] = pieces`, the columns of a frame a `.str` verb made
- `s.str.cat(others, sep, na_rep)`
- `s.str.contains(p, regex=False)`
- `s.str.endswith`
- `s.str.extract(p)`, a frame with a column per group
- `s.str.len`
- `s.str.lower`
- `s.str.lstrip`
- `s.str.pad`
- `s.str.partition(sep)`
- `s.str.replace(p, v, regex=False)`
- `s.str.rstrip`
- `s.str.slice`
- `s.str.split(p)`, a list per row
- `s.str.split(p, n=n, expand=True)`, a frame of `n + 1` columns
- `s.str.startswith`
- `s.str.strip`
- `s.str.upper`

polars-shaped (`kpl`):

- `+` of strings, a concatenation, null where either side is
- `expr.str.contains(p, literal=True)`
- `expr.str.ends_with`
- `expr.str.len_bytes` (not built)
- `expr.str.len_chars`
- `expr.str.pad_end` (not built)
- `expr.str.pad_start` (not built)
- `expr.str.replace_all(p, v, literal=True)`
- `expr.str.slice` (not built)
- `expr.str.split(by)`
- `expr.str.starts_with`
- `expr.str.strip_chars`
- `expr.str.strip_chars_end`
- `expr.str.strip_chars_start`
- `expr.str.to_lowercase`
- `expr.str.to_uppercase`
- `kpl.concat_str(exprs, separator=..., ignore_nulls=...)`

### `subquery`

Plan: neither library has a subquery inside an expression; a broadcast aggregate is a window.

Engine today: none: no surface reaches it.

pandas-shaped (`km`): none; the cell stays empty by decision.

polars-shaped (`kpl`): none; the cell stays empty by decision.

### `temporal_extract`

Plan: `EXPR_EXTRACT` with the matching unit; pandas `dayofweek` is ISO minus one (Monday 0), polars `weekday` is ISO (Monday 1).

Engine today: in its node.

pandas-shaped (`km`):

- `s.dt.date`
- `s.dt.day`
- `s.dt.day_name()`: the English name of the weekday, a string; `locale=` refused
- `s.dt.dayofweek`
- `s.dt.dayofyear`
- `s.dt.floor(freq)` for one fixed unit; `floor("W")` and the other calendar rules refused, as pandas refuses them (use `df.resample`)
- `s.dt.hour`
- `s.dt.microsecond`
- `s.dt.minute`
- `s.dt.month`
- `s.dt.month_name()`: the English name of the month, a string; `locale=` refused
- `s.dt.quarter`
- `s.dt.second`
- `s.dt.year`

polars-shaped (`kpl`):

- `expr.dt.day` (not built)
- `expr.dt.hour` (not built)
- `expr.dt.microsecond` (not built)
- `expr.dt.millisecond` (not built)
- `expr.dt.minute` (not built)
- `expr.dt.month` (not built)
- `expr.dt.ordinal_day` (not built)
- `expr.dt.quarter` (not built)
- `expr.dt.second` (not built)
- `expr.dt.truncate(every)` for `"1d"`, `"1w"` (from Monday) and `"1mo"`
- `expr.dt.week` (not built)
- `expr.dt.weekday` (not built)
- `expr.dt.year` (not built)
- a multiple of a unit (not built)

### `topn`

Plan: TOPN; ties at the boundary as in rules section 7.

Engine today: cut (SINK_TOPN).

pandas-shaped (`km`):

- `df.nlargest(n, columns)` (not built)
- `df.nsmallest(n, columns)` (not built)
- `df.sort_values(...).head(n)`, which reaches the same `SINK_TOPN` as a LIMIT over a SORT

polars-shaped (`kpl`):

- `lf.bottom_k(k, by=...)`
- `lf.top_k(k, by=...)`

### `topn_per_group`

Plan: PARTITION_TOPN.

Engine today: cut (SINK_PARTITION_TOPN), reached today from SQL's `rn <= K` over ROW_NUMBER or RANK.

pandas-shaped (`km`):

- `df.sort_values(o).groupby(k).head(n)` (not built)

polars-shaped (`kpl`):

- `lf.sort(o).group_by(k).head(n)` (not built)

### `udf_agg`

Plan: `AGG_UDF` over an AGGREGATE `UdfRef`.

Engine today: not wired: no verb builds an aggregate call; lowering refuses `AGG_UDF` (`LOWERING_UNCUTTABLE_NODE`) and a call in a group key or an aggregate's argument (`LOWERING_UDF_UNSERVED`).

pandas-shaped (`km`):

- `df.groupby(k).agg(out=("c", f))` (not built)

polars-shaped (`kpl`):

- `lf.group_by(k).agg(expr.agg_udf(f, return_dtype=...))` (komira's verb) (not built)

### `udf_filter`

Plan: a boolean `WireUdfApply` in a FILTER.

Engine today: refused at lower: `s.map(f)` and `expr.map_elements(f)` build the call (`udf_map`), and lowering refuses a call in a predicate (`LOWERING_UDF_UNSERVED`) and a filter of the UDF kind (`LOWERING_UNCUTTABLE_NODE`).

pandas-shaped (`km`):

- `df[df["x"].map(f)]`

polars-shaped (`kpl`):

- `lf.filter(expr.map_elements(f, return_dtype="bool"))`

### `udf_map`

Plan: a `UdfRef` called by `WireUdfApply`.

Engine today: cut for `s.map(f)` and `s.apply(f)`, whose call `df.assign(name=s.map(f))` makes a whole column (python/komira/_series_map.py; `s.apply(f)` is pandas' apply of a function, `s.map(f)` with `na_action=None`), and for `expr.map_elements(f)` and `expr.map_batches(f, is_elementwise=True)` as a whole column of `with_columns` or `select` (python/komira/pl/_map.py; `map_batches` without `is_elementwise=True`, which polars calls with the whole column, is refused by name, since the engine calls the function per batch); the other spellings are not built. libkomira's plan entry runs an envelope that carries `UdfRef` entries (`SCALAR` or `MAP_BATCHES_COLUMN`) when the session holds a UDF runtime (`komira_udf_runtime_set`) and refuses it with `OPTIMIZED_ENV_RUNTIME_MISSING` at step `bind` when it holds none. Lowering cuts a call that is a whole projection column (`OP_UDF_APPLY`, which the pipeline serves) and refuses one inside a larger expression (`LOWERING_UDF_UNSERVED`).

pandas-shaped (`km`):

- `df.apply(f, axis=1)` (not built)
- `s.apply(f)`
- `s.map(f)`

polars-shaped (`kpl`):

- `expr.map_batches(f, return_dtype=..., is_elementwise=True)`
- `expr.map_elements(f, return_dtype=...)`

### `union`

Plan: UNION of one schema (`concat_schema_check`; rules section 8, ruling 15); a melt or unpivot is a UNION of one PROJECT per value column (the id columns, the column's name as a string literal, the column), its value columns of one type.

Engine today: cut.

pandas-shaped (`km`):

- `df.melt(id_vars, value_vars, var_name, value_name)`
- `km.concat(frames)`
- `km.melt(df, ...)`

polars-shaped (`kpl`):

- `kpl.concat(frames, how="vertical")`
- `lf.unpivot(on, index=, variable_name=, value_name=)`

### `unnest`

Plan: UNNEST of the list column, which keeps an empty list as one row holding NULL with `keep_empty` and a NULL list likewise with `keep_null`: pandas sets both; polars sets `keep_empty` from `empty_as_null` and `keep_null` from `keep_nulls`, as polars 1.44.2 does (`empty_as_null` omitted is true and raises polars' DeprecationWarning).

Engine today: cut as a fused morsel operator; a column that is not a list is refused by name when the plan is built.

pandas-shaped (`km`):

- `df.explode(column)`, one column by name; `ignore_index` accepted and ignored; a list of columns raises `UnsupportedOperation`

polars-shaped (`kpl`):

- `lf.explode(column, empty_as_null=, keep_nulls=)`, one column by name

### `view`

Plan: VIEW_REF.

Engine today: not wired.

pandas-shaped (`km`):

- `km.add_sql_binding(name, df)`, then `km.sql(...)` (not built; removed from the package with the SQL calls, 2026-12-29)
- `km.sql(..., name=df)` (not built; removed from the package with the SQL calls)

polars-shaped (`kpl`):

- `km.add_sql_binding(name, lf)`, then `km.sql(...)` (not built; removed from the package with the SQL calls, 2026-12-29)
- `km.sql(..., name=lf)` (not built; removed from the package with the SQL calls)

### `window`

Plan: PARTITION_BY (`select_broadcasting_aggregates` for a broadcast; LAG and LEAD for a shift); rules section 7 for the order.

Engine today: cut; a key or argument type the window sink does not serve is refused (`LOWERING_WINDOW_UNSERVED`). A TIMESTAMP of any unit is an order key and an argument of LAG, LEAD, FIRST_VALUE, LAST_VALUE and NTH_VALUE (with no default); it is not a partition key.

pandas-shaped (`km`):

- `.bfill()` on an ordered frame
- `.cumsum()` on an ordered frame
- `.diff(periods)` on an ordered frame
- `.ffill()` on an ordered frame
- `.interpolate()` on an ordered frame
- `.pct_change(periods)` on an ordered frame
- `.rank(method="average"|"dense"|"first"|"max"|"min", pct=False|True)`; `"first"` on an ordered frame
- `.rolling(n, min_periods=1).mean()` on an ordered frame
- `.shift(periods)` on an ordered frame
- `GroupBy.diff(periods)` on an ordered frame
- `GroupBy.shift(periods)` on an ordered frame
- `df.groupby(k)[c].transform("sum")`
- a `Series` aggregate used inside `assign`

polars-shaped (`kpl`):

- `backward_fill` with an order (`order_by=` or an ordered frame)
- `cum_count` with an order (`order_by=` or an ordered frame)
- `cum_max` with an order (`order_by=` or an ordered frame)
- `cum_min` with an order (`order_by=` or an ordered frame)
- `cum_sum` with an order (`order_by=` or an ordered frame)
- `diff(n, null_behavior="ignore")` with an order (`order_by=` or an ordered frame)
- `expr.over(keys)`
- `forward_fill` with an order (`order_by=` or an ordered frame)
- `interpolate` with an order (`order_by=` or an ordered frame)
- `rank(method="average"|"dense"|"max"|"min")`
- `rank(method="ordinal")` with an order (`order_by=` or an ordered frame)
- `rolling_max` with an order (`order_by=` or an ordered frame)
- `rolling_mean` with an order (`order_by=` or an ordered frame)
- `rolling_min` with an order (`order_by=` or an ordered frame)
- `rolling_sum` with an order (`order_by=` or an ordered frame)
- `shift(n)` with an order (`order_by=` or an ordered frame)
- an aggregate beside a row-wise value in `select`, `with_columns` or `filter` (a broadcast)

### `write_csv`

Plan: the envelope's `write_target`, CSV.

Engine today: run by `run_plan_write`: libkomira's plan entry writes a local CSV file, the bytes SQL's `COPY ... TO` writes, and answers `Count`.

pandas-shaped (`km`):

- `df.to_csv(path)`; `index=` has no effect, `sep=","` and `header=True` taken, other values refused

polars-shaped (`kpl`):

- `lf.sink_csv(path)`; options other than the writer's one value refused

### `write_jsonl`

Plan: the envelope's `write_target`, JSON Lines.

Engine today: run by `run_plan_write`: libkomira's plan entry writes a local JSON Lines file, the bytes SQL's `COPY ... TO` writes, and answers `Count`.

pandas-shaped (`km`):

- `df.to_json(path, orient="records", lines=True)`; other forms refused

polars-shaped (`kpl`):

- `lf.sink_ndjson(path)`

### `write_parquet`

Plan: the envelope's `write_target`, Parquet.

Engine today: run by `run_plan_write`: libkomira's plan entry writes a local Parquet file, the bytes SQL's `COPY ... TO` writes, and answers `Count`. With partition columns on the write target (`WireWriteTarget.partition_by`, format version 7) it writes the Hive-partitioned directory SQL's `COPY ... (PARTITION_BY (...))` writes.

pandas-shaped (`km`):

- `df.to_parquet(path)`
- `df.to_parquet(path, partition_cols=[...])`, or one name as a str

polars-shaped (`kpl`):

- `lf.sink_parquet(path)`; `compression` zstd by default
- `lf.sink_parquet(kpl.PartitionBy(path, key=[...], include_key=False))`, polars' own path object; `key`
  may be one name as a str

### `write_database`

Plan: the envelope's `write_target`, the `database` case (a SQLite file, a table name and one of four modes), under `format_version` 8 ([database_table_write.md](database_table_write.md)).

Engine today: run by the plan door's database write: the rows are written in one transaction through `db_sqlite`, and the engine answers `Count`.

pandas-shaped (`km`):

- `df.to_sql(name, con, *, schema=None, if_exists="fail", index=True, index_label=None, chunksize=None, dtype=None, method=None)` returns the rows written; `con` is a `sqlite:` connection string; `schema`, `index_label`, `dtype` and a callable `method` are refused, and `index` and `chunksize` are accepted and change nothing

## Verbs that reach a capability through another row

These verbs have no capability of their own. Each one builds the plan of the capability named:

| verb | pandas-shaped | polars-shaped | capability |
|---|---|---|---|
| frame rename | `rename(columns=)`, `add_prefix`, `add_suffix` | `rename(mapping)` | `project` |
| drop columns | `drop(columns=[...])`, `drop([...], axis=1)`; `errors="ignore"` skips a name the frame lacks | `drop("a", "b")`; `strict=False` skips one | `project` of the columns kept |
| drop rows with a missing value | `dropna(subset=None, how="any")` | `drop_nulls(subset=None)` | `filter` (`drop_nulls_predicate`) |
| find missing values | `df.isna()`, `df.notna()`, `s.isna()`, `s.notna()` (NaN missing in a float column) | `is_null()`, `is_not_null()`; `is_nan()` not built | `computed_column` |
| fill missing values | `fillna(v)` or `fillna({col: v})` | `fill_null(v)`; `fill_nan(v)` not built | `computed_column` |
| replace values, or turn them into NULL | `df.replace(to_replace, value)` with a value, a list, `{col: old}` or, with no value, `{old: new}` and `{col: {old: new}}`; `s.replace(...)`; `regex=True` and `inplace=True` refused | `kpl.when(c.is_in([...])).then(None).otherwise(c)`; `expr.replace` not built | `computed_column` (`EXPR_WHEN`) |
| count values per key | `df.groupby(c).size().sort_values("size", ascending=False)`: `s.value_counts()` is refused by name, since pandas gives a `Series` indexed by value and a komira `Series` has no index (rules section 8, ruling 1) | `lf.group_by(c).len()` | `group_by`, `sort` |
| distinct count | `nunique()` | `n_unique()` | `aggregate`, `group_by` |
| median, standard deviation, variance | `median()`, `std()`, `var()` (`ddof=1` the sample one, `ddof=0` the population one; other `ddof` refused by name); `Series.quantile(q)`, which runs at once and returns a float | `median()`, `std()`, `var()` (`ddof=1` or `0`; other `ddof` refused by name) | `aggregate`, `group_by` |
| last rows of an ordered frame | `tail(n)` | `tail(n)` | `topn` (rules section 7) |
| copy | `df.copy()` returns an equal frame | none: frames are values | none |
| render the plan | `explain()` | `explain()` | none |
| frame columns and types | `columns`, `dtypes` | `columns`, `schema` | none |

## dtypes

A dtype argument is either a `pyarrow.DataType`, or one of these names, each meaning the pyarrow type of
the same name:

- `bool`
- `int8`, `int16`, `int32`, `int64`
- `uint8`, `uint16`, `uint32`, `uint64`
- `float32`, `float64`
- `string`, `binary`

The Arrow date is pandas' spelling, `"date32[pyarrow]"` (or `"date32[day][pyarrow]"`, or
`pd.ArrowDtype(pa.date32())`). On a string column it reads text as pandas does, which casts through pyarrow:
exactly `YYYY-MM-DD`, a missing value stays missing, and any other text fails the query. A bare `"date32"` and
`pa.date32()` are `TypeError`s, as they are in pandas 3.0.6. The plan carries that grammar with the engine's own
operators: text that is not ten characters of `YYYY-MM-DD` is prefixed with words the date cast cannot read, so the
query fails naming it, and text of that shape takes the date cast, where DuckDB's grammar and pyarrow's agree. Text
in any other format is read by `to_datetime(s, format=...)`.

The pandas-shaped skin also takes pandas' spellings of those: `"Int64"` and the other capitalised
integer and float names (`"UInt8"`, `"Float64"`, ...), `"boolean"`, and `"str"`, and Python's types `bool`, `int` (int64), `float` (float64) and
`str` (string). `"object"` and `"category"` are refused by name, because neither
names one Arrow type.

A cast from a string to `int32`, `int64`, `float32` or `float64` reads the text as the skin's
library reads it, not as SQL `CAST` does (`python/komira/_text_numbers.py`). `astype` reads it with
Python's `int()` and `float()`, as pandas does: spaces around the number (ASCII and Unicode), `_`
between digits, and for a float a `.`, an exponent, `inf`, `infinity` and `nan`; a `float32` is the
`float64` rounded again, as numpy rounds it. polars `cast` reads ASCII only: a sign and digits, and
for a float a `.`, an exponent, `inf`, `infinity` and `nan`; a `float32` is rounded once. Text the
library does not read fails the query, naming the text, or is null under `strict=False`. The one
departure: Python reads the decimal digits of every script (`'٣'` is 3), and `astype` reads `0`-`9`
only: a text that fails and holds a character outside ASCII says so in its message.

## The refusal tables

Each entry is a name that a skin does not define, together with the text of the `AttributeError` it
raises (rules section 5). In a message, `<name>` stands for the name that was looked up. A name in no
table raises Python's own `AttributeError`. A test checks every entry by its full text. Each table
has one row per name, the rows in name order ignoring case.

A verb that does exist but refuses some arguments, or an unordered frame, is not listed here. It raises
`UnsupportedOperation` at the call.

### Module `komira`

| name | message |
|---|---|
| `get_dummies` | `komira.<name>() is not supported yet: the plan has no node for it` |
| `Index` | `komira frames have no index` |
| `merge_ordered` | `merge_ordered() fills by row order, which a frame does not have; use merge() then sort_values()` |
| `MultiIndex` | `komira frames have no index` |
| `NamedAgg` | `use a tuple: agg(out=("column", "func"))` |
| `RangeIndex` | `komira frames have no index` |
| `to_numeric` | `komira.<name>() is not supported; cast a column with s.astype(...)` |

### Module `komira.pl`

| name | message |
|---|---|
| `count` | `komira.pl.count() is refused: it named both questions in polars; say komira.pl.len() for rows or komira.pl.col(name).count() for non-null values` |
| `DataFrame` | `komira.pl has no eager frame: a LazyFrame runs at .collect(), which returns a Result` |
| `read_avro` | `komira does not read Avro files` |
| `read_csv` | `komira.pl frames are lazy: use komira.pl.scan_<format>(...) and run it with .collect()` |
| `read_ipc` | `komira.pl frames are lazy: use komira.pl.scan_ipc(...) and run it with .collect()` |
| `read_ndjson` | `komira.pl frames are lazy: use komira.pl.scan_<format>(...) and run it with .collect()` |
| `read_parquet` | `komira.pl frames are lazy: use komira.pl.scan_<format>(...) and run it with .collect()` |

In the lazy `read_*` message, `<format>` is the format of the name looked up (`parquet`, `csv`,
`ndjson`). `read_avro` names no `scan_*`, since `komira.pl` has none for that format: it says komira does not
read Avro files (SQL's `read_avro` reads one local Avro file; the frame verbs do not). `read_ipc`
points at `komira.pl.scan_ipc`, which reads a local Arrow IPC file.

### `DataFrame` and `Series`

| name | on | message |
|---|---|---|
| `at` | both | `.<name> selects by index label or position, and komira frames have no index: filter with df[pred], or sort_values(...).head(n)` |
| `bfill` | `DataFrame` | `DataFrame.<name>() of every column is not supported yet: take one column, as df["column"].<name>()` |
| `cat` | `Series` | `the .<name> accessor is not supported: komira has no categorical or sparse dtype` |
| `collect` | `DataFrame` | `.collect() is the polars-shaped skin's word; this frame runs at .materialize()` |
| `compute` | `DataFrame` | `.compute() is dask's word; this frame runs at .materialize()` |
| `describe` | `DataFrame` | `.<name>() reports on a pandas object; run with materialize(), then call to_pandas().<name>()` |
| `diff` | `DataFrame` | `DataFrame.<name>() of every column is not supported yet: take one column, as df["column"].<name>()` |
| `empty` | `DataFrame` | `.<name> needs a query to run: count rows with df.agg(n=(column, "size")).materialize()` |
| `eval` | `DataFrame` | `.<name>() takes an expression as text, which komira does not parse; write df[df["a"] > 1]` |
| `expanding` | both | `.<name>() is not supported yet` |
| `ffill` | `DataFrame` | `DataFrame.<name>() of every column is not supported yet: take one column, as df["column"].<name>()` |
| `iat` | both | `.<name> selects by index label or position, and komira frames have no index: filter with df[pred], or sort_values(...).head(n)` |
| `iloc` | both | `.<name> selects by index label or position, and komira frames have no index: filter with df[pred], or sort_values(...).head(n)` |
| `index` | both | `komira frames have no index` |
| `info` | `DataFrame` | `.<name>() reports on a pandas object; run with materialize(), then call to_pandas().<name>()` |
| `interpolate` | `DataFrame` | `DataFrame.<name>() of every column is not supported yet: take one column, as df["column"].<name>()` |
| `item` | both | `.<name> needs the rows: run the frame with materialize(), then convert the Result with to_pandas()` |
| `items` | both | `.<name> needs the rows: run the frame with materialize(), then convert the Result with to_pandas()` |
| `iterrows` | both | `.<name> needs the rows: run the frame with materialize(), then convert the Result with to_pandas()` |
| `itertuples` | both | `.<name> needs the rows: run the frame with materialize(), then convert the Result with to_pandas()` |
| `join` | `DataFrame` | `DataFrame.join joins on the index, which komira frames do not have; use merge(other, on=...)` |
| `loc` | both | `.<name> selects by index label or position, and komira frames have no index: filter with df[pred], or sort_values(...).head(n)` |
| `memory_usage` | `DataFrame` | `.<name>() reports on a pandas object; run with materialize(), then call to_pandas().<name>()` |
| `pct_change` | `DataFrame` | `DataFrame.<name>() of every column is not supported yet: take one column, as df["column"].<name>()` |
| `plot` | both | `.plot needs the rows: use materialize().to_pandas().plot` |
| `query` | `DataFrame` | `.<name>() takes an expression as text, which komira does not parse; write df[df["a"] > 1]` |
| `reindex` | both | `komira frames have no index` |
| `reset_index` | both | `komira frames have no index` |
| `sample` | both | `.sample() is not supported: it picks rows at random, and a plan names no random rows` |
| `set_index` | both | `komira frames have no index` |
| `shape` | `DataFrame` | `.<name> needs a query to run: count rows with df.agg(n=(column, "size")).materialize()` |
| `shift` | `DataFrame` | `DataFrame.<name>() of every column is not supported yet: take one column, as df["column"].<name>()` |
| `size` | `DataFrame` | `.<name> needs a query to run: count rows with df.agg(n=(column, "size")).materialize()` |
| `sort_index` | both | `komira frames have no index` |
| `sparse` | `Series` | `the .<name> accessor is not supported: komira has no categorical or sparse dtype` |
| `stack` | `DataFrame` | `.<name>() is not supported yet: the plan has no node for it` |
| `T` | `DataFrame` | `.<name>() is not supported yet: the plan has no node for it` |
| `to_arrow` | `DataFrame` | `a komira DataFrame is a plan: run it with .materialize(), then call .<name>() on the Result` |
| `to_dict` | `DataFrame` | `.<name>() is pandas' own: run with materialize(), then call to_pandas().<name>()` |
| `to_excel` | `DataFrame` | `.<name>() is pandas' own: run with materialize(), then call to_pandas().<name>()` |
| `to_list` | both | `.<name> needs the rows: run the frame with materialize(), then convert the Result with to_pandas()` |
| `to_markdown` | `DataFrame` | `.<name>() is pandas' own: run with materialize(), then call to_pandas().<name>()` |
| `to_numpy` | both | `.<name> needs the rows: run the frame with materialize(), then convert the Result with to_pandas()` |
| `to_pandas` | `DataFrame` | `a komira DataFrame is a plan: run it with .materialize(), then call .<name>() on the Result` |
| `to_polars` | `DataFrame` | `a komira DataFrame is a plan: run it with .materialize(), then call .<name>() on the Result` |
| `to_records` | `DataFrame` | `.<name>() is pandas' own: run with materialize(), then call to_pandas().<name>()` |
| `to_string` | `DataFrame` | `.<name>() is pandas' own: run with materialize(), then call to_pandas().<name>()` |
| `tolist` | both | `.<name> needs the rows: run the frame with materialize(), then convert the Result with to_pandas()` |
| `transpose` | `DataFrame` | `.<name>() is not supported yet: the plan has no node for it` |
| `unique` | `Series` | `.<name>() gives the distinct values as an array in pandas, which needs the rows, and a komira Series is part of a plan: select the column as a frame and drop its duplicates, as df[[column]].drop_duplicates(), then run it with materialize()` |
| `unstack` | `DataFrame` | `.<name>() is not supported yet: the plan has no node for it` |
| `value_counts` | `Series` | `.<name>() gives a Series indexed by the values in pandas, and a komira Series has no index: count the rows per value with df.groupby(column).size(), and sort them with sort_values("size", ascending=False)` |
| `values` | both | `.<name> needs the rows: run the frame with materialize(), then convert the Result with to_pandas()` |

### `GroupBy`

| name | message |
|---|---|
| `cumcount` | `.<name>() is not supported yet; use min() or max() of an ordered key` |
| `filter` | `GroupBy.filter() is not supported yet; aggregate, then filter the result` |
| `first` | `.<name>() is not supported yet; use min() or max() of an ordered key` |
| `get_group` | `.<name> needs a query to run; aggregate with .size() and materialize()` |
| `groups` | `.<name> needs a query to run; aggregate with .size() and materialize()` |
| `indices` | `.<name> needs a query to run; aggregate with .size() and materialize()` |
| `last` | `.<name>() is not supported yet; use min() or max() of an ordered key` |
| `ngroups` | `.<name> needs a query to run; aggregate with .size() and materialize()` |
| `nth` | `.<name>() is not supported yet; use min() or max() of an ordered key` |
| `ohlc` | `.<name>() is not supported: komira has no time index` |
| `resample` | `GroupBy.resample() is not supported yet: resample the frame with df.resample(rule, on=column), which groups by the bucket alone` |

### `LazyFrame`, `LazyGroupBy`, `Expr` and `ExprDateTimeNameSpace`

| name | on | message |
|---|---|---|
| `apply` | `Expr` | `Expr.apply is not a polars verb; use map_elements(f, return_dtype=...)` |
| `cache` | `LazyFrame` | `.<name>() is not supported: komira runs a plan only at .collect()` |
| `collect_async` | `LazyFrame` | `.<name>() is not supported: komira runs a plan only at .collect()` |
| `day` | `ExprDateTimeNameSpace` | `.dt.<name>() is not supported yet: komira.pl's dt has truncate(every), epoch(time_unit), total_days() and total_seconds(); the pandas-shaped frame's .dt has the date parts` |
| `fetch` | `LazyFrame` | `a LazyFrame is a plan: run it with .collect(), then convert the Result` |
| `first` | `Expr`, `LazyGroupBy` | `.<name>() is not supported yet; use .min() or .max() of an ordered key` |
| `hour` | `ExprDateTimeNameSpace` | `.dt.<name>() is not supported yet: komira.pl's dt has truncate(every), epoch(time_unit), total_days() and total_seconds(); the pandas-shaped frame's .dt has the date parts` |
| `last` | `Expr`, `LazyGroupBy` | `.<name>() is not supported yet; use .min() or .max() of an ordered key` |
| `materialize` | `LazyFrame` | `.materialize() is the pandas-shaped skin's word; this frame runs at .collect()` |
| `minute` | `ExprDateTimeNameSpace` | `.dt.<name>() is not supported yet: komira.pl's dt has truncate(every), epoch(time_unit), total_days() and total_seconds(); the pandas-shaped frame's .dt has the date parts` |
| `month` | `ExprDateTimeNameSpace` | `.dt.<name>() is not supported yet: komira.pl's dt has truncate(every), epoch(time_unit), total_days() and total_seconds(); the pandas-shaped frame's .dt has the date parts` |
| `ordinal_day` | `ExprDateTimeNameSpace` | `.dt.<name>() is not supported yet: komira.pl's dt has truncate(every), epoch(time_unit), total_days() and total_seconds(); the pandas-shaped frame's .dt has the date parts` |
| `profile` | `LazyFrame` | `.<name>() is not supported: komira runs a plan only at .collect()` |
| `quarter` | `ExprDateTimeNameSpace` | `.dt.<name>() is not supported yet: komira.pl's dt has truncate(every), epoch(time_unit), total_days() and total_seconds(); the pandas-shaped frame's .dt has the date parts` |
| `second` | `ExprDateTimeNameSpace` | `.dt.<name>() is not supported yet: komira.pl's dt has truncate(every), epoch(time_unit), total_days() and total_seconds(); the pandas-shaped frame's .dt has the date parts` |
| `sort_by` | `Expr` | `Expr.sort_by() is not supported: the plan carries no order inside an expression; sort the frame instead` |
| `to_arrow` | `LazyFrame` | `a LazyFrame is a plan: run it with .collect(), then convert the Result` |
| `to_pandas` | `LazyFrame` | `a LazyFrame is a plan: run it with .collect(), then convert the Result` |
| `to_polars` | `LazyFrame` | `a LazyFrame is a plan: run it with .collect(), then convert the Result` |
| `weekday` | `ExprDateTimeNameSpace` | `.dt.<name>() is not supported yet: komira.pl's dt has truncate(every), epoch(time_unit), total_days() and total_seconds(); the pandas-shaped frame's .dt has the date parts` |
| `with_column` | `LazyFrame` | `with_column() is not a polars verb; use with_columns()` |
| `year` | `ExprDateTimeNameSpace` | `.dt.<name>() is not supported yet: komira.pl's dt has truncate(every), epoch(time_unit), total_days() and total_seconds(); the pandas-shaped frame's .dt has the date parts` |
