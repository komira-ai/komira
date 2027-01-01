# The Python DataFrame surface: skins, verbs and refusals

Status: design, partly built. The Python package is under [`python/komira/`](../../python/komira/), and
its private layers of this surface are built: the plan node tree (`komira._ops`), the plan encoder
(`komira._plan`), which writes a `komira.plan.v1.WirePlanEnvelope` with each node's output schema, the
capture of a user function (`komira._capture`) and the UDF worker runtime (`komira._udf`). Both skins are built
in part, in `python/komira/_frame.py` and `python/komira/pl/`, and `materialize` and `collect` run the plan
through `komira_plan_stream`. What each skin does today is one page per feature under
[python/docs/](../../python/docs/dataframe/overview.md), and what each capability has and lacks is its
section of the capability map in [dataframe_surface_verbs.md](dataframe_surface_verbs.md); this paragraph lists
neither. The verbs, the plan each one builds and
its matrix cell are in [dataframe_surface_verbs.md](dataframe_surface_verbs.md). This document gives
the rules those verbs follow.

SQL is not a surface of the package: `Session.sql` and `add_sql_binding` (removed from the Python package 2026-12-29) and
the other SQL calls this document names were removed with SQL from the SDKs and, in ABI 2.0 (2027-01-01), from `libkomira`
([sql_frontend.md](sql_frontend.md)). Where a rule or a row below names one, it is the design as written.

## What problem does this solve?

The first release of the Python package (`import komira`) was SQL-first (a `Session`, `sql()`, and a
`Result` read through Arrow), before SQL left the package. The DataFrame surfaces come next. The plan builder and the plan encoder are built, as private
modules. Several pull requests build the rest: the frame core, group-by, joins and windows, the polars-shaped skin, and the
verbs pandas users reach for first (`fillna`, `dropna`, `concat`, `rename`, `astype`). Each of those
pull requests needs the same answers first:

- which verbs each skin has, and which plan each verb builds;
- what a skin does with a pandas or polars name it does not support;
- where pandas and polars answer differently from the plan, which answer each skin gives.

This document answers them by porting the earlier, never-published SDK's DataFrame surface design and
mapping it to the matrix rows. Where the port keeps that design's answer, this document states it once.
Every point where the port differs from the earlier SDK is listed, with its reason, in
[section 12](#12-rulings-that-differ-from-the-earlier-sdk). The [Python package design](python_package.md) fixes
the rest, and this document uses its names: the package
layout; the two skins and their modules; `Session` and `Result`; and `KomiraError`,
`UnsupportedOperation` and their fields.

The evidence that the surface is missing today:

- The Python package has no frame, reader, `Series` or `komira.pl`: it exports only `Session`,
  `Result`, the error classes, `__version__` and `abi_version` (`python/komira/__init__.py`).
- The Mojo side already has plan builders for five DataFrame verbs that the earlier, never-published
  Python SDK did not have: `with_columns`, `rename`, `drop_nulls`, `concat` and a frame alias
  ([src/sdk/README.md](../../src/sdk/README.md); the files are `src/sdk/dataframe_*.mojo`).
- The plan shapes that a pandas-shaped and a polars-shaped frontend emit for seventeen programs are
  pinned, without Python, by [komira_pandas_door_e2e](../../src/tests/e2e/komira_pandas_door_e2e/).
- The pandas and polars rows of the [surface capability matrix](../surface_capability_matrix.md) are
  filled, a cell at a time, by the tests of `src/tests/e2e/pandas_e2e` and `polars_e2e` (section 10);
  the matrix's census lists the cells still empty.

These are fixed before this design and not reopened here:

- the first release was SQL-first, before SQL left the package;
- there are two skins, each building a logical plan and submitting it through `libkomira`'s plan
  entry, never as SQL text;
- Python UDFs run in zygote worker processes;
- the client optimizes, and a job manager accepts only a serialized optimized plan.

The surface implements the pinned versions pandas 3.0.6 and polars 1.44.2
([third_party/python/README.md](../../third_party/python/README.md)).

## The decisions

### 1. Two skins over one builder

- **The pandas-shaped skin** is the top level of `komira`, beside the first release's names. It has
  frames with subscripts and bound columns: `df[df["x"] > 3]`,
  `df.groupby("k").agg(total=("v", "sum"))`, `.materialize()`.
- **The polars-shaped skin** is the submodule `komira.pl`, the package's one public submodule. It has lazy
  frames and unbound expressions: `pl.scan_parquet(...)`, `.filter(pl.col("x") > 3)`,
  `.group_by("k").agg(pl.col("v").sum())`, `.collect()`.

Here `komira` is written `km` and `komira.pl` is written `kpl`.

Both skins build one private node tree, and one private encoder turns the tree into plan bytes. Neither
skin has an intermediate form of its own. So a program that means the same thing in both skins builds
the same bytes. A test holds this (section 11), and
[komira_pandas_door_e2e](../../src/tests/e2e/komira_pandas_door_e2e/) already checks it on the Mojo
side for `groupby(sort=False)` against `group_by`.

The public names of each module:

| module | names it adds |
|---|---|
| `komira` | `DataFrame`, `Series`, `GroupBy`, `col` (pandas 3's `pd.col`), `concat`, `melt`, `merge_asof`, `from_arrow`; the readers `read_parquet`, `read_csv`, `read_json`, `read_feather`, `read_orc`, `read_avro` |
| `komira` | the database reader `read_sql` |
| `komira` | the database reader `read_sql_query` |
| `komira` | the database reader `read_sql_table` |
| `komira.pl` | `LazyFrame`, `LazyGroupBy`, `Expr`, `col`, `lit`, `when`, `len`, `concat`, `concat_str`, `from_arrow`; the readers `scan_parquet`, `scan_csv`, `scan_ndjson`, `scan_ipc`, `scan_orc`, `scan_avro` |
| `komira.pl` | the database reader `read_database` |
| `komira.pl` | the database reader `read_database_uri` |
| `komira.pl` | `PartitionBy`, the path of a partitioned `sink_parquet` |

The names `files`, `iceberg`, the credential classes, `AMBIENT`, `ANONYMOUS` and `read_table`'s catalog
argument belong to [credentials_and_writes.md](credentials_and_writes.md), and are reserved here.

- `komira.__all__` gains the names of the first row, and `komira.pl.__all__` holds the second. Every
  other module of the package stays private.
- There is no eager frame class. A frame is a plan, and running it gives the first release's `Result`.
- The polars-shaped readers keep polars' lazy word `scan_*`. polars' eager `read_*` names are refused
  in `komira.pl` with the `scan_*` spelling (the refusal tables). `scan_orc` and `scan_avro` are komira's
  own: polars has no lazy reader for either. The one exception is the database readers
  `read_database` and `read_database_uri`: polars has no lazy database reader, so there is no `scan_*`
  name to point at, and the two keep polars' names and return a `LazyFrame`
  ([database_source.md](database_source.md), decision 12).

### 2. Every frame is lazy

No verb runs a query. A verb returns a new frame, or a new expression, holding a larger plan. A query
runs only at a **terminal**:

| terminal | pandas-shaped | polars-shaped |
|---|---|---|
| run, and return the rows as a `Result` | `DataFrame.materialize()` | `LazyFrame.collect()` |
| run, and write the rows to a file | `to_parquet`, `to_csv`, `to_json(orient="records", lines=True)` | `sink_parquet`, `sink_csv`, `sink_ndjson` |
| run, and write the rows to a database table | `to_sql` | |
| render the plan without running it | `explain()` | `explain()` |

- **Each skin has one verb that runs a frame, and it returns `Result`**, the class the removed `sql()` returned. A
  `Result` is read once, through `to_arrow`, `to_reader`, `to_pandas`, `to_polars` or
  `__arrow_c_stream__`. So `df.materialize().to_pandas()` and `lf.collect().to_polars()` are the full
  spellings.
  - The pandas skin keeps the earlier SDK's word `materialize`.
  - Each skin's word is refused on the other skin's frame, by a message that names the right word.
  - A frame has no `to_pandas` of its own. The refusal tables point at the terminal.
- **Calling a terminal twice runs the plan twice.** A frame is a plan, and a plan can run again. A
  `Result` can be read only once. Nothing is cached.
- **No dunder runs a query.** `len(df)`, `bool(df)`, `iter(df)`, `df.__array__()` and
  `df.__arrow_c_stream__()` raise `UnsupportedOperation`, and the message names the terminal.
  `repr(df)` prints the column names and types, and runs nothing.
- **A notebook shows a frame as its plan's schema, and a `Result` as its first rows.**
  `df._repr_html_()` is a table of the column names over their types and a line saying the frame
  has not run; it runs nothing and shows no SQL. `Result._repr_html_()` shows at most the first ten
  rows, and says when there are more. It reads them from the stream, at most one batch past them,
  and keeps them, so the `Result` stays unread: a terminal called after the display still reads
  every row, once. A `Series` has no HTML display.
- **A reduction is lazy too.** `df["v"].sum()` is not a number: it is a `Series` aggregate. A
  `Series` aggregate works inside `assign`, inside `df[...]` and inside `agg`. The number comes from a
  terminal: `df.agg(total=("v", "sum")).materialize()`. This is a departure from pandas (section 8,
  ruling 1).
  The exceptions are the Series statistics `median()`, `quantile(q)`, `std(ddof=1)` and
  `var(ddof=1)`: pandas gives a number, so each runs a one-row aggregate (`median`, `quantile_cont`,
  `stddev_samp` or `stddev_pop`, `var_samp` or `var_pop`) over the Series' frame at once and returns a
  Python float (NaN when there is no answer, as for a Series with no values). `quantile` takes one
  `q` in [0, 1] and `interpolation="linear"`; `std` and `var` take `ddof` 0 or 1. A list of fractions,
  another interpolation, another `ddof` and `skipna=False` are refused by name.
- **`explain()` returns the engine's render of the plan** (`komira_plan_render`) as text. No SQL text
  exists anywhere on this path (section 3).
- **The schema is known at every step.** A reader reads the file's schema when it is called, through
  `libkomira`'s schema calls. Every verb derives its output schema by the plan's rules. So `columns`,
  `dtypes` (pandas) and `schema` (polars) run nothing. A column that does not exist is refused at the
  verb that names it, not at the terminal.

The frames are immutable, except for one pandas idiom:

- `df["x"] = expr` replaces the frame's plan with the plan of `df.assign(x=expr)`.
- A `Series` taken from `df` before that assignment is **stale**. Using it afterwards raises
  `UnsupportedOperation`. Real pandas would use the old values, aligned by index. A lazy frame has
  neither old values nor an index.
- No other verb changes a frame in place. `inplace=True` is refused wherever pandas offers it.

### 3. The plan, the encoder and the door

- A frame's plan is a tree of the private node classes. Each verb appends nodes, and nothing renders SQL
  text.
- SQL the user writes was, until ABI 2.0 (2027-01-01), a different entry of `libkomira`, `komira_sql_stream`, where the library turned
  the text into a logical plan; ABI 2.0 (2027-01-01) removed it, and SQL runs in the SQL shell, which sends a plan.
  A frame never went through it.
- At a terminal, the encoder writes the tree as a `komira.plan.v1.WirePlanEnvelope`
  ([src/plan_proto/plan.proto](../../src/plan_proto/plan.proto)), using the generated protobuf modules
  under `komira/plan/v1/`. The encoder is built (`komira._plan.encode_plan`); the package does not ship
  the generated modules yet. The session sends the bytes through the plan entry, `komira_plan_stream`
  (`libkomira` ABI 1.8), which the session's `_plan_stream` and `_plan_write` call.
  - The plan entry decodes the bytes with `plan_wire`, binds the scans, optimizes, lowers, runs, and
    returns an Arrow C stream.
  - A write terminal sets the envelope's `write_target` (format version 5, or 7 when the target carries
    partition columns: `to_parquet(partition_cols=)`, `sink_parquet(kpl.PartitionBy(...))`). The plan entry
    writes the file, or the Hive-partitioned directory, and answers the one-row `Count` stream, which the terminal reads and drops, returning `None`
    ([credentials_and_writes.md §10](credentials_and_writes.md#10-writes)). Built for the pandas-shaped
    skin, and for the polars-shaped `sink_csv`, `sink_parquet` and `sink_ndjson` of `komira.pl`.
  - protobuf becomes a required dependency of the package with this surface, beside pyarrow, as the
    Python package design says. Its range is `PROTOBUF_REQUIREMENT` in `python/dependencies.bzl`, which
    the wheel of the release that first ships the plan modules declares.
- **The encoder writes every node's `output_schema`.** The decoder rebuilds each node through its
  `LogicalPlan` factory and refuses a schema the factory does not derive
  (`PLAN_WIRE_OUTPUT_SCHEMA_DIVERGED` in `src/plan_wire/plan_wire_codec.mojo`). So the builder derives
  output types by the plan's rules ([query_semantics_types.md](query_semantics_types.md)). If the Python
  derivation and the Mojo one disagree, the query is refused by name, never answered wrongly.
- **A verb that has a Mojo builder builds that builder's plan.** The builders are in `src/sdk` and
  `src/plan_expr/col_expr.mojo`, and the bytes test of section 11 holds the two plans equal.
  - The Mojo builders are the reference, because the Mojo surface and the plan decoder already share
    them.
  - Where a ruling of section 8 makes a skin answer its library's question and the Mojo builder answers
    another, the skin's plan is the builder's plan plus the nodes that ruling names, and nothing else.
    The cases are pandas `dropna` (ruling 6), `concat` (ruling 15), and `//` and `%` (ruling 9).
- **A UDF enters the plan as the plan already designs it** ([optimized_plan_udfs.md](optimized_plan_udfs.md)).
  - The envelope's `udfs` list holds a `UdfRef`.
  - A scalar UDF is called by `WireUdfApply`, a frame UDF by `WireMapBatchesNode`, and an aggregate UDF
    by `AGG_UDF`.
  - The verbs are the libraries' own (`map_elements`, `map_batches`, `Series.apply`, `Series.map`, `DataFrame.apply`)
    and are in the verb tables.
  - The capture of a user function (`komira._capture`, whose decorator is public as `komira.udf`),
    its `UdfRef` in the plan (`komira._plan`) and the worker runtime (`komira._udf`) are built, and
    the plan door runs a `SCALAR` or `MAP_BATCHES_COLUMN` call that is a whole projection column.
    The pandas skin's `Series.map(f)` and `Series.apply(f)` and the polars skin's `map_elements(f)`
    and `map_batches(f, is_elementwise=True)` build that call; the verbs not built yet raise
    `AttributeError`, as every spelling marked not built does.
  - The UDF verbs' `return_dtype` and null mode are the UDF design's.

### 4. Readers, sessions and in-memory data

- **A reader's scan carries the file.** `km.read_parquet(path)` and the other readers build a scan
  that holds the path, the schema, and the footer facts the plan's scan needs, as the
  [komira_pandas_door_e2e](../../src/tests/e2e/komira_pandas_door_e2e/) leaves do. They register no
  table name. The Python package design's sentence "a frame's plan scans tables the session has under a
  name the user gave" is read here as: no automatic names. A frame needs no registered name, because
  its scan names the file itself. Which `libkomira` call returns the footer facts is the ABI design's.
  A missing file raises at the reader.
- **Readers take the session as a keyword.** `km.read_parquet(path, *, session=None)` uses the
  process's default session when `session` is `None`, as `km.sql` did. `Session` gains no reader
  methods, so there is one way to read a file.
- **Frames of two sessions never meet.** A verb that combines them (`merge`, `join`, `concat`, `isin`)
  raises `UnsupportedOperation`. So did adding a frame with `add_sql_binding`, or passing it to a `sql` call, on a session that is not the frame's own (both removed from the Python package 2026-12-29).
- **`from_arrow(data, *, session=None)`** makes a frame of any object that exports the Arrow C stream
  (`__arrow_c_stream__`): a `pyarrow.Table`, a polars `DataFrame`, or a pandas `DataFrame`. The stream
  is read once, when `from_arrow` is called, and held as a table of the session. This needs an in-memory
  table of the engine, which plan bytes do not carry and which `libkomira` no longer holds
  (`komira_register_arrow_stream`, removed in ABI 2.0, 2027-01-01). Until that lands, the scan raises at the terminal.
- **A frame was to be a source for SQL (designed, never built, and the calls are removed, 2026-12-29).** `Session.add_sql_binding(name, frame)`, or `s.sql(query, name=frame)`
  for one statement, would name a frame's plan so that the SQL reads it as a view (the `view` capability). `km.add_sql_binding(name, frame)` (removed 2026-12-29) would do the same on
  the default session. This would be the one SQL binding of every kind of source
  ([credentials_and_writes.md decision 2](credentials_and_writes.md#2-binding-a-sql-name-on-the-session-or-for-one-call)),
  and it would replace the `register_view` of earlier drafts. The readers take objects or paths directly and
  read no SQL binding. The view binding was not built. What was built, `Session.register(name, obj)` (DuckDB's `register`, removed with the SQL calls, 2026-12-29), ran a frame's plan now, on the frame's own session (which may be another
  one), and copied the rows into a table the session held, as it did for any object with the Arrow C
  stream interface (python_package.md).

### 5. Attributes never fall through

The earlier SDK's `DataFrame.__getattr__` turned every unknown attribute name into a column reference.
So a pandas method komira lacked, such as `df.fillna`, raised a "no column" error, which is a
`TypeError`. `hasattr(df, "fillna")` raised instead of returning `False`. And a real column could hide
behind a method of the same name. komira's skins do not do this:

- **A name a skin does not define raises `AttributeError`.** So `hasattr` and `getattr(obj, name,
  default)` behave as Python promises, and IPython, pickle and copy probes are not affected.
- **No attribute is a column.** A column is named only as `df["x"]` (or `km.col("x")` inside `assign`)
  in the pandas-shaped skin, and as `kpl.col("x")` in the polars-shaped skin. `df.x` raises
  `AttributeError`. When `x` is a column of the frame, the message says to write `df["x"]`. So a column
  called `count`, `rename` or `head` never collides with a verb, and a verb added in a later release
  never changes what an attribute meant.
- **`__getattr__` exists only to make the error useful, and it never returns a value.**
  - A name that starts with `_` raises a bare `AttributeError` at once.
  - A name in the skin's **refusal table** ([dataframe_surface_verbs.md](dataframe_surface_verbs.md#the-refusal-tables))
    raises an `AttributeError` that says why the verb is missing and what to write instead.
  - A column name raises the `df["x"]` hint.
  - Any other name gets Python's own message.
- **`__dir__` lists only the defined members**, so completion never offers a name that would raise.
- **`__setattr__` refuses every name that does not start with `_`.** `df.x = 1` raises
  `AttributeError`, naming `df["x"] = ...` (pandas-shaped) or `with_columns` (polars-shaped). It does
  not set an attribute the plan never sees.
- **The modules do the same.** `komira` and `komira.pl` each define a module `__getattr__` (PEP 562)
  over their own refusal table. So `km.get_dummies` and `kpl.read_parquet` raise `AttributeError` with
  the replacement, while `km.Timestamp` raises Python's own.

The rule covers every public class of both skins: the frames, the group-bys, `Expr`, `Series`, and the
`.str`, `.dt` and `.struct` namespaces.

### 6. How a skin refuses

Each kind of failure has one class:

| failure | raised as | when |
|---|---|---|
| a name the skin does not define | `AttributeError` (section 5) | at the attribute lookup |
| an unknown column | `KeyError`; the message names the column, the closest existing name, and the frame's columns | at the verb or subscript that names it |
| a defined verb given an argument, or a frame, it cannot honour | `UnsupportedOperation`; the message names the verb, the argument and its value, and the spelling that works, if there is one | at that call, before anything runs |
| a plan the engine cannot run yet, or a failure while it runs | `KomiraError` (or `UnsupportedOperation`), with the engine's `step` and `code` and its message unchanged | at the terminal |

A wrong argument type or value is Python's `TypeError` or `ValueError`, as the Python package design
says.

That design says `except komira.KomiraError` catches komira's errors and nothing else. `AttributeError`
and `KeyError` join `TypeError`, `ValueError` and `ImportError` as the Python protocol errors outside
that class. Python itself and its tools (`hasattr`, `getattr` with a default, `dict`-like lookups)
expect them, and pandas raises `KeyError` for a missing column.

These rules decide which failure a case gets:

- **A skin refuses only what the surface cannot mean.** Examples: a pandas index, `inplace=True`,
  positional slices on an unordered frame, and a choice among tied rows by row order (section 7).
- **What the engine cannot run yet is the engine's to refuse.** That covers a join kind lowering cannot
  cut, a group key type with no sink, and a source with no reader. The skin builds the plan, and the
  terminal raises with the engine's step (`lower`, `execute`) and code (`LOWERING_UNCUTTABLE_NODE`, for
  example). So when the engine gains a capability, the skins reach it with no Python change, and no list
  in Python can disagree with the engine about what runs. The earlier SDK checked some engine limits in
  Python, such as NULL placement and `head(0)`, and those checks went stale when the engine moved.
- **No near miss.** A verb gives the library's answer, a departure that section 8 lists, or a refusal.
  So `merge(how="semi")`, which pandas does not have, is not invented. pandas `groupby().count()` is
  pandas' count of non-missing values per column, never `count(*)`.
- **No fallback to pandas or polars.** A skin never imports pandas or polars to compute a verb. It
  imports them only in `Result.to_pandas` and `Result.to_polars`.
- **The message is a sentence a user can act on.** It names the construct as the user wrote it, says
  why, and gives a spelling that works. It names no file, line, wire message or internal identifier of
  komira. A test checks the full text of each message (section 11).

### 7. Row order

A plan whose root is not a sort promises no row order
([query_semantics.md](query_semantics.md) §4.8), and ties within a sort come out in an unspecified
order (§4.7). Both libraries keep the input order instead. So each skin tracks one fact per frame:
whether the frame is **ordered**.

- **A sort makes a frame ordered:** `sort_values`, `sort`, `nlargest`, `top_k` and the others.
- **These verbs keep it ordered:**
  - filters, the semi and anti joins of `isin` with another frame's column (ruling 16) among them;
  - a projection, rename or `with_columns`/`assign` that keeps every sort key;
  - `head`, `limit` and `slice`.

  The skin keeps the sort at the root of the plan: it places a filter or projection below the sort,
  and a limit above it.
- **Every other verb makes the frame unordered:** group-by, join, merge, `concat`, `melt` and
  `unpivot`, `unique`, `drop_duplicates`, and a projection that drops a sort key.

The rules that follow from this:

- `head(n)` and `limit(n)` on an unordered frame return some `n` rows. That is a departure from both
  libraries, which return the first `n` rows in input order.
- `tail(n)`, `slice(offset, n)` with an offset, and the group-wise `head(n)` (`topn_per_group`) need an
  ordered frame. On an unordered frame they raise `UnsupportedOperation`.
- Cumulative, rolling and shifted windows take their order from somewhere explicit:
  - polars: `over(..., order_by=...)`, or the frame's sort when the frame is ordered;
  - pandas: the frame's sort (`df.sort_values(o).groupby(k)[c].cumsum()`).

  With no order, they raise `UnsupportedOperation`. The verbs are `cumsum` and `cum_sum`, `cum_count`,
  `cummin`/`cum_min`, `cummax`/`cum_max`, `rolling`, `rolling_*`, `shift` (both), `diff` (both) and
  `pct_change` (pandas).
- `rank` orders by the ranked values. `method="min"` is `RANK` and `method="dense"` is `DENSE_RANK`.
  `"max"` is `"min"` plus the count of rows with an equal value, less 1, and `"average"` is the mean
  of the `"min"` and `"max"` ranks. `method="first"` (pandas) and `method="ordinal"` (polars) are
  `ROW_NUMBER` ordered by the value, with ties broken by the order the frame is sorted in (or
  `over(order_by=...)` in polars), as pandas breaks them by order of appearance. They are refused on
  a frame with no order. pandas' `pct=True` divides each rank by the partition's count of non-missing
  values (`na_option="keep"`), by its row count (`"top"` and `"bottom"`), or, for `"dense"`, by the
  number of distinct values ranked. polars has no `pct`. A null ranks null under `na_option="keep"`
  in the pandas skin and in the polars skin, as in each library.
- **Ties picked by row order.** pandas `drop_duplicates(subset=...)` and `nlargest`/`nsmallest`, and
  polars `unique(subset=...)` and `top_k`/`bottom_k`, choose which of several tied rows to return.
  - The library's default choice is accepted, and the skin returns any one of the tied rows. This is a
    departure from pandas' `keep="first"`, listed for users. polars' default `keep="any"` already
    promises no particular row.
  - An explicit choice that needs row order is refused: `keep="first"` and `keep="last"` in polars.
    So is `keep="all"` in `nlargest`, which needs a window first.
  - pandas `drop_duplicates(subset=...)` and `duplicated(subset)` accept `keep="first"` and
    `keep="last"`, and both keep any one row of each value: neither is the first or the last row,
    since the plan has no row order. This is a listed departure from pandas, the same as polars'
    `keep="any"`. `keep=False` makes no choice: it keeps (or marks) every row of a value that more
    than one row has, as in pandas.
  - Both skins build a `subset` of fewer than every column with a window, as no plan node takes a
    DISTINCT over a column list: the rows numbered 1 by `ROW_NUMBER` over each value of the subset
    (polars `keep="any"`, pandas `keep="first"` and `"last"`), or the rows whose count over their
    value is 1 (polars `keep="none"`, pandas `keep=False`), the count reading a column of the
    literal 1. pandas `duplicated` is that window compared `> 1`, a bool `Series` of the frame. A
    null is a value of its own, as in both libraries. A key of a type the window sink does not sort
    is refused when the plan runs (`LOWERING_WINDOW_UNSERVED`).
  - Over whole rows (no `subset`, or one that names every column) no choice is made, since equal rows
    are the same row. So pandas `drop_duplicates()` answers `keep="first"` and `keep="last"` alike
    with a DISTINCT, and `keep=False` with an AGGREGATE by every column whose `count(*)` is 1.
  - pandas `Series.unique()` gives an array of the values, which needs the rows; it is refused by
    name, naming `df[[column]].drop_duplicates()`.
- `sort(maintain_order=True)`, `sort_values(kind="stable")` and `unique(maintain_order=True)` are
  refused. No sort in the plan is stable.

### 8. Where the libraries and the plan differ: the rulings

Each ruling says what each skin answers:

- The polars skin answers polars 1.44.2's question.
- The pandas skin answers pandas 3.0.6's question with its default NumPy-backed numeric dtypes.
- The plan answers [query semantics](query_semantics.md).

Where a library's answer can be built from plan nodes, the skin builds it. Where it cannot, the skin
either refuses the call or gives the plan's answer. The second case is a **departure**, listed in the
ruling. Section 7's departures belong to this list as well.

Each ruling is marked **carried** (the earlier SDK's answer) or **differs** (a ruling of section 12, by
its number).

1. **There is no index.** Carried, except the integer subscript (D9).
   - `loc`, `iloc`, `at`, `iat`, `index`, `set_index`, `reset_index`, `sort_index`, `reindex`, and
     pandas' index `join` are refused (use `merge`).
   - A slice subscript `df[0:5]` raises `UnsupportedOperation`.
   - An integer subscript `df[0]` is a column label, as in pandas: it names the column `0`, or raises
     `KeyError`.
   - `ignore_index=` and `to_csv(index=...)` are accepted and have no effect, because there is no index
     to ignore or to write.
   - The results of pandas verbs that put values in an index carry those values as columns instead.
     These are departures:
     - `df.agg(total=("v", "sum"))` gives a one-row frame with one column per output name, where pandas
       gives a frame indexed by the output names.
     - `df.sum()` and the other frame reductions give a one-row frame, where pandas gives a `Series`
       indexed by column.
     - `s.value_counts()` is refused by name: pandas gives a `Series` indexed by value, and a komira
       `Series` has no index to hold the values. Count the rows per value with
       `df.groupby(column).size()`, and sort them with `sort_values("size", ascending=False)`.
     - `s.sum()` and the other `Series` reductions are lazy aggregates (section 2), where pandas gives
       a number.
2. **pandas sorts its groups; polars does not.** Carried; the NULL placement of the sort differs (D4).
   - pandas `groupby(sort=True)`, the default, puts a sort on the group keys above the aggregate, with
     missing keys last.
   - `groupby(sort=False)` and polars `group_by` add no sort.
   - [komira_pandas_door_e2e](../../src/tests/e2e/komira_pandas_door_e2e/) pins this sort-above-
     aggregate structure, over a key with no NULLs. Its fixtures write `nulls_first: true`. The skin
     writes `nulls_first: false` (ruling 5), and the bytes test pins that.
3. **pandas drops missing group keys by default.** Differs (D5). `groupby(dropna=True)`, the default, filters out the
   rows whose key is missing, below the aggregate. `dropna=False`, and polars, keep the NULL group. The
   earlier SDK returned the NULL group under pandas' default, which was a silent difference.
4. **Per-column group reductions need a type that reduction is defined for.** Differs (D6).
   - `groupby().sum()`, `mean()`, `median()`, `std()` and `var()`, and the polars `group_by().sum()` and
     its siblings, reduce every non-key column. They need every one of those columns to be numeric or
     boolean. Otherwise they raise `UnsupportedOperation`, naming the first column that is not. pandas
     would concatenate strings for `sum`, or raise for `mean`.
   - `count()`, `size()`, `min()`, `max()` and `nunique()` take every type.
5. **NULL placement in a sort is always written down.** Differs (D4).
   - Each sort key carries an explicit `nulls_first` ([query_semantics.md](query_semantics.md) §4.2),
     set to the library's default. pandas puts missing values last in both directions
     (`na_position="last"`). polars puts nulls first in both directions (`nulls_last=False`).
   - An explicit `na_position` or `nulls_last` is honoured per key. No sort is refused for its NULL
     placement.
   - A window's ORDER BY carries the same placement per key (`nulls_first` on the PartitionBy node),
     so no window is refused for its NULL placement either.
6. **Missing values.** Differs (D7).
   - polars keeps NULL and NaN apart, as the plan does: `is_null` and `drop_nulls` test NULL only, and
     `is_nan` and `fill_nan` test NaN only.
   - pandas with NumPy dtypes treats NaN as missing. So the pandas skin reads a float column as "NULL
     or NaN is missing" in every missing-value verb (`isna`, `notna`, `dropna`, `fillna`) and in every
     aggregate. `sum`, `mean`, `min`, `max`, `count`, `std` and the rest skip NaN, as pandas'
     `skipna=True` does.
   - The skin builds this from plan nodes: `x IS NULL OR isnan(x)` and
     `CASE WHEN isnan(x) THEN NULL ELSE x END`. So the pandas `dropna` plan over a float column is
     `drop_nulls_predicate`'s plan plus the `isnan` test.
   - The earlier SDK refused `isna` instead. That left pandas users no way to ask pandas' own question,
     which pandas answers without ambiguity.
7. **NULL keys match nothing**, in both skins ([query_semantics.md](query_semantics.md) §3.1). Carried.
   - polars agrees by default. `join(nulls_equal=True)` is refused until the plan has null-safe
     equality ([komira-ai/komira#1218](https://github.com/komira-ai/komira/issues/1218)).
   - pandas `merge` matches missing keys to each other, and `isin` finds a NaN in a column holding a
     NaN. Both are departures: in the pandas skin, a row with a missing key finds no partner. The tests
     of `merge` and `isin` hold this.
8. **Join output columns are each library's own.** Differs (D8). The plan's join keeps the left names, and suffixes
   a colliding right name with `_right` ([query_semantics.md](query_semantics.md) §3.14). Each skin
   adds a projection over the join, so that the output columns are its library's:
   - pandas: `on=` keys appear once (coalesced for an outer join), and other collisions get
     `suffixes=("_x", "_y")`, which the skin accepts.
   - polars: `on=` keys appear once except where polars keeps both, and collisions get
     `suffix="_right"`, which the skin accepts.

   The merge and polars join tasks pin each `how` against the pinned libraries. The plan design asks
   for this ("a frontend renames or projects first"). The earlier SDK showed the plan's names instead,
   which match neither library.
9. **Arithmetic is Python's.** Carried, except `//` and `%` (D10). In both skins:
   - `/` is true division: the left operand is cast to DOUBLE ([query_semantics.md](query_semantics.md)
     §5.1).
   - `//` floors and `%` takes the sign of the divisor, as Python, pandas and polars do.
     - The plan's division and remainder truncate (§5.1, §5.2). So does the Mojo surface:
       `src/plan_expr/col_expr_division.mojo` builds DuckDB's `//` and `%`.
     - The skins add the floor correction to the truncating node:
       `q - (CASE WHEN r <> 0 AND (r < 0) <> (b < 0) THEN 1 ELSE 0 END)` for `//`, and
       `r + (CASE WHEN r <> 0 AND (r < 0) <> (b < 0) THEN b ELSE 0 END)` for `%`. Here `q` and `r` are
       the plan's quotient and remainder of `a` by `b`. These two verbs are the bytes test's stated
       exception: the Python plan is the Mojo plan wrapped in this correction.
   - Integer division and remainder by zero give NULL (§5.3). polars agrees. pandas departs: it gives
     inf or NaN.
   - Integer overflow raises an error naming the operation (§5.5). Both libraries wrap, so both skins
     depart: an error is safer than a wrapped value.
10. **A sum of nothing is 0.** Differs (D11). pandas (`min_count=0`) and polars both answer 0 for the sum of an empty
    or all-missing group, where the plan answers NULL (§2.2). So both skins build `coalesce(sum(x), 0)`.
    - `mean`, `min` and `max` of nothing stay NULL, which `to_pandas` shows as NaN.
    - The integer sum type is INT64 (UINT64 for unsigned) through the DataFrame doors. A total outside
      it is an error naming the column ([query_semantics_rulings.md](query_semantics_rulings.md) §8.1,
      §8.2).
    - The polars skin sums a UInt8, UInt16 or UInt32 column as INT64, since the engine coalesces no
      UINT64, and refuses the sum of a UInt64 column by name.
11. **Counting rows and counting values are different verbs.** Carried, except `groupby().count()` (D6).
    - `count(*)` is polars `kpl.len()` and `group_by(k).len()`, and pandas `size()` and
      `agg(n=("c", "size"))`.
    - Counting non-missing values is polars `col("c").count()`, and pandas `count()` and
      `agg(n=("c", "count"))`. pandas counts NaN as missing (ruling 6).
    - polars' deprecated `pl.count()` is refused, because it names both questions.
12. **Unaliased outputs take the library's name.** Carried.
    - polars names `col("a") * 2` after its leftmost column (`a`), and an unaliased aggregate after its
      input column. That is the rule `select_aggregates.name_unaliased` and `agg_output_naming` apply on
      the Mojo side.
    - Two outputs with one name are refused at the verb.
13. **Float aggregates are not bit-reproducible** (carried) across runs and worker counts (§2.10), except a float
    sum or mean, ungrouped or per group, which the engine folds in source position order. Tests compare float sums and means with a
    stated tolerance. Neither library promises more for parallel input.
14. **Types.** New with the verbs that take a dtype (D17).
    - A dtype argument (`astype`, `cast`, `return_dtype`) is a `pyarrow.DataType`, or a name from the
      fixed table in the verbs document. komira adds no dtype classes of its own.
    - pyarrow and protobuf are the package's required dependencies, and pandas and polars are optional.
    - Results arrive as Arrow and convert through the `Result` terminals.
    - **Count types** (a departure). polars answers a count, `len()`, `str.len_chars()`, a rank
      other than `"average"`, `cum_count()` and the sum of a boolean or a UInt32 column as UInt32.
      The engine casts to no UInt32 yet, so the polars skin answers these as Int64, the plan's own
      count type; the values are polars'.
    - The engine computes a CASE only as INT64, FLOAT64 or STRING. So the polars skin computes a
      `when`, a `fill_null` and the floor correction of ruling 9 in one of those and casts the result
      once to polars' type (Int32 or Float32), and refuses branches of another type by name.
15. **`concat` matches columns by name, and needs one type per column.** New with the verb (D17).
    - The Mojo builder matches by position and takes the first input's names.
    - polars `how="vertical"` needs equal names in equal order, so the polars skin refuses anything
      else.
    - pandas aligns by name. So the pandas skin reorders an input whose column set equals the first
      input's, with a projection the skin adds. It refuses a different set, where pandas would fill the
      missing columns with NaN.
    - Types must be equal in both skins. pandas would upcast a mismatch, so that refusal is a pandas
      departure.
    - With equal names in equal order, the plan is the Mojo builder's.
16. **`isin` with another frame's column is a semi join.** Carried, except `isin` with a list (D12). `df[df["k"].isin(o["k"])]` builds a
    `JOIN_SEMI`, and `df[~df["k"].isin(o["k"])]` builds a `JOIN_ANTI`. Each returns `df`'s columns. That
    form is accepted only as the whole predicate of a subscript. Anywhere else, `isin` with another
    frame's column raises `UnsupportedOperation`: inside `&` or `|`, in `assign`, or as a value. Placed
    there, it would need a subquery inside an expression, which neither library has. `isin` with a list
    is an expression and works everywhere.
17. **A polars-shaped `quantile` answers by polars' interpolation method.** `Expr.quantile(q,
    interpolation)` (komira.pl and the Mojo builder) and komira.pl's `group_by(...).quantile(q,
    interpolation)` take polars' `"nearest"` (its default), `"lower"`, `"higher"`, `"midpoint"` and
    `"linear"`, and refuse any other by name, naming the five.
    - Over the `n` values that are not null, sorted, the index is `(n - 1) * q`. `"nearest"` takes
      the value at that index rounded half away from zero, `"lower"` and `"higher"` the values at
      its floor and its ceiling, `"midpoint"` their mean, and `"linear"` interpolates between them,
      SQL's `quantile_cont`.
    - The plan is one aggregate, `AGG_QUANTILE_CONT`: the value in slot 0, the fraction in slot 1
      and, for a method other than linear, its name as a string literal in slot 2. Linear has no
      slot 2, so its plan is the plan of SQL's `quantile_cont`, which never fills slot 2. An engine
      that predates slot 2 refuses a plan that fills it by name (`PLAN_WIRE_AGG_ARG_DROPPED`).
    - The pandas skin's quantiles still take only `"linear"`, pandas' default.

### 9. Verbs the Mojo surface has and the Python skins lack

The five `src/sdk/dataframe_*` builders, and the Python verbs that build each one's plan:

| Mojo builder | pandas-shaped | polars-shaped | plan |
|---|---|---|---|
| `build_with_columns_plan` | `assign(...)`, `df["x"] = ...` | `with_columns(...)` | one PROJECT: input columns in order; a derived column with an existing name replaced in place; new ones appended in order; two derived columns with one name refused |
| `build_rename_plan` | `rename(columns=...)`, `add_prefix`, `add_suffix` | `rename(mapping)`; a callable mapping is applied to the known names when the verb is called | one PROJECT of every column, the renamed ones aliased; an unknown name or a duplicate output refused; no node when nothing changes |
| `drop_nulls_predicate` | `dropna(subset=None, how="any")`, with NaN missing in float columns (section 8, ruling 6) | `drop_nulls(subset=None)` | a FILTER of `IS NOT NULL` over the subset (every column when none is given); `subset=[]` adds no node |
| `concat_schema_check`, `concat_align_names` | `km.concat(frames)` | `kpl.concat(frames, how="vertical")` | a UNION ALL of inputs of one schema, after the Mojo type check (section 8, ruling 15) |
| `with_alias_impl` | none | none | not carried to Python (below) |

The frame alias is not carried. `with_alias` prefixes every column with `name.` so that a self-join can
tell its sides apart. The Python skins already own their join output names (section 8, ruling 8), and
neither library has a frame alias. `add_prefix` covers the renaming half.

### 10. Where the matrix tests live

The matrix lint requires a surface's tests in `src/tests/e2e/<surface>_e2e` and nowhere else
([surface_capability_matrix.md](../surface_capability_matrix.md)). The Python closure check admits
Python only inside its surface entries.

So `src/tests/e2e/pandas_e2e` and `src/tests/e2e/polars_e2e` hold `python_binding_test` targets, and
those two paths are Python surface entries (`tests/python_closure_allowlist.bzl`), by the owner's ruling,
as the Python package design's entry was; they joined with the first cells. The matrix lint counts a
`python_binding_test` or `py_test` as a test (both give `PythonTestInfo`), and the Python closure check
does not walk the matrix's edges to the tests it names, since the matrix only reads their providers.

The alternative was to move the Python surfaces' packages under `python/`. That would change the matrix
lint and its tests, and would put two surfaces' tests somewhere other than the other four surfaces'.

### 11. How is it tested?

Every test is in the package's own language or in Mojo, and runs in the pull request's check. There is
no timing assertion and no shell test.

1. **Node structure, per verb** (`python/tests/`, `python_binding_test` targets).
   - Each verb's tree equals a hand-written one.
   - Each refusal raises its class, and its full message is checked by equality.
2. **The attribute rule, per class and module.**
   - For every name in each refusal table, `hasattr` is `False` and the `AttributeError` message equals
     the table's text.
   - A name in no table raises Python's own `AttributeError`.
   - `df.<column>` raises, naming `df["<column>"]`.
   - `__dir__` holds only defined members, and `__setattr__` refuses.
   - A column called `count` is reachable as `df["count"]`, while `df.count()` still counts.
   - A frame survives `copy.copy`, and `hasattr(df["a"], "_repr_html_")` is `False`.
   - A frame's `_repr_html_` is its names and types and calls nothing on its session; a `Result`'s
     shows at most ten rows and leaves the result unread.
3. **Python bytes equal Mojo plans.**
   - A `python_oracle` build action runs a program in a skin and writes the envelope it encodes.
   - A Mojo test decodes the envelope with `plan_wire`, and compares it field by field with the plan the
     `src/sdk` and `col_expr` builders build, plus the nodes of the ruling that names any difference
     (section 3).
   - This is the [komira_pandas_door_e2e](../../src/tests/e2e/komira_pandas_door_e2e/) comparison,
     with Python writing the bytes instead of protoc. It covers every verb of section 9 and every shape
     that package pins.
4. **The skins agree.**
   - One program per verb that means the same in both skins gives equal bytes.
   - Where the skins differ on purpose, the test holds the difference to exactly the ruling's nodes: the
     group sort, the missing group, NaN as missing, join names, `concat` reordering.
5. **End to end, against the library itself.**
   - For each matrix cell, a test runs one program through the skin, and the same program through the
     real pinned pandas or polars. The answers must be equal.
   - Rows are compared as a multiset unless the frame is ordered, and float aggregates with a tolerance.
   - A departure of sections 7 and 8 is tested to give the departure, and only that.
   - The library is the independent oracle the matrix requires, because the surface promises its
     library's answer, not DuckDB's.

### 12. Rulings that differ from the earlier SDK

The two surfaces are a port of the earlier SDK's pandas-shaped frame and polars-shaped module, over its
plan builder and the plan protobuf, and of its DataFrame surface design. Everything this document does
not list here is carried from that design. These are the points where the port answers differently,
each with the earlier answer and the reason.

The first three follow from decisions made before this design (the plan entry, rule S2, the Python
package design). D4 to D18 are this design's own.

| | point | earlier SDK | here | why |
|---|---|---|---|---|
| D1 | the route | a frame could be rendered to SQL text and re-parsed, chosen by a switch | a frame is only a plan for `komira_plan_stream`; `explain()` renders the plan, not SQL | the SDK builds logical plans; SQL text had its own entry, `komira_sql_stream`, removed in ABI 2.0 (2027-01-01) |
| D2 | the executed frame | `materialize()` gave a `MaterializedFrame`, `collect()` a polars-shaped `DataFrame` | both give the first release's `Result`, read once (section 2) | one result class for every query, as the Python package design fixes |
| D3 | table names | readers registered each file under an automatic name (`t1`, `t2`) and a public `session()` accessor reached the default session | a reader's scan carries its file and registers no name; readers take `session=` (section 4) | the package design drops automatic names and the accessor |
| D4 | NULL placement in a sort | a sort the engine could not place as the library does was refused, on a column holding NULLs | every sort key carries the library's placement explicitly, and nothing is refused for it (section 8, ruling 5) | the plan honours an explicit placement per key; the refusal answered an engine limit that no longer holds |
| D5 | pandas `groupby(dropna=True)` | the NULL group was returned | it is filtered out below the aggregate (ruling 3) | pandas drops it by default; returning it was a silent difference |
| D6 | per-column group reductions | `groupby().sum()` and `groupby().count()` were refused | supported when the column types allow, and `count()` is pandas' count of non-missing values (rulings 4 and 11) | both are well defined; refusing them hid pandas' answers |
| D7 | missing values | pandas `isna` was refused, and polars `is_null` and `is_nan` were refused | pandas: NaN is missing in float columns; polars: `is_null` and `is_nan` are answered (ruling 6) | users had no way to ask either library's own question |
| D8 | join output names | the plan's names: both keys, `_right` on collisions; `suffix`/`suffixes` refused | each library's own names and suffixes, through a projection (ruling 8) | the plan's names match neither library |
| D9 | an integer subscript `df[0]` | refused as positional | a column label, as in pandas (ruling 1) | in pandas `df[0]` is the column `0` |
| D10 | `//` and `%` | `//` built true division (a known defect), `%` the plan's truncated remainder | Python's floor division and modulo, by a correction over the plan's node (ruling 9) | Python, pandas and polars all floor |
| D11 | the sum of an empty or all-missing group | the plan's NULL | 0 (ruling 10) | both libraries answer 0 |
| D12 | `isin` and `is_in` with a list | refused | an expression, the OR of `=` the Mojo surface builds (ruling 16; the `in_list` row) | the Mojo surface and SQL already build and run it |
| D13 | attributes | `DataFrame.__getattr__` made any unknown name a column; `df.x` was the column `x` | no attribute is a column; `__getattr__` only raises `AttributeError` (section 5) | `hasattr` raised, a column hid behind a verb of its name, and a verb added later would change what an attribute meant |
| D14 | engine limits | some were checked in Python (NULL placement, `head(0)`) | refused by the engine at the terminal, with its step and code (section 6) | the Python checks went stale when the engine moved |
| D15 | `len(df)` and `bool(df)` | ran the query | raise `UnsupportedOperation` naming the terminal (section 2) | no dunder runs a query |
| D16 | ties chosen by row order | `drop_duplicates(subset=...)` was refused | the library's default is accepted and returns any tied row (pandas `drop_duplicates(subset)` and `duplicated` take `keep="first"` and `"last"` as that default); an explicit order-dependent choice is refused (section 7) | the default asks a question the plan can answer, with a listed departure |
| D17 | verbs the earlier SDK lacked | absent: `with_columns`/`assign` over the Mojo builder's rules, `rename`, `dropna`/`drop_nulls`, `concat`, `fillna`, `astype`/`cast`, `value_counts`, `nlargest`/`top_k`, `tail`, `merge_asof`/`join_asof`, `from_arrow`, binding a frame by name (`add_sql_binding`, removed 2026-12-29) | carried from the Mojo builders where one exists (section 9), with rulings 14 and 15 | the Python skins lacked the verbs the Mojo surface has |
| D18 | where the matrix tests live | no matrix | `src/tests/e2e/pandas_e2e` and `polars_e2e` (section 10) | the matrix lint's package rule |

## What must always hold?

- No verb runs a query. Only the terminals of section 2 do.
- No attribute lookup on a skin's class or module returns a column, or a value it did not define.
- A defined verb gives its library's answer, a departure that sections 7 and 8 list, or
  `UnsupportedOperation`.
- A verb with a Mojo builder encodes that builder's plan, plus only the nodes of the ruling that names
  the difference.
- Nothing on the DataFrame path writes SQL text, reads an environment variable, or imports pandas or
  polars to compute. (The library's credential chains read the providers' own variables when a remote
  URL is read: [credentials_and_writes.md](credentials_and_writes.md#7-the-ambient-credential-and-the-only-environment-komira-reads).)
- Every capability a skin reaches has a matrix row, and every verb names its capability in
  [dataframe_surface_verbs.md](dataframe_surface_verbs.md).

## What is decided elsewhere

| question | where |
|---|---|
| the package layout, module names, `Session`, `Result`, the error classes and their fields | [the Python package design](python_package.md) |
| the plan entry's C ABI, the schema calls and the Arrow C stream export | the ABI design for running a query (`src/so`) |
| which plans the engine runs today | [src/lowering/README.md](../../src/lowering/README.md), [src/sdk_exec/README.md](../../src/sdk_exec/README.md) |
| the UDF verbs' `return_dtype`, null mode, code capture and workers | [optimized_plan_udfs.md](optimized_plan_udfs.md), [udf_runtime_interface.md](udf_runtime_interface.md) |
| what each plan node returns | [query semantics](query_semantics.md) |
| sources, credentials and binding them, remote prefixes, and a write terminal's `compression=` and what it returns | [credentials_and_writes.md](credentials_and_writes.md) |
| catalogs and `read_table` | the catalog designs |

## What are the limits and open questions?

- The pandas skin answers pandas' NumPy-dtype question, in which NaN is missing. Under `pd.ArrowDtype`,
  pandas keeps NULL and NaN apart. A skin option for that is a later, additive decision.
- polars' NaN handling in `min`, `max` and `sort`, and the rounding mode of `round`, are to be measured
  against polars 1.44.2 by the polars core task. Where they differ from the plan, that task builds
  polars' answer or refuses. It never ships the difference silently.
- **`between` has no grounding any surface reaches.** The matrix grounds it in `EXPR_BETWEEN`. No
  builder makes that kind: `between_of` (`src/plan_expr/scalar_desugar.mojo`) builds two comparisons,
  and so does SQL's `BETWEEN`. So the cell stays empty for every surface until the ledger grounds the
  capability in what the builders make
  ([dataframe_surface_verbs.md](dataframe_surface_verbs.md#grounding-that-no-surface-reaches)).
- `subquery` has no spelling in either library, and `json_extract` has none in pandas. So the
  polars-shaped skin leaves `between` and `subquery` empty by decision, and the pandas-shaped skin
  `json_extract` too (the verbs document's capability map lists them).
- The early engine refuses at `lower` some of what the skins can build:
  a distinct over an explicit column list, a source other than Parquet, in memory, CSV, JSON Lines, one Arrow IPC file or an
  Iceberg table ([src/lowering/README.md](../../src/lowering/README.md)); a whole-row distinct runs only
  over one fixed-width or string column, or several dictionary-encoded string columns. These plans raise at the terminal with the engine's code
  until the engine runs them.

## Where is the code?

The code is in `python/komira/`: the node tree (`_ops/`), the encoder (`_plan/`), the pandas-shaped skin
(the frame, series and group-by modules, and `_refusals.py`) and the polars-shaped skin (`pl/`). The
pages that say what each skin does are in `python/docs/`. The Mojo builders it mirrors are in [src/sdk](../../src/sdk/README.md) and
`src/plan_expr/col_expr.mojo`. The wire format is in [src/plan_proto](../../src/plan_proto/plan.proto)
and `src/plan_wire`.
