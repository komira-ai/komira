# komira

Polars-shaped frames over your files, from Mojo. `komira` runs each
query in the komira engine, which comes as one shared library, `libkomira`,
with a C interface: the same library and the same calls the Python and
TypeScript packages use. Building a program that imports `komira` compiles this
package and the few libraries it reads results with; it compiles no engine
code.

Every example below runs as a test when the package is built.

## One query over a Parquet file

`scan_parquet(path)` starts a `LazyFrame` over Parquet files: one file, a
directory's files, or a glob. Its verbs are polars': `filter`, `select`,
`with_columns`, `group_by(...).agg(...)`, `sort`, `head`, `unique`,
`drop_nulls`, and `join` and `join_where` with another frame (with `concat`,
which puts frames one after another), over expressions built with `col` and
`lit`. Each verb returns a new frame and reads nothing;
`collect()` runs the query and returns its answer, a `Result`, which prints as
a table.

The program first writes the file it reads: three rows as CSV text, turned
into Parquet by `scan_csv` and `sink_parquet` ([Reading and writing
files](#reading-and-writing-files)):

```mojo module
from komira import col, scan_csv, scan_parquet

def main() raises:
    with open("trips.csv", "w") as f:
        f.write("city,fare\nParis,8.5\nLyon,12.0\nLyon,30.25\n")
    scan_csv("trips.csv").sink_parquet("trips.parquet")
    var trips = scan_parquet("trips.parquet")
    print(
        trips.filter(col("fare") > 5.0)
        .group_by("city")
        .agg(col("fare").sum().alias("total"), col("fare").count().alias("trips"))
        .sort("city")
        .collect()
    )
```

It prints:

```text
+-------+-------+-------+
| city  | total | trips |
| str   | f64   | i64   |
+-------+-------+-------+
| Lyon  | 42.25 |     2 |
| Paris |   8.5 |     1 |
+-------+-------+-------+
2 rows
```

The printed table shows at most 20 rows, then the row count, with
`(showing 20, ... N more rows)` when there are more. A NULL prints as `NULL`.

## Frames

Names and behaviour follow polars, and komira's Python frames (`komira.pl`):

- `col("x") > 1`, `==`, `!=`, `<`, `<=`, `>=` compare; `&`, `|` and `~`
  combine Booleans; `+`, `-` and `*` compute over Int64 and Float64. An Int,
  Float64, String or Bool beside an expression is a literal, as `lit(...)` is.
- An output is named as in polars: a column keeps its name, an expression
  takes its leftmost input's, an aggregate its input's, `len()` is `len`, and
  `.alias(name)` sets it. Two outputs of one verb with one name are refused
  (`NAME_DUPLICATED`).
- `filter(a, b)` keeps the rows where every predicate is true; a NULL is not
  true.
- `with_columns(...)` replaces the column of each output name in place and adds
  the others after; `select` takes expressions or column names.
- `group_by("k").agg(...)` gives one row per group, in no order: `sum`
  (0 over no values, as in polars), `mean`, `min` and `max` over Int64 and
  Float64, `count` (the values that are not NULL) and `komira.len()` (the
  rows). A `select` of aggregates
  only gives one row; an aggregate beside a column is broadcast over the
  rows ([Case logic and windows](#case-logic-and-windows)).
- The statistics `median()`, `std(ddof=1)`, `var(ddof=1)` and
  `quantile(q, interpolation)` are Float64 aggregates over Int64 and Float64,
  NULL over no values. `std` and `var` take `ddof` 1 (the sample one, NULL
  over one value) or 0 (the population one); another is refused
  (`EXPRESSION_UNSUPPORTED`). `quantile` answers as polars does by each of
  its methods: over the `n` values that are not NULL, sorted, the index is
  `(n - 1) * q`; `"nearest"`, polars' default, takes the value at that index
  rounded half away from zero, `"lower"` the value at its floor, `"higher"`
  the value at its ceiling, `"midpoint"` the mean of those two and
  `"linear"` interpolates between them (SQL's `quantile_cont`). Another
  method is refused (`EXPRESSION_UNSUPPORTED`), and so is a `q` outside 0 to
  1 (`ARGUMENT_INVALID`).
- `sort("k", descending=True, nulls_last=True)`: ascending and NULLs first by
  default, as in polars. There is no row order without `sort`, so `head(n)`
  (5 by default) on an unsorted frame keeps some `n` rows.

`collect` reads the files' schema, checks every name and type, and refuses at
stage `BIND` a column that is not there (`COLUMN_NOT_FOUND`, naming the
columns) and an expression it builds no plan for (`EXPRESSION_UNSUPPORTED`,
naming it): an operator over another type, or an expression over an aggregate
in a `select` of aggregates.

```mojo module
import komira
from komira import col, scan_csv
from komira_error import Stage
from std.testing import assert_equal, assert_true


def main() raises:
    with open("n.csv", "w") as f:
        f.write("n\n3\n4\n")
    var frame = scan_csv("n.csv")
    assert_equal(frame.select(col("n").sum(), komira.len()).collect().table().value_i64(1, 0), 2)
    var stage = Stage.SETUP
    var message = String("")
    try:
        _ = frame.select("m").collect()
    except e:
        stage = e.stage
        message = String(e)
    assert_true(stage == Stage.BIND)
    assert_equal(message, 'column "m" not found; the columns are: n')
```

Every verb in one frame, and the aggregates over a whole frame:

```mojo module
from komira import col, lit, scan_csv
from std.testing import assert_equal


def main() raises:
    with open("nw.csv", "w") as f:
        f.write("n,w\n1,0.5\n2,1.5\n3,2.5\n")
    var nw = scan_csv("nw.csv")
    var top = (
        nw.with_columns((col("n") * col("w")).alias("nw"), lit(True).alias("kept"))
        .filter((col("n") > 1) & col("kept"))
        .sort("nw", descending=True)
        .head(1)
        .collect()
    )
    assert_equal(top.num_rows(), 1)
    assert_equal(top.table().value_i64(0, 0), 3)
    var stats = nw.select(col("w").mean().alias("mean"), col("w").min().alias("low"), col("n").max().alias("high")).collect()
    assert_equal(stats.column_names()[2], "high")
    assert_equal(stats.table().value_i64(2, 0), 3)
```

The median, the spread and a quantile of a column:

```mojo module
from komira import col, scan_csv
from std.testing import assert_equal


def main() raises:
    with open("prices.csv", "w") as f:
        f.write("price\n10\n20\n20\n30\n50\n")
    var spread = scan_csv("prices.csv").select(
        col("price").median().alias("median"),
        col("price").var().alias("var"),
        col("price").var(ddof=0).alias("var_pop"),
        col("price").quantile(0.75, interpolation="linear").alias("q3"),
    ).collect()
    assert_equal(spread.table().value_f64(0, 0), 20.0)
    assert_equal(spread.table().value_f64(1, 0), 230.0)
    assert_equal(spread.table().value_f64(2, 0), 184.0)
    assert_equal(spread.table().value_f64(3, 0), 30.0)
```

A quantile by each interpolation method, half way between two values:

```mojo module
from komira import col, scan_csv
from std.testing import assert_equal


def main() raises:
    with open("quantiles.csv", "w") as f:
        f.write("price\n10\n20\n20\n30\n50\n")
    # (5 - 1) * 0.875 = 3.5: half way between 30 and 50.
    var q = scan_csv("quantiles.csv").select(
        col("price").quantile(0.875).alias("nearest"),
        col("price").quantile(0.875, "lower").alias("lower"),
        col("price").quantile(0.875, "higher").alias("higher"),
        col("price").quantile(0.875, "midpoint").alias("midpoint"),
        col("price").quantile(0.875, "linear").alias("linear"),
    ).collect()
    assert_equal(q.table().value_f64(0, 0), 50.0)
    assert_equal(q.table().value_f64(1, 0), 30.0)
    assert_equal(q.table().value_f64(2, 0), 50.0)
    assert_equal(q.table().value_f64(3, 0), 40.0)
    assert_equal(q.table().value_f64(4, 0), 40.0)
```

### Ctrl-C and progress

`collect` runs the plan under a run handle (libkomira ABI 1.12 or later). A
Ctrl-C while it waits cancels the run, and `collect` raises `QUERY_CANCELLED`
at stage `RUNTIME`; the program goes on. The sinks (`sink_parquet`,
`sink_csv`, `sink_ndjson`) run their plan the same way, and a Ctrl-C cancels
them too. SIGINT's action, the one that ends
the program or a handler of the program's own, is set aside while `collect` waits
and put back after. A program that ignores SIGINT keeps that, and its Ctrl-C
does not cancel the run.

`collect(progress=p)` gives `p`, a `Progress`, each new reading of the run as
`(done, total)` plan segments, on the calling thread, and the last reading when
the run answers. A `KomiraError` that `p` raises cancels the run and is raised
from `collect`. On a library older than ABI 1.12 `collect(progress=p)` refuses
with `LIBRARY_VERSION_UNSUPPORTED`; `collect()` runs the plan as before.

```mojo module
from komira import Progress, col, scan_csv
from komira_error import KomiraError
from std.testing import assert_equal, assert_true

struct Segments(Movable, Progress):
    var last_done: Int
    var last_total: Int

    def __init__(out self):
        self.last_done = -1
        self.last_total = -1

    def __call__(mut self, done: Int, total: Int) raises KomiraError:
        self.last_done = done
        self.last_total = total

def main() raises:
    with open("fares.csv", "w") as f:
        f.write("city,fare\nParis,8.5\n")
    var segments = Segments()
    var totals = scan_csv("fares.csv").group_by("city").agg(col("fare").sum()).collect(progress=segments)
    assert_equal(totals.num_rows(), 1)
    assert_true(segments.last_total > 0)
    assert_equal(segments.last_done, segments.last_total)
```

### A query in the background: cancel and progress

`collect_background()` starts the plan and returns at once with an
`InProcessQuery`, the handle polars' `collect(background=True)` returns; the
program goes on while the plan runs (libkomira ABI 1.12 or later; an older
library refuses with `LIBRARY_VERSION_UNSUPPORTED`). The names, types and
sources are checked before it returns, as `collect` checks them.

| call | what it does |
|---|---|
| `progress()` | the run's reading now, a `QueryProgress` of `done` and `total` plan segments, without waiting: readings only grow, and once the run answered `done` equals `total` |
| `cancel()` | stops the run at its next check and returns at once; the fetch then raises `QUERY_CANCELLED` at stage `RUNTIME`, step `execute`, and never answers rows, even when the run had answered before the cancel came |
| `fetch()` | the `Result` if the run has returned, without waiting; nothing (`None`) while it runs |
| `fetch_blocking()` | the `Result`, once the run returned: what `collect` answers |

A fetch raises why the run has no answer: the library's refusal, or
`QUERY_CANCELLED`. The answer is given once: a fetch after it is
`ARGUMENT_INVALID`, and a cancel after it does nothing. Dropping a handle
whose answer was not fetched cancels its run and waits for it to stop. Unlike
`collect`, the handle does not set SIGINT's action aside: a Ctrl-C does what
the program's SIGINT action does, and only `cancel()` stops the run.

```mojo module
from komira import col, scan_csv
from std.testing import assert_equal, assert_true

def main() raises:
    with open("rides.csv", "w") as f:
        f.write("city,fare\nParis,8.5\nLyon,12.0\nLyon,30.25\n")
    var totals = scan_csv("rides.csv").group_by("city").agg(col("fare").sum().alias("total")).sort("city")

    var running = totals.collect_background()
    var answer = running.fetch_blocking()
    var segments = running.progress()
    assert_true(segments.total > 0)
    assert_equal(segments.done, segments.total)
    print(answer)

    var stopped = totals.collect_background()
    stopped.cancel()
    var code = String("")
    try:
        _ = stopped.fetch_blocking()
    except e:
        code = e.code.value()
    assert_equal(code, "QUERY_CANCELLED")
    print(code)
```

It prints:

```text
+-------+-------+
| city  | total |
| str   | f64   |
+-------+-------+
| Lyon  | 42.25 |
| Paris |   8.5 |
+-------+-------+
2 rows
QUERY_CANCELLED
```

## Reading and writing files

`scan_csv(path, separator=",", has_header=True)` and `scan_ndjson(path)` start
a `LazyFrame` over a CSV or a newline-delimited JSON file, as `scan_parquet`
does over Parquet; each column's type is the one the engine infers. A frame's
`sink_parquet(path)`, `sink_csv(path)` and `sink_ndjson(path)` run it and
write its rows to a file, which the engine writes whole or not at all: an
existing file is replaced. Names and defaults are polars':

- `sink_parquet(compression=...)` takes `"zstd"` (the default), `"snappy"`,
  `"gzip"`, `"lz4"` and `"uncompressed"`; `sink_csv` and `sink_ndjson` take
  `"uncompressed"` (the default), `"gzip"` and `"zstd"`. The file's extension
  is not read.
- `sink_csv` writes a header line, cells between commas and NULL as an empty
  cell. A keyword komira writes otherwise (`separator=";"`,
  `include_header=False`, `compression_level`, `mkdir=True`, `lazy=True`, ...)
  is refused by name before anything runs (`ARGUMENT_INVALID`).
- A local path is made absolute as `files` makes it. A URL given as a string
  is refused by the engine (`STORAGE_URL_REFUSED`), and so is a sink into a
  directory that is not there (`STORAGE_NOT_FOUND`). `scan_csv` and
  `scan_ndjson` also take a `files` value of a local path, read as that path;
  of a URL they refuse it before the library is called
  (`BIND_SOURCE_UNSUPPORTED` for an object store, since the engine does not
  read CSV or JSON from one yet; `STORAGE_URL_REFUSED` for any other URL; see
  [Sources](#sources)).

```mojo module
from komira import col, scan_csv, scan_parquet
from std.testing import assert_equal


def main() raises:
    with open("orders.csv", "w") as f:
        f.write("order_id,customer,amount\n1,Ana,120\n2,Bo,40\n3,Ana,75\n")
    var orders = scan_csv("orders.csv")
    orders.filter(col("amount") > 50).sink_parquet("big_orders.parquet")
    var big = scan_parquet("big_orders.parquet").sort("order_id").collect()
    assert_equal(big.num_rows(), 2)
    assert_equal(big.table().value_str(1, 1), "Ana")
    assert_equal(big.table().value_i64(2, 1), 75)
```

`sink_parquet(path, partition_by=[...])` (or one name as a string) writes a
Hive-partitioned directory instead, the tree SQL `COPY ... (PARTITION_BY
(...))` writes: one `column=value` level per name, in order, one
`data_0.parquet` in each directory, and the partition columns kept out of the
files; scan_parquet of the directory reads them back as columns. The
directory must not exist or be empty, and its parent must exist. A
name the frame does not have is refused by name
(`PLAN_WIRE_PARTITION_COLUMN_MISSING`) before anything is written; so are a
name given twice and a list of every column
(`PLAN_WIRE_UNSUPPORTED_WRITE_TARGET`), and a float or other partition column
the directory names do not hold (`COPY_TYPE_UNSUPPORTED`).

```mojo module
from komira import scan_csv, scan_parquet
from std.os.path import exists
from std.testing import assert_equal, assert_true


def main() raises:
    with open("monthly.csv", "w") as f:
        f.write("order_id,amount,year,month\n1,120,2027,1\n2,40,2027,2\n3,75,2028,1\n4,200,2027,1\n")
    scan_csv("monthly.csv").sink_parquet("monthly", partition_by=["year", "month"])
    assert_true(exists("monthly/year=2027/month=2/data_0.parquet"))
    assert_true(exists("monthly/year=2028/month=1/data_0.parquet"))
    # Read back, the folders are the columns year and month again.
    var back = scan_parquet("monthly").select("order_id", "amount", "year", "month").sort("order_id").collect()
    assert_equal(back.num_rows(), 4)
    assert_equal(back.table().value_i64(2, 2), 2028)
    assert_equal(back.table().value_i64(3, 1), 2)
```

JSON Lines in, CSV and compressed JSON Lines out, and a refused keyword:

```mojo module
from komira import col, scan_csv, scan_ndjson
from std.testing import assert_equal


def main() raises:
    with open("events.ndjson", "w") as f:
        f.write('{"user":"ana","clicks":3}\n{"user":"bo","clicks":5}\n{"user":"ana","clicks":1}\n')
    var events = scan_ndjson("events.ndjson")
    events.group_by("user").agg(col("clicks").sum()).sink_csv("clicks.csv")
    events.sink_ndjson("events.ndjson.zst", compression="zstd")
    var clicks = scan_csv("clicks.csv").sort("user").collect()
    assert_equal(clicks.column_names()[1], "clicks")
    assert_equal(clicks.table().value_i64(1, 0), 4)
    assert_equal(scan_ndjson("events.ndjson.zst").collect().num_rows(), 3)
    var why = String("")
    try:
        events.sink_csv("clicks.tsv", separator="\t")
    except e:
        why = String(e)
    assert_equal(why, 'sink_csv(separator="\\t") is not supported: komira writes \',\' between cells')
```

## Rows and NULLs

`unique`, `drop_nulls` and the expressions `is_null()`, `is_not_null()`,
`fill_null(value)` and `cast(dtype)` take polars' names and do what komira's
Python frames do:

- `unique()` keeps one row of each distinct row, `unique("a")` or
  `unique(["a", "b"])` one row of each value of those columns, and
  `keep="none"` only the rows whose value no other row has. A NULL equals a
  NULL here. The rows come out in no order. `keep="first"` and `"last"`, and
  `maintain_order=True`, need a row order a plan does not have, and are
  refused (`EXPRESSION_UNSUPPORTED`).
- `drop_nulls()` drops the rows with a NULL in any column; `drop_nulls("a")`
  and `drop_nulls(["a", "b"])` those with one in the columns named (an empty
  list drops none). A NaN is not NULL.
- `is_null()` and `is_not_null()` are Booleans that are never NULL.
- `fill_null(value)` fills a NULL with a literal or an expression. Over
  numbers the answer is polars' common type (an Int or Float64 literal takes
  the column's type), over strings a string; mixing the two, or another type,
  is refused, and so is a fill from neighbouring rows (`strategy=`, `limit=`).
- `cast("int64")` takes the dtype names `"int32"`, `"int64"`, `"float32"`,
  `"float64"` and `"string"`, or the column's own type. A float becomes an
  integer by truncation; a value that does not convert fails the query, or
  is NULL with `strict=False`.

```mojo module
from komira import col, scan_csv
from std.testing import assert_equal


def main() raises:
    with open("visits.csv", "w") as f:
        f.write("user,page,secs\nana,home,30\nbo,home,\nana,home,30\nbo,cart,12.5\n")
    var visits = scan_csv("visits.csv")
    assert_equal(visits.unique().collect().num_rows(), 3)
    var once = visits.unique(["user", "page"], keep="none").sort("page").collect()
    assert_equal(once.num_rows(), 2)
    assert_equal(once.table().value_str(1, 0), "cart")
    assert_equal(visits.drop_nulls().collect().num_rows(), 3)
    assert_equal(visits.drop_nulls(["user", "page"]).collect().num_rows(), 4)
    assert_equal(visits.filter(col("secs").is_null()).collect().num_rows(), 1)
    assert_equal(visits.filter(col("secs").is_not_null()).collect().num_rows(), 3)
    assert_equal(visits.select(col("user").cast("int64", strict=False).is_null().alias("x")).filter(col("x")).collect().num_rows(), 4)
    var bo = visits.with_columns(col("secs").fill_null(0).cast("int64")).filter(col("user") == "bo").sort("page").collect()
    assert_equal(bo.table().value_i64(2, 0), 12)
    assert_equal(bo.table().value_i64(2, 1), 0)
    var why = String("")
    try:
        _ = visits.unique(keep="first").collect()
    except e:
        why = String(e)
    assert_equal(why, "unique: keep='first' picks a row by row order, which a plan does not have; use keep='any'")
```

## Joins and concat

`join`, `join_where` and `concat` take polars' names, defaults and output
columns, as komira's Python frames do:

- `a.join(b, on="id")` (or `on=["id", "day"]`, or `left_on=` and
  `right_on=`, each a name or a list of names) pairs the rows whose keys are
  equal. `how` is `"inner"` (the default), `"left"`, `"right"`, `"full"`,
  `"semi"`, `"anti"` or `"cross"`, which takes no keys. The columns are
  polars': `a`'s, then `b`'s, a name `a` has taken by `b` named with `suffix`
  (`"_right"`); inner and left joins keep one key, a full join keeps both
  (one merged key with `coalesce=True`), a right join gives `a`'s columns
  but the key and then `b`'s, and semi and anti joins `a`'s columns only.
  A NULL key matches nothing.
- `a.join_where(b, *predicates)` pairs each row of `a` with each row of `b`
  for which every predicate is true, as polars' `join_where`: the cross join
  of the two under a filter, so it compares every pair of rows.
- `concat([a, b])` puts the rows of the frames one after another; every
  frame has the same column names, in the same order, and the same types.
  A frame is a value that is not copied implicitly, so a list holds
  `a.copy()` of a frame the program uses again.
- A join and a concat give their rows in no order: sort them for one. What a
  plan cannot honour is refused when the frame is collected, with komira's
  Python frames' code and words: `nulls_equal=True`, a `validate` other than
  `"m:m"`, a `maintain_order` other than `None` and `"none"`, keys of two
  types, and a concat of frames whose columns differ
  (`EXPRESSION_UNSUPPORTED`); an unknown `how`, keys given twice over or not
  at all (`ARGUMENT_INVALID`).

```mojo module
from komira import col, concat, scan_csv
from std.testing import assert_equal


def main() raises:
    with open("readings.csv", "w") as f:
        f.write("id,reading\n1,5\n2,10\n3,19\n4,25\n5,40\n")
    with open("bands.csv", "w") as f:
        f.write("band,lo,hi\nlow,0,9\nmid,10,19\nhigh,20,29\n")
    with open("names.csv", "w") as f:
        f.write("id,name\n1,one\n2,two\n9,nine\n")
    var readings = scan_csv("readings.csv")
    var bands = scan_csv("bands.csv")
    var names = scan_csv("names.csv")

    var inside = readings.join_where(bands, col("reading") >= col("lo"), col("reading") < col("hi"))
    var banded = inside.select("id", "band").sort("id").collect()
    assert_equal(banded.num_rows(), 3)
    assert_equal(banded.table().value_str(1, 2), "high")

    var named = readings.join(names, on="id").sort("id").collect()
    assert_equal(", ".join(named.column_names()), "id, reading, name")
    assert_equal(named.num_rows(), 2)
    assert_equal(readings.join(names, on="id", how="left").collect().num_rows(), 5)
    assert_equal(readings.join(names, on="id", how="anti").collect().num_rows(), 3)
    var both = readings.join(names, left_on="id", right_on="id", how="full").collect()
    assert_equal(", ".join(both.column_names()), "id, reading, id_right, name")
    assert_equal(both.num_rows(), 6)

    var twice = concat([readings.copy(), readings.filter(col("id") > 3)]).collect()
    assert_equal(twice.num_rows(), 7)
    var why = String("")
    try:
        _ = readings.join(names, on="id", nulls_equal=True).collect()
    except e:
        why = String(e)
    assert_equal(why, "join: nulls_equal=True is not supported: in a plan a null key matches nothing")
```

## Strings and dates

The string functions are under `.str` and the temporal ones under `.dt`, with
polars' names, and do what komira's Python frames do. Each keeps its input's
output name, and a NULL gives NULL:

- `str.to_lowercase()` and `str.to_uppercase()` change Unicode letters too;
  `str.len_chars()` counts characters, not bytes, as an Int64 (polars:
  UInt32).
- `str.starts_with(text)`, `str.ends_with(text)` and
  `str.contains(text, literal=True)` are Booleans; every string starts with,
  ends with and contains the empty text. `str.contains` with a regular
  expression (polars' default, `literal=False`) is refused
  (`EXPRESSION_UNSUPPORTED`).
- `str.strip_chars()`, `str.strip_chars_start()` and `str.strip_chars_end()`
  remove whitespace (Unicode's White_Space, as polars does) from both ends,
  the start or the end, or with a String the characters it holds. They take
  a column, not a computed string.
- `a + b` of two Strings, or of a String and a literal on either side, joins
  them, and is NULL where either is; `+` of a String and a number is refused
  (`EXPRESSION_UNSUPPORTED`).
- `dt.truncate("1d")`, `("1w")` and `("1mo")` cut a Date or a Datetime down
  to the start of its day, of its week from Monday, or of its month, keeping
  its type. A multiple (`"2d"`), another unit (`"1h"`), and a Datetime with a
  time zone are refused (`EXPRESSION_UNSUPPORTED`).
- `b - a` of two Dates is a Duration in microseconds, and of two Datetimes
  of one unit a Duration of that unit; `dt.total_days()` and
  `dt.total_seconds()` count its whole days or seconds, truncated toward
  zero, as Int64 (`fractional=True` gives a Float64). A Date beside a
  Datetime and two Datetimes of different units are refused.
- `dt.epoch(time_unit)` of a Date or a Datetime counts `"s"`, `"ms"`,
  `"us"` (the default) or `"ns"` since 1970-01-01, rounded down, as Int64,
  or whole days (`"d"`) as Int32; `from_epoch(column, time_unit)` reads such
  an integer back: `"s"` (the default), `"ms"` and `"us"` give a
  Datetime('us'), `"ns"` a Datetime('ns') and `"d"` a Date.
- `str.to_date(format)` and `str.to_datetime(format, time_unit=)` read a
  String column by `%Y` (four digits), `%m`, `%d`, `%H`, `%M`, `%S` (one or
  two digits), `%.f` (a point and one to six digits) and `%%`, with other
  text matched as it is, or as ISO 8601 when no format is given. A text that
  does not match, or names a day or a time that does not exist, fails the
  query; with `strict=False` it is NULL. Another directive, and text that is
  not a column, are refused.

A string function of a column that is not a String, and a truncation of one
that is not a Date or a Datetime, are refused when the frame is collected
(`EXPRESSION_UNSUPPORTED`).

```mojo module
from komira import col, scan_csv, scan_ndjson
from std.testing import assert_equal


def main() raises:
    with open("people.ndjson", "w") as f:
        f.write('{"name":"Ana"}\n{"name":"bo"}\n{"name":"Émile"}\n{"name":null}\n')
    var people = scan_ndjson("people.ndjson")
    var loud = people.select(col("name").str.to_uppercase(), col("name").str.len_chars().alias("letters")).sort("name").collect()
    assert_equal(loud.table().value_str(0, 1), "ANA")
    assert_equal(loud.table().value_i64(1, 3), 5)
    assert_equal(people.filter(col("name").str.contains("mi", literal=True)).collect().num_rows(), 1)
    assert_equal(people.filter(col("name").str.to_lowercase().str.starts_with("b")).collect().num_rows(), 1)

    with open("tags.ndjson", "w") as f:
        f.write('{"tag":"  red\\t","kind":"color"}\n{"tag":"--blue--","kind":null}\n')
    var tags = (
        scan_ndjson("tags.ndjson")
        .select(
            col("tag").str.strip_chars().alias("trimmed"),
            col("tag").str.strip_chars("-").alias("dashless"),
            col("tag").str.strip_chars_start("-").alias("start"),
            col("tag").str.strip_chars_end("-").alias("end"),
            (col("kind") + ": " + col("tag")).alias("labelled"),
        )
        .sort("trimmed")
        .collect()
    )
    assert_equal(tags.table().value_str(0, 1), "red")
    assert_equal(tags.table().value_str(1, 0), "blue")
    assert_equal(tags.table().value_str(2, 0), "blue--")
    assert_equal(tags.table().value_str(3, 0), "--blue")
    assert_equal(tags.table().value_str(4, 1), "color:   red\t")
    var unlabelled = scan_ndjson("tags.ndjson").filter((col("kind") + ": " + col("tag")).is_null())
    assert_equal(unlabelled.collect().num_rows(), 1)

    with open("sales.csv", "w") as f:
        f.write("day,amount\n2026-11-04,10\n2026-11-08,5\n2026-11-09,7\n2026-12-01,3\n")
    var weekly = (
        scan_csv("sales.csv")
        .with_columns(col("day").dt.truncate("1w").alias("week"))
        .group_by("week")
        .agg(col("amount").sum())
        .sort("week")
        .select("amount")
        .collect()
    )
    assert_equal(weekly.num_rows(), 3)
    assert_equal(weekly.table().value_i64(0, 0), 15)
    var why = String("")
    try:
        _ = people.filter(col("name").str.contains("a.e")).collect()
    except e:
        why = String(e)
    assert_equal(why, "str.contains: a regular expression pattern is not supported yet; match the text itself with str.contains(pattern, literal=True)")
```

```mojo module
from komira import col, from_epoch, scan_csv
from std.testing import assert_equal


def main() raises:
    with open("stays.csv", "w") as f:
        f.write("check_in,check_out,seen_ms,booked\n2026-11-04,2026-11-08,1794389400000,11/24/2026\n")
    var stays = (
        scan_csv("stays.csv")
        .select(
            (col("check_out") - col("check_in")).dt.total_days().alias("nights"),
            (col("check_out") - col("check_in")).dt.total_seconds().alias("seconds"),
            from_epoch("seen_ms", "ms").dt.epoch("s").alias("seen_s"),
            col("booked").str.to_date("%m/%d/%Y").dt.epoch("d").alias("booked_day"),
            col("booked").str.to_datetime("%m/%d/%Y").dt.epoch("s").alias("booked_s"),
        )
        .collect()
    )
    assert_equal(stays.table().value_i64(0, 0), 4)
    assert_equal(stays.table().value_i64(1, 0), 345600)
    assert_equal(stays.table().value_i64(2, 0), 1794389400)
    assert_equal(Int(stays.table().value_primitive[DType.int32](3, 0)), 20781)
    assert_equal(stays.table().value_i64(4, 0), 1795478400)
```

## Case logic and windows

`when`, `over` and `rank` take polars' names and do what komira's Python
frames do:

- `when(condition).then(value)`, more `.when(...).then(...)`, and
  `.otherwise(value)` give the value of the first branch whose condition is
  true, else the `otherwise` value. A NULL condition is not true, and
  `then(None)` gives NULL. The values are numbers, in polars' common type of
  them (two Int literals are an Int32), or strings; a Boolean value, strings
  beside numbers and a condition that is not a Boolean are refused
  (`EXPRESSION_UNSUPPORTED`). The output name is the first `then` value's.
- `expr.over("a")`, or `over(["a", "b"])`, computes the aggregates inside per
  partition of those columns and gives every row its partition's answer.
  Without `over`, an aggregate beside the rows of `select`, `with_columns`
  or `filter` is the whole frame's, broadcast over them. As in
  `group_by(...).agg(...)`, `sum`, `mean`, `min` and `max` are over Int64 and
  Float64, and a `sum` of NULLs is 0. `order_by` names columns and changes no
  aggregate; it is the order a `rank("ordinal")` inside breaks ties in.
- `rank("average" | "min" | "max" | "dense" | "ordinal", descending=...)`
  ranks each value among the frame's, or its partition's inside `over`;
  "average" is a Float64 and the others an Int64 (polars: UInt32). A NULL
  ranks NULL. "ordinal" numbers the values one by one, ties in the order of
  `over(order_by=...)`, else of the frame's sort, and is refused on a frame
  with neither (`EXPRESSION_UNSUPPORTED`); "random" breaks ties at random
  and is refused.

A window does not change the number of rows, and a sorted frame stays sorted
through it. A window inside an aggregate, a window of a window's result, and
a window in `group_by(...).agg(...)` are refused (`EXPRESSION_UNSUPPORTED`),
and so are `median`, `std`, `var` and `quantile` over rows, inside `over` or
beside a column, which no window function computes: aggregate them in
`group_by(...).agg(...)` and join the result.

```mojo module
from komira import col, scan_csv, when
from std.testing import assert_equal


def main() raises:
    with open("orders.csv", "w") as f:
        f.write("id,customer,amount\n1,ana,120\n2,bo,80\n3,cy,45\n4,ana,200\n5,bo,\n")
    var orders = scan_csv("orders.csv")
    var size = (
        when(col("amount") >= 100).then("large")
        .when(col("amount") >= 50).then("medium")
        .when(col("amount").is_null()).then(None)
        .otherwise("small")
    )
    var sized = orders.with_columns(size.alias("size")).sort("id").collect()
    assert_equal(sized.table().value_str(3, 0), "large")
    assert_equal(sized.table().value_str(3, 2), "small")
    assert_equal(orders.filter(size.is_null()).collect().num_rows(), 1)

    var ranked = (
        orders.with_columns(
            col("amount").sum().over("customer").alias("total"),
            col("amount").rank("min", descending=True).over("customer").alias("place"),
        )
        .sort("id")
        .select("id", "total", "place")
        .collect()
    )
    assert_equal(ranked.table().value_i64(1, 0), 320)
    assert_equal(ranked.table().value_i64(2, 0), 2)
    assert_equal(ranked.table().value_i64(2, 3), 1)
    assert_equal(ranked.table().value_i64(1, 4), 80)
    # "ordinal" numbers tied values in the frame's order: ana's orders 1 and 4.
    var nth = orders.sort("id").with_columns(col("customer").rank("ordinal").alias("nth")).collect()
    assert_equal(nth.table().value_i64(3, 0), 1)
    assert_equal(nth.table().value_i64(3, 3), 2)
    assert_equal(nth.table().value_i64(3, 4), 4)
    assert_equal(orders.filter(col("amount") > col("amount").mean()).collect().num_rows(), 2)
    var why = String("")
    try:
        _ = orders.group_by("customer").agg(col("amount").sum().over("id")).collect()
    except e:
        why = String(e)
    assert_equal(why, "agg: over() is a window, which is not supported inside group_by().agg(); compute it with with_columns(...) first")
```

## Floor division, remainders and ranges

`//` and `%` floor as Python's do, and an Int or Float64 on either side is a
literal. Over two integers they compute as Int64: `a // b` rounds toward minus
infinity, `a % b` has the sign of `b`, and both are NULL where `b` is 0. When
either side is a Float64 the answer is a Float64: `a // b` is the floor of
`a / b` and `a % b` is `a - b * floor(a / b)`, so a divisor of `0.0` gives
infinity or NaN, not NULL. Over a type other than Int64 and Float64 they are
refused when the frame is collected (`EXPRESSION_UNSUPPORTED`).

`is_between(lower, upper, closed="both")` is a Boolean, NULL where the value
or a bound is NULL. `closed` is `"both"`, `"left"`, `"right"` or `"none"` and
says which bounds count; the bounds are Expr, Int, Float64 or String (both of
one type). Another `closed` is refused when the frame is collected
(`ARGUMENT_INVALID`).

```mojo module
from komira import col, scan_csv
from std.testing import assert_equal


def main() raises:
    with open("nums.csv", "w") as f:
        f.write("id,n,d\n1,7,2\n2,-7,2\n3,7,-2\n4,5,0\n")
    var nums = scan_csv("nums.csv")
    var floored = (
        nums.select(col("id"), (col("n") // col("d")).alias("q"), (col("n") % col("d")).alias("r"))
        .sort("id")
        .collect()
    )
    assert_equal(floored.table().value_i64(1, 0), 3)
    assert_equal(floored.table().value_i64(1, 1), -4)
    assert_equal(floored.table().value_i64(1, 2), -4)
    assert_equal(floored.table().value_i64(2, 0), 1)
    assert_equal(floored.table().value_i64(2, 1), 1)
    assert_equal(floored.table().value_i64(2, 2), -1)
    assert_equal(nums.filter((col("n") // col("d")).is_null()).collect().num_rows(), 1)
    assert_equal(nums.filter(col("n").is_between(-7, 5, closed="left")).collect().num_rows(), 1)
    assert_equal(nums.filter(col("n").is_between(-7, 5)).collect().num_rows(), 2)
    var why = String("")
    try:
        _ = nums.filter(col("n").is_between(0, 1, closed="inside")).collect()
    except e:
        why = String(e)
    assert_equal(why, "is_between: closed 'inside' is not one of: both, left, right, none")
```

## Sources

`files(location)` names files as a frame reads them: it makes a relative path
absolute against the working directory when it is called, after a leading `~`
is expanded, so a later change of directory does not move the files. The
readers and the sinks make their paths absolute the same way. A URL (`s3://`,
`gs://`, `az://`, `abfs://`, `abfss://`) is kept as written, with its scheme
in lower case. `files` does no I/O: a frame reads its files when it is
collected. `scan_parquet` given a path as a String reads local files only and
refuses a URL; given a `files` value it reads local files and the Parquet
files of an object store (`s3://` and `s3a://`, `az://`, `abfs://` and
`abfss://`, `gs://` and `gcs://`).

```mojo module
from komira import files
from std.testing import assert_equal, assert_true


def main() raises:
    assert_true(files("trips.parquet").location().endswith("/trips.parquet"))
    assert_equal(files("/data/./2026/../trips/*.parquet").location(), "/data/trips/*.parquet")
    assert_equal(files("S3://bucket/trips.parquet").location(), "s3://bucket/trips.parquet")
```

`files(location, *, credential=..., endpoint=..., region=..., url_style=...)`
says who reads the files and how to reach their store. A credential is built
with `aws_keys(name, key_id=..., secret=..., session_token=...)` or
`aws_profile(name, profile=...)` for `s3://`, `gcp_token(name, token=...)` for `gs://`, `azure_key(name, account=..., key=...)`
or `azure_sas(name, account=..., sas=...)` for Azure, `anonymous()` for an
unsigned read and `ambient()`, the default, for the process's own identity. A
credential does no I/O when it is built; it writes its kind and name, and each
secret as `<set>`. When a frame over such a source is collected or written,
the frame's own session seals the credential in the engine and binds the source
there as `#frame-source-<n>`; the plan carries that name, the file keys and the
schema, never a secret, and no error text holds one. A local path takes only
`ambient()` and none of the settings, and a credential of another store than
the URL's is refused by `files`. A library older than ABI 1.15 refuses a frame
over a `files` source (`LIBRARY_VERSION_UNSUPPORTED`) before it seals anything.

A local `files` source reads as the path does. An object-store source is
refused by the library by name, here for lack of a region, with no request
made and no key in the message:

```mojo module
from komira import aws_keys, files, scan_csv, scan_parquet
from std.testing import assert_equal, assert_false, assert_true


def main() raises:
    with open("lake.csv", "w") as f:
        f.write("city,fare\nParis,8.5\nLyon,12.0\n")
    scan_csv("lake.csv").sink_parquet("lake.parquet")
    assert_equal(scan_parquet(files("lake.parquet")).collect().num_rows(), 2)

    var keys = aws_keys("lake", key_id="AKIDEXAMPLE", secret="EXAMPLESECRET")
    assert_equal(String(keys), "AwsKeys(lake, key_id=<set>, secret=<set>)")
    var why = String("")
    try:
        _ = scan_parquet(files("s3://lake/trips.parquet", credential=keys.copy())).collect()
    except e:
        assert_equal(e.code.value(), "STORAGE_REGION_UNKNOWN")
        why = String(e)
    assert_true(why != "")
    assert_false("AKIDEXAMPLE" in why or "EXAMPLESECRET" in why)
```

An AWS profile is named, not read, by the credential: `aws_profile` writes the
profile's name, which is not a secret. The library refuses a frame over an
`s3://` source with one when it binds the source, before any request, saying to
seal keys instead; `ambient()` on an object store is refused the same way, as
`CREDENTIALS_NOT_FOUND`:

```mojo module
from komira import aws_profile, files, scan_parquet
from std.testing import assert_equal


def main() raises:
    var profile = aws_profile("lake", profile="analytics")
    assert_equal(String(profile), "AwsProfile(lake, profile=analytics)")
    var code = String("")
    try:
        _ = scan_parquet(files("s3://lake/trips.parquet", credential=profile.copy(), region="eu-west-1")).collect()
    except e:
        code = e.code.value()
    assert_equal(code, "BIND_SOURCE_UNSUPPORTED")
    code = String("")
    try:
        _ = scan_parquet(files("s3://lake/trips.parquet", region="eu-west-1")).collect()
    except e:
        code = e.code.value()
    assert_equal(code, "CREDENTIALS_NOT_FOUND")
```

A frame reads CSV and newline-delimited JSON files with `scan_csv` and
`scan_ndjson` (see Reading and writing files).

## Results

A `Result`, the answer of `collect`, holds its rows as an arrow `Table`, lent
by `table()`, with
`num_rows()`, `num_columns()` and `column_names()`. `Result(table)` makes one
over a table a program holds. Its text is made when the Result is made. A cell that cannot be printed does not lose the answer: the rows
stay readable through `table()`, and the result prints one line,
`komira: the result could not be printed: <why>`.

```mojo module
from komira import Result, scan_csv
from std.testing import assert_equal


def main() raises:
    with open("counts.csv", "w") as f:
        f.write("city,trips\nLyon,2\n")
    var result: Result = scan_csv("counts.csv").collect()
    assert_equal(result.table().value_i64(1, 0), 2)
    assert_equal(result.table().value_str(0, 0), "Lyon")
```

## Errors

Every call raises komira_error's `KomiraError`. Its `stage` says where the
query failed: `SETUP` (the library, the engine or an argument), `PARSE`
(decoding the plan), `BIND`, `OPTIMIZE`, `PHYSICAL_PLAN` (building the
physical plan) or `RUNTIME`. `code`, `step` and `status` are the library's
code, step and C status, and its text is the library's message; a refusal
made before the library is called has no `step` or `status`.

```mojo module
from komira import scan_parquet
from komira_error import Stage
from std.testing import assert_equal, assert_true


def main() raises:
    var stage = Stage.SETUP
    var step = String("")
    try:
        _ = scan_parquet("nosuch.parquet").collect()
    except e:
        stage = e.stage
        step = e.step.value()
    assert_true(stage == Stage.BIND)
    assert_equal(step, "bind")
```

A `try` body that calls a komira function may call only functions that raise
`KomiraError`.

## What it needs

- Mojo 1.3.0, the compiler the library is built with: the program's own Mojo
  runtime is the one the library binds to.
- Linux on x86_64 with an x86-64-v3 CPU (Haswell or newer), or macOS on Apple silicon. On Linux
  x86_64 the package's `libkomira.so` is built for x86-64-v3. Before `komira` opens it, it reads the
  `flags` line of every processor in `/proc/cpuinfo`, and refuses a CPU that lacks one of those flags
  with `CPU_UNSUPPORTED`, naming the missing flags. A virtual machine whose CPU model hides AVX2 counts
  as such a CPU.
- A library directory with a `VARIANTS` manifest holds libkomira at more than one CPU level: the
  x86-64-v2 floor at `libkomira.so`, and x86-64-v3 at `variants/x86-64-v3/libkomira.so`. Opened from
  such a directory, `komira` takes the highest level whose flags every processor lists. So an
  x86-64-v2 CPU (Nehalem or newer, or an emulator that stops at SSE4.2) runs the floor, and a CPU
  below x86-64-v2 is refused with `CPU_UNSUPPORTED`, naming the floor's flags it lacks. The installed
  package does not carry that directory yet: it holds the one x86-64-v3 file.
- `libkomira`, one file: `libkomira.so` on Linux, `libkomira.dylib` on macOS.
  The package carries it, and `mopm add komira-ai/komira` installs it in the
  environment's `lib/`, where a program `mopm build` links finds it by name. Each `collect`, each
  `collect_background` and each sink opens the library and an engine of its own; the library is never closed.

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira`, version 0.1.0
(`mopm.toml`). The library is `src/komira/` (the modules above), its tests are `tests/`. It depends on
`arrow`, `arrow_ipc`, `komira_error`, `plan_proto` and `proto_codec`, sibling directories (`[dependencies]` of
`mopm.toml`), so the `.conda` of this package records each as a dependency and holds none of their files. It
has two native libraries of its own (`[native.<id>]` in `mopm.toml`):

- `komira_mojo_run`: `native/komira_mojo_run.c` (the helper thread a plan runs on and the SIGINT latch),
  compiled into `libkomira_mojo_run.a` by the `native_library` `:mojo_run_native` of `BUCK` (whose archive
  check allows `pthread_cond_timedwait_relative_np`, a libSystem function its list of libSystem names lacks)
  and handed to `mojo_package` by the `natives` entry of `BUCK`. `mojo_package` links it into every test and
  every program that imports the package, and packs it into the package under `lib/`.
- `komira`: libkomira itself, `kind = "shared"`, `mode = "load"`, `provided = true`. The build makes it
  (`//src/so:libkomira`, the `natives` entry of `BUCK`) and the package opens it by its bare name. Each test
  finds it in `lib/` beside its binary, and the package holds it as `lib/libkomira.so` (`lib/libkomira.dylib`
  on macOS).

The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies, the two native libraries, where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies, as `mopm lock` writes them (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses (written by hand) |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the workspace of the siblings; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test,
the C file, a manifest of this package or of a sibling, run `buildrules mojo sync` with the packages staged, commit
what it writes, and build `komira//src/komira:lib` on the farm.

`:conda` is the `.conda` of the mopm package: the `.mojoc`, `lib/libkomira_mojo_run.a` and the shared library.
`:komira` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`): a package that lists it in `deps`
links the same archive, and its runs, like the README's examples above (`[tests][readme]`), are given
`//src/so:libkomira[mojo_host_dist]` (`lib_dirs`) as a library directory. `BUCK` also declares the stand-in
libraries `test_library`, `test_query_handle` and `test_run_handle` open. The release's install test (`//release/readme_e2e/verify:komira`)
installs the staged package into an empty project, runs these examples against it, and runs two `LazyFrame`
queries whose printed output it holds byte for byte.
