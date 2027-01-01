# lowering

Lowering: a bound `LogicalPlan`, a `HostProfile` and the resolved inputs go in;
the physical plan (`physical_plan`, IR version 26) and the `ParamTable`
its segments index come out. It is pure. `lower` opens no file, reads no clock
and no environment variable and touches no global, so equal arguments give a
`LoweredPlan` that renders byte-equal.

- `lower.lower(plan, host_profile, inputs)`: the entry. In this order: the
  cutter, the morsel size of each segment from the host profile, the purity
  gate (no segment holds a logical plan) with the IR version door, and
  admission against the sink capability table.
- `lowered_plan`: `LoweringInputs` (one `ScanFacts` per scan in scan
  pre-order: the footers' statistics and the columns every row group stores
  dictionary encoded, and for an Iceberg table scan the files the host planned
  (`add_iceberg_scan`); and the plan's `UdfRef` list), `ParamTable` (`agg`, `sort`, `topn`, `window`, `asof`, `batches`, and the
  `UdfRef` list whole, as `udfs`), `LoweredPlan` and the refusal
  tokens.
- `cut_walk`: the cutter. A scan opens a pipeline (`SOURCE_PARQUET`, whose
  spec lists the files when there are several; `SOURCE_BATCH` for an in-memory
  scan; `SOURCE_CSV` for a CSV scan, whose spec carries the path, the dialect
  and every column of the file with the type the plan bound it at;
  `SOURCE_ICEBERG` for a scan of an Iceberg table, a binding of kind
  `komira.iceberg.table`, whose spec is the one the inputs carry for that scan
  (the data files that survive pruning, the delete files that apply, and the
  bound columns with their field ids): lowering reads no table metadata and
  does not depend on the package that does; `SOURCE_JSONL` for a scan of one
  newline-delimited JSON file, whose spec names the file and the schema it is
  read at: the scan's projection, in its order, at the types the plan was
  bound at, and its pushed filter, when it has one, an operator over every
  key; `SOURCE_ARROW_IPC` for a scan of one local Arrow IPC file (the
  `komira.arrow.ipc` binding, in each of its three codec spellings: the codec
  is not in the spec, the file says how each batch is compressed), whose spec
  names the file and the schema it is read at, cut as the JSON scan is;
  `SOURCE_ORC` for a scan of one ORC file, cut the same way (a spec of the path
  and the schema it is read at), and `SOURCE_AVRO` for a scan of one Avro
  object container file (`read_avro`), cut the same way: the spec names the
  file and the columns it delivers, the projection at the types the file's
  header gives, and a pushed filter is an operator over every column; the
  pushed filter and projection of the batch, CSV and Iceberg arms
  become operators, and so do those of
  a Parquet scan with Hive partition columns, over the files' columns followed
  by the partition columns). A step, a user function run once, opens one too
  (`SOURCE_UDF_STEP`, see User functions). A filter, a projection, a limit and
  an ungrouped frame fuse into it.
  An aggregation, a distinct, a sort or a window ends it in a sink and opens a pipeline
  that reads that segment's output over an `E3` edge. A top-n, and a limit
  that reaches a sort or a top-n through only projections (without a UDF) and
  other limits, is cut as one `SINK_TOPN` segment that keeps the composed range
  of rows `[offset, offset + n)` of the sort's order (a limit of `n` after
  `offset` over a range `(start, count)` keeps `(start + offset, min(n, count -
  offset))`, at least zero rows, with offsets saturating at the largest
  integer); the projections between are fused, bottom up, onto the pipeline
  that reads that segment. A distinct is a
  `SINK_AGG` grouped by every column, in order, with no aggregate, so its
  sink row is the one an aggregation with those group keys gets. A union
  (`UNION ALL`) ends each branch in a segment of its own (a `SINK_COLLECT`
  segment, or the branch's aggregation, distinct or sort segment when nothing
  is fused after it) and opens a pipeline whose source is `SOURCE_CONCAT` over
  those segments in branch order, with an `E3` edge to each; what stands above
  the union fuses onto or closes that pipeline. A join
  (`cut_join`: INNER, LEFT, RIGHT, FULL, SEMI, ANTI and CROSS) ends its build
  child in a `SINK_HASH_BUILD` segment and fuses an `OP_JOIN_PROBE` into the
  probe child's pipeline, with an `E3` edge to the build segment. An as-of
  join (`cut_asof`, `PLAN_ASOF_JOIN`) ends its right child in a
  `SINK_COLLECT` segment of its own and its left child in a `SINK_ASOF_JOIN`
  segment whose `sink_param_id` indexes `ParamTable.asof` (the row names the
  right segment as `right_seg_id`, the key pairs, the ASOF columns and the
  storage the walker reads them at, the direction and the tolerance), with an
  `E3` edge to the right segment, and opens a pipeline that reads the node's
  rows: the left columns, then the right ones made nullable. A window (`cut_window`, one node
  with every function of one `OVER` clause) ends its child in a
  `SINK_PARTITION_BY` segment whose `sink_param_id` indexes
  `ParamTable.window`, opens a pipeline that reads it, and marks that
  pipeline as a sorted stream when the node has a key. A partition top-n
  (`cut_partition_topn`, the optimizer's fusion of `rn <= K` over a
  ROW_NUMBER or RANK window) ends its child in a `SINK_PARTITION_TOPN`
  segment whose `sink_param_id` indexes `ParamTable.partition_topn`: per
  partition, the rows numbered at most `k` (every row tied within `k` for
  RANK), with the number appended when the node names its column; the
  pipeline that reads it is a sorted stream when the node has a key, as a
  window's is. The root is a `SINK_COLLECT`
  segment unless the top node is a breaker, which is then the result.
  `cut_walk` is the dispatch on the node's tag and the resolution of shared
  subplans around it (below); each arm is its own module (`cut_scan` and
  its JSON arm `cut_scan_jsonl`, Arrow IPC arm `cut_scan_arrow_ipc`, ORC arm `cut_scan_orc` and Avro arm `cut_scan_avro`, `cut_filter`, `cut_project`, `cut_limit`,
  `cut_aggregate`, `cut_distinct`, `cut_sort`, `cut_topn`, `cut_window`,
  `cut_partition_topn`, `cut_union`, `cut_join`, `cut_asof`,
  `cut_shared`), and `cut_state` holds
  what they share: the open pipeline, the cutter's segments and ParamTable,
  the shared subplans cut so far, and the close and reopen of a breaker. A new
  node kind is a new arm module and one branch in `cut_walk`.
- `cut_shared`: shared subplans. A plan may hold a subtree once, its canonical
  occurrence, and every later occurrence as a `PLAN_CSE_REF` leaf carrying the
  canonical subtree's `structural_hash()` (`optimizer.plan_cse`, which the
  producer runs: `sdk_exec.engine_plan.optimize_for_run` for `run_plan`, which sql_run's `run_sql` runs the plan with). The
  canonical subtree is the first node of that hash the walk reaches (a node
  before its children, a union's branches in order, and in a plan that holds
  a reference a join's or an as-of join's right child before its left, the
  producer's order; the scan count is set for each child, so the scans keep
  their pre-order indices). One that holds an aggregation, a distinct, a
  sort, a window, a limit, a join or an as-of join is cut once: it ends in a segment of its own, as
  a union branch does, and the canonical position and every reference read
  that segment over an `E3` edge (a union that holds two references names the
  segment twice in its `SOURCE_CONCAT`); the engine hands each reader the
  same rows. A reader of a sort's, a top-n's or a keyed window's output is a
  sorted input, as the breaker's own reader is. One that is only scans, filters, projections and unions of them
  is cut again at every reference, over the same scans: the references take
  no `ScanFacts` of their own, and the recut keeps the scans' statistics,
  dictionary-encoded keys and parallel read.
- `sum_fuse`: SUM(CAST(e AS DECIMAL(38, 0))) over a signed integer `e`, the
  SQL integer sum, is put into a sink's data as SUM(e); the node's declared
  output stays DECIMAL(38, 0) and the sink writes its 128-bit total there.
- `sink_capability`: admission of each segment against the table of
  `(sink_kind, key_dtype, orientation)` rows a host serves, which is
  `physical_plan.sink_capability` (the executor checks a plan it is handed
  against the same table). A group key picks its row from its column type
  (INT64, INT32, FLOAT64, FLOAT32, DATE32, BOOL, DECIMAL128 or STRING);
  a string key is `DICT_ENCODED` only when the scan's footers say every row
  group stores it dictionary encoded and no projection or join stands between
  the scan and the aggregation, and otherwise `COLUMNAR`. A key of several
  columns is `(STRING, DICT_ENCODED)` when every column is such a dictionary
  string, and `(COMPOSITE, COLUMNAR)` otherwise: any mix of those types, each
  column keeping its own (a distinct's columns are its group keys, so a
  distinct over several columns gets the same row). The last row is
  `(SINK_HASH_BUILD, NONE, COLUMNAR)`, a join's build segment; it indexes no
  ParamTable row, so its `sink_param_id` is -1. `(SINK_PARTITION_BY, NONE,
  COLUMNAR)`, after the sort row, is a window's segment; it indexes
  `ParamTable.window`. `(SINK_PARTITION_TOPN, NONE, COLUMNAR)`, after it, is a
  partition top-n's segment; it indexes `ParamTable.partition_topn`.
  `(SINK_ASOF_JOIN, NONE, COLUMNAR)`, after the hash build row, is an as-of
  join's segment; it indexes `ParamTable.asof`.
- `udf_check`: what a user-function call is held to before it is cut (see
  User functions).
- `render`: the deterministic text of a `LoweredPlan`.

## User functions

A plan names a user function by its index in the `UdfRef` list beside it
(`LoweringInputs.add_udf`, in the list's order); the lowered plan carries the
list whole (`ParamTable.udfs`) and each call names its entry by the same
index. Three shapes are cut, each into the IR's `UdfCallSpec`:

- `PLAN_MAP_BATCHES` with no group key (`cut_map_batches`): an `OP_UDF_FRAME`
  fused onto the child's pipeline, called once per morsel with exactly the
  columns of the function's read set, in the set's order. Its output (the
  node's schema) replaces the morsel. Past it the pipeline keeps no row
  estimate, no dictionary encoded key and no sort order.
- `PLAN_STEP` (`cut_step`): a pipeline whose source is `SOURCE_UDF_STEP`, the
  call with its literal arguments. It is not a scan and takes no `ScanFacts`.
- A projection column that is wholly an `EXPR_UDF_APPLY` (under any aliases)
  of a `SCALAR`, `ROW` or `MAP_BATCHES_COLUMN` function (`cut_project`): an
  `OP_UDF_APPLY` fused before the projection's `OP_PROJECT`, which appends the
  call's result as column `__udf_apply:<i>` (`i` the column's position) for
  the `OP_PROJECT` to read in the call's place.

Of these, the engine runs the projection column's `OP_UDF_APPLY` for the
`SCALAR` and `MAP_BATCHES_COLUMN` kinds (`pipeline_exec.op_udf_apply`); a `ROW`
function is refused when its UDFs are bound (`OPTIMIZED_UDF_KIND_UNSUPPORTED`),
and no driver runs `OP_UDF_FRAME` or `SOURCE_UDF_STEP` yet.

A shared subplan that holds a frame or a step is cut once, never again at
each reference, so its calls run once.

**The read set is explicit.** A `ROW` or `MAP_BATCHES_FRAME` function
receives the columns of its read set and nothing else. Lowering refuses,
with `LOWERING_UDF_UNDECLARED_READ` naming the column and the set, a call
that would hand it a column the set does not declare: a `ROW` call whose
argument reads one, and a frame whose group key reads one. A function of
either kind that declares no read set is refused with the same token; an
unset read set is never widened to every input column. A read the code makes
outside its set is refused when the code runs, by its runtime
(`UDF_FIELD_NOT_DECLARED`), since the engine passes no other column.

## Refusals

Lowering refuses by name and never replaces what it cannot lower with another
shape:

- `LOWERING_UNCUTTABLE_NODE`, naming the node: a
  view reference, cast to string or exchange node (the cutter has no
  arm for any of them, so an exchange is refused rather than elided on one
  host; a view reference is resolved before lowering, which has no view
  registry); a shared-subplan reference reached before its canonical subtree
  or with none in the plan, or whose schema is not the canonical subtree's
  (column count, and per column the name, Arrow type, decimal precision and
  scale and timezone); a filter, projection or aggregation that carries a
  UDF of the registered kind (`has_udf`), an aggregate function that is a UDF
  (`AGG_UDF`); a limit with a negative
  count or a negative offset, a top-n or a partition top-n with a negative
  count; a limit with
  an offset that does not reach a sort (only a sort's output has an order to
  skip rows of); a limit over a sorted stream that is not one range of its
  sort (a filter stands between them, or the sort or a node between is a
  shared subplan other readers read whole, or the stream is the output of a
  window with a partition or order key; see Order); a partial or final
  aggregation; an aggregation with a group top-k; a distinct over an explicit
  column list, over no column or over two columns of one name; a source other
  than Parquet, in memory, CSV, JSON, Arrow IPC, ORC, Avro or an Iceberg
  table; a JSON, Arrow IPC, ORC or Avro scan whose projection names a column
  its schema does not hold; an ORC scan bound with no column; a union with no
  branch, or with a branch whose
  schema is not the union's (column count, and per column the name, Arrow
  type, decimal precision and scale and timezone; the concatenation reads
  every branch by position in the union's layout, so the producer casts and
  renames the branches first).
- `LOWERING_WINDOW_UNSERVED`, naming the reason, raised before the child of
  the window is walked: a descending list whose length is not the order keys';
  a partition or order key that is not a column of the child or whose type is
  not INT64, INT32, FLOAT64, DECIMAL128, BOOL or STRING (an order key may
  also be a TIMESTAMP of any unit); an `NTILE` bucket count or an
  `NTH_VALUE` n that is not above 0; a `LAG`, `LEAD`, `FIRST_VALUE`,
  `LAST_VALUE` or `NTH_VALUE` argument that is not an INT64, FLOAT64, STRING
  or TIMESTAMP column; a `SUM`, `AVG`, `MIN` or `MAX` argument that is not an INT8,
  INT16, INT32, INT64 or FLOAT64 column; an argument that is not a column of the child; a `LAG` or
  `LEAD` default the column would change (a float over INT64, a string over a
  number, anything but a string over STRING, anything over a TIMESTAMP); a function the sink does not
  compute; and, for a value function or aggregate, a frame SQL refuses (a
  start of `UNBOUNDED FOLLOWING`, an end of `UNBOUNDED PRECEDING`, a
  `FOLLOWING` start ending at `CURRENT ROW` or `PRECEDING`, a `CURRENT ROW`
  start ending `PRECEDING`, each with DuckDB's reason), a negative offset,
  frame units that are
  neither `ROWS` nor `RANGE`, and a `RANGE` frame with an offset over a
  window whose `ORDER BY` is not one key of type INT64, INT32 or FLOAT64.
  Every other `ROWS` or `RANGE` frame is served. The sink declares a `SUM`,
  `AVG`, `MIN` or `MAX` column nullable when its argument is, and a `SUM`,
  `AVG`, `MIN`, `MAX`, `FIRST_VALUE` or `LAST_VALUE` column nullable when
  its frame need not hold the current row (and so can be empty). A
  partition top-n is refused with the same token, before its child is
  walked, for a descending list whose length is not the sort keys', a
  function other than `ROW_NUMBER` or `RANK`, and a partition or sort key the
  window's check refuses.
- `LOWERING_JOIN_UNSERVED`, naming the reason, raised before either child of
  the join is walked: a join type the plan IR does not define, a SEMI or ANTI
  join that builds its left side, a CROSS join that names a key, an equi-join
  with no key or with key lists of different lengths, more than 8 keys, a
  residual predicate, the sort-merge algorithm hint, a build side the plan
  does not define, a key that is not a column of its side, a key pair whose
  types the probe does not compare (INT64 and INT32 in any pairing, FLOAT64
  with FLOAT64, STRING with STRING, a DATE32 with a DATE32 or a naive
  microsecond TIMESTAMP, and each other temporal type with itself, a zoned
  TIMESTAMP only with the same zoning), and a join whose output names one
  column twice.
- `LOWERING_ASOF_UNSERVED`, naming the reason, raised before either child of
  the as-of join is walked: a strategy the plan IR does not define, key lists
  of different lengths, a key or ASOF column that is not a column of its
  side, a key pair the walker does not compare (INT32, INT64 and FLOAT64 with
  the same type, STRING or DICTIONARY with STRING or DICTIONARY), ASOF
  columns of two types or of a type other than INT32, INT64, FLOAT64 and the
  TIMESTAMP units, a tolerance of the other family than the ASOF column, and
  an output that names one column twice.
- `LOWERING_SINK_UNSERVED`, naming the triple or the key: a group key with a
  column of a type with no row (an 8- or 16-bit integer, a timestamp, a
  binary, ...), alone or beside served columns, or a segment whose triple has
  no row.
- `LOWERING_SCAN_NOT_TOTAL`: a Hive partitioned scan that lists its files
  lazily (a directory scan or a partition predicate), a Parquet scan on a
  store other than the local file system, S3, GCS and Azure (a scheme code
  that names none of them, by its number: `scheme 9://raw`), a local scan
  with an explicit file system binding, an Iceberg scan whose files the inputs
  do not carry (`an Iceberg scan whose files were not planned`), or a scan
  marked unbounded. The segment's Parquet arm carries the file list, the
  partition columns' constants and the store (`parquet_fs`: local, or an S3 or
  GCS bucket or an Azure container whose object keys the paths are), but no
  predicate, and its sources read a bounded input.
  The scan's display name is not part of the segment.
- `LOWERING_INPUTS_SCAN_COUNT`: the inputs do not hold one entry per scan.
- `LOWERING_UDF_UNDECLARED_READ`, naming the node, the `UdfRef` index and
  kind, the column and the read set: a `ROW` call's argument or a frame's
  group key that reads a column outside the function's read set, and a `ROW`
  or frame function that declares no read set.
- `LOWERING_UDF_UNSERVED`, naming the reason, raised before the node's child
  is walked: an index with no entry in the `UdfRef` list; an entry whose kind
  the node or call does not take (a frame node calls `MAP_BATCHES_FRAME`, a
  step node `STEP`, a call in an expression `SCALAR`, `ROW` or
  `MAP_BATCHES_COLUMN`); a call whose argument count, or a step whose literal
  count, is not the entry's declared argument count; a read set naming a
  column the input does not output, or outputs twice; a grouped frame (one
  call per group needs that group's rows gathered, which no segment does
  yet); a call inside another call's argument, inside a larger expression of
  a projection column (an operator, a function or a CASE, which evaluate it
  only on the rows they select), in a filter's predicate, in an aggregation's
  group key or argument, or in a frame's group key; a projection whose input
  already has the column name an `OP_UDF_APPLY` would append.

## What a segment records

`morsel_rows` comes from the host profile and the schema that flows into the
sink. `card_estimate_rows` is the row count of the scan's footers when the host
supplied statistics, an upper bound on the rows that reach the sink, and 0
otherwise and after a join or a frame (either can emit more rows than its
input has) and in a pipeline a step opens. `mem_estimate_bytes` is 0, and `AggSinkData.estimated_groups` is 0:
no memory decision is recorded, and no statistic a producer recorded in the
plan is read. Every segment has one partition, and its order key is the one
the Order section names. Whether an integer key's
aggregation is dense or partitioned is not a field of the IR and is not
recorded here. The payload narrowing rule of `lowering_rules` is not
called: the build segment of a join collects its rows whole.

## Joins

The build side is the one the plan records (`JoinData.build_side`). Lowering
never chooses or swaps it: RIGHT builds the right child, LEFT the left child,
and UNSET builds the right child. The left child is walked first, then the
right, so scans are met in pre-order whichever side builds; in a plan that
holds a shared-subplan reference the right child is walked first, as the
reference's producer visits a join, with the scan count set for each child,
so the scans keep their pre-order indices and the right child's segments take
the lower ids. The probe emits
its own columns and then the build columns (a SEMI or ANTI probe, its own
columns only). The `OP_JOIN_PROBE`'s join type is the probe's view, the probe
side as its left input: the plan's type when the right child builds; when the
left child builds, LEFT and RIGHT are exchanged and INNER, FULL and CROSS stay,
and a projection fused after the probe restores the node's column order and
names. A SEMI or ANTI join that builds its left child is refused. A CROSS join
names no key and its probe carries empty key lists. Several
joins on one probe pipeline each add their own build segment. A join, like a
projection, leaves no dictionary key to an aggregation above it.

## Order

An aggregation, grouped or not, with a `SUM` or `AVG` whose argument is
`FLOAT32` or `FLOAT64` in the child's schema is cut with `ORDER_ROW_RANGE`: the
engine's sink then folds each source position on its own (per group, in a
grouped sink) and adds the positions' sums in position order, so the double
sum is the same bits on every worker count and schedule of one lowered plan
(`pipeline_exec`). Every other segment is `ORDER_NONE`: an integer,
`DECIMAL`, `COUNT`, `MIN` or `MAX` fold is exact in any order. A
sort's output keeps the sort's order through filters,
projections and the final collect only as far as the engine's sink-output
source keeps it; lowering does not state more. A limit that reaches a
sort through projections and limits is cut as a `SINK_TOPN` segment, which
answers rows of the sort's order, ties kept in the collected order. A limit
above a sort with a filter between them is refused, because the rows it keeps
would depend on an order no segment records; so is a limit whose sort, or a
node between them, is a shared subplan other readers read whole (a sort that
only reads a shared subplan's segment is still one range), and a limit above a
window with a partition or order key (its rows come out in key order). A limit
above an aggregation that reads a sort is cut: the aggregation ends the sorted
stream.

## Dependencies

It depends on `host_profile`, `physical_plan`, `plan_ir`,
`plan_expr`, `plan_stats`, `scan_source`, `arrow`,
`containers` and the packages they need. Its `BUCK` file lists
`fs`, `objectstore`, `async_rt`, `shuffle`,
`engine_runtime`, `optimizer` and `sql` in
`closure_excludes`, so analysis fails if any of them enters the closure,
directly or through another package. The names are compared exactly:
`async_api`, a trait surface the closure needs, is not refused.

## Example

This lowers a Parquet scan with a projection and a pushed filter under the
reference host profile. The plan is one segment that reads the file and
collects its rows, and `render_lowered_plan` prints it.

```mojo module
from std.testing import assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, SchemaBuilder
from host_profile.host_profile import reference_host_profile
from lowering.lower import lower
from lowering.lowered_plan import LoweringInputs
from lowering.render import render_lowered_plan
from physical_plan.physical_plan import SINK_COLLECT
from plan_expr.expr import Expr, BIN_LE
from plan_expr.scalar_value import ScalarValue
from plan_ir.logical_plan import LogicalPlan, SOURCE_PARQUET
from plan_stats.table_stats import (
    ColumnStats,
    TableStats,
    STATS_SOURCE_PARQUET_METADATA,
)


def main() raises:
    var sb = SchemaBuilder()
    sb.add_field(Field("qty", ArrowType.INT64, False))
    sb.add_field(Field("price", ArrowType.FLOAT64, False))
    sb.add_field(Field("ship", ArrowType.INT64, False))
    var schema = sb.build()

    var projection = List[String]()
    projection.append("qty")
    projection.append("price")
    var keep = Expr.binary(
        BIN_LE,
        Expr.col_ref("ship"),
        Expr.literal(ScalarValue.from_int64(100)),
    )
    var plan = LogicalPlan.scan(
        String("lineitem.parquet"),
        SOURCE_PARQUET,
        schema^,
        Optional[List[String]](projection^),
        Optional[Expr](keep^),
    )

    var inputs = LoweringInputs()
    var stats = TableStats(
        6000,
        List[String](),
        List[ColumnStats](),
        STATS_SOURCE_PARQUET_METADATA,
    )
    inputs.add_scan(Optional[TableStats](stats^), List[String]())

    var lowered = lower(plan, reference_host_profile("example-build"), inputs)
    assert_equal(len(lowered.segments), 1)
    assert_equal(lowered.result_seg_id, 0)
    assert_equal(lowered.segments[0].sink_kind, SINK_COLLECT)
    assert_equal(
        lowered.segments[0].source_spec.parquet_path, "lineitem.parquet"
    )
    assert_true("SOURCE_PARQUET" in render_lowered_plan(lowered))
```
