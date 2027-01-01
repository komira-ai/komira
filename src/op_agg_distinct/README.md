# op_agg_distinct

The COUNT(DISTINCT) kernels of grouped aggregation. It holds the grouped COUNT(DISTINCT) driver over one batch, the streaming COUNT(DISTINCT) sink, the stage DISTINCT states, and the kernels they build on.

- `agg_count_distinct_strenc`: the STRING / LARGE_STRING group-key encode. A parallel pass hashes every row (FNV-1a 64 plus a length mix); dict ids are then assigned in FIRST-SEEN row order, verifying every hash hit against the bytes, by the first of three bodies that serves the key: one dictionary per row range merged in row order (`agg_cd_strenc_rowdict`, for keys with few distinct values), one dictionary per hash shard merged in parallel with the numbering preserved (`agg_cd_strenc_parb`, for at least 1,048,576 rows), or a serial open-addressed table. The first two leave the reverse map pointing into the source column's value buffer; the serial one builds an arena.
- `agg_cd_dictkey_encode`: `encode_dict_key_first_seen`, the same first-seen numbering for a DICTIONARY key column, by value (a dictionary that stores a value twice still yields one id), reading the column's window; a code past the dictionary raises.
- `agg_cd_distinct_set`: `CdDistinctSet`, the per-worker open-addressed set of (aggregate slot, group, value) pairs probed at insert; `admit` is True once per distinct pair.
- `agg_cd_heavy_split`: the heavy-group split. `cd_split_groups` and `cd_heavy_groups` pick, from a sample of group hashes, the groups whose share passes 1/(4K) or 2/K; `cd_pair_bucket` assigns a pair of such a group to a worker by (group, value).
- `agg_cd_group_ht_sizing`: the first size of a worker's group table, from an upper bound on the groups (the product of the key dictionaries' sizes plus NULL, capped at the rows) rather than from the rows.
- `agg_cd_key_emit`: `cd_emit_string_key_column`, which turns the output groups' dict ids into the STRING key column, for every group or for a bounded list of them.
- `cd_radix_parallel`: `radix_distinct_count` / `radix_distinct_count_multi`, the exact COUNT(DISTINCT) of one or several Int64 buffers: the values are partitioned by a value hash, each partition is deduped in parallel, and the counts are summed (equal values share a partition, so nothing is counted twice). `CdRadixOptions` picks the arm (a serial scatter below 125,000 values, a parallel scatter into L2-sized partitions above) and how buffers are freed; every setting returns the same count.
- `cd_radix_grouped`: `radix_distinct_count_grouped`, the same count for every group of a grouped drain, parallel across groups: big groups are split into value-hash sub-cells and every cell is one task.
- `cd_string_parallel`: `count_distinct_string_column`, the exact COUNT(DISTINCT) of a STRING / LARGE_STRING column (NULLs excluded) without materializing a value: rows are hashed in place, a per-task duplicate pre-filter drops proven repeats, packed (fingerprint, row) entries are scattered by hash and each partition is deduped with a byte-compare verify; `count_distinct_string_column_serial` is the serial arm by name. Any other column type raises.
- `streaming_agg_count_distinct`: `WorkerCDState`, the per-worker state of the streaming COUNT(DISTINCT) aggregation. Grouped, each row's key resolves to a group id (through a dense window when the key domain spans at most 65,536 keys, else a Dict with a one-entry last-key memo) and each value is appended to its (aggregate, group) cell unless it equals the cell's last value; fixed aggregates (SUM, COUNT, MIN, MAX, AVG) of a mixed query fold against the same group id, on a separate instantiation of the row loop. Ungrouped, values are deduped during the scan into per-partition hash sets. Its row loop is in `cd_stream_consume`. Each mechanism has a switch field (default: on, except scan-time dedup of a cell) and a counter, so a test can compare both arms and see which ran.
- `agg_sink_count_distinct`: `CountDistinctAggSink`, the `operator_api.MorselSink` of an aggregate whose COUNT(DISTINCT)s are grouped by at most one INT32 / INT64 key, optionally mixed with SUM, COUNT, MIN, MAX and AVG. `consume` applies the segment's filters and folds a batch into the worker's `WorkerCDState`; `combine` collects the workers; `finalize` emits the batch: ungrouped, the union of the workers' per-partition dedup sets (`agg_count_distinct_kernel`); grouped, one global group directory, the value buffers moved into `radix_distinct_count_grouped`, and the fixed aggregates merged (MIN and MAX in DuckDB's order, NaN largest). A NULL key is one group whose key reads back as NULL. `init_local` raises on a plan outside the sink's shape (more than one key, a key not declared INT32 / INT64, an aggregate other than COUNT(DISTINCT) / SUM / COUNT / MIN / MAX / AVG, a fixed aggregate without a key, an output schema that does not match the plan, an output type the sink cannot emit). The ungrouped union folds into worker 0's sets without copying them.
- `agg_cd_fixed_emit`: the output columns of the fixed aggregates, emitted at the type the plan declares (INT32 / INT64 / FLOAT32 / FLOAT64), NULL for a group no row contributed to, and the zero-row column of a declared type.
- `cd_global_dir`: `CdGlobalDir`, the map from every worker's group ids onto one global numbering in first-seen order, built once per finalize.
- `cd_passenger_lane_counter`: process-wide counters of the grouped batches consumed and of those that ran the fixed-aggregate lane.
- `distinct_state`: `DistinctState[*Keys]`, the stage DISTINCT breaker state: rows are deduped by their key columns (`distinct_key_column`: `DistinctKeyColumn_Typed[dt, col]`; `distinct_key_column_string`: `DistinctKeyColumn_String[col]`) through an open-addressing directory over a first-seen row index, and drained once each, in first-seen order. Float keys compare as DuckDB's DISTINCT does: every NaN is one value, and `-0.0` equals `0.0`. States combine across workers, and spill to and restore from a `engine_runtime` spill storage as THSPLC chunks. The key domain is fixed-width numeric and STRING keys with no NULLs: the state stores values and no validity, so `feed_row` raises on a NULL key. A state that still holds spilled rows raises from `drain_to_record_batch` and refuses to be the argument of `combine` until `restore_from_storage` has run.
- `agg_count_distinct_parallel`: `_execute_count_distinct_agg_parallel`, the grouped COUNT(DISTINCT) aggregate of one resident batch, optionally beside SUM, COUNT, MIN, MAX and AVG, grouped by any number of INT32 / INT64, STRING / LARGE_STRING or string-DICTIONARY keys. String keys are encoded to first-seen dict ids; every worker scans the whole batch and keeps the rows whose group-key hash buckets to it (`cd_parallel_state`: an OWNER pass writes one owner byte per row, an AGG pass keys and folds only owned rows), so a group never spans workers and the merge is a concatenation. When every aggregate is COUNT(DISTINCT), a heavy group is owned per distinct pair and its partial counts are folded back by full key. Values are DuckDB's: a NULL value is not counted, an all-NULL group counts 0, a NULL key is one group that reads back NULL, SUM / MIN / MAX / AVG of a group without input are NULL, integer inputs accumulate exactly in 128 bits (a SUM whose total is outside INT64 is refused with `int_sum_overflow_message`; AVG divides the exact total), and MIN / MAX order NaN above +inf (`cd_parallel_emit` builds the output columns). A value column of any aggregate except COUNT must be INT32, INT64 or FLOAT64 (the lanes it is read through); another type is refused by column name and type before anything runs. `_should_use_parallel_count_distinct` is the route threshold (65,536 rows, more than one worker).
- `agg_cd_strkey_fused`: the route the driver tries first for one STRING / LARGE_STRING key with only COUNT(DISTINCT) aggregates, over enough rows for the sharded dictionary pass: each shard admits the (key, value) pairs of the keys it owns while it numbers them, and the order-preserving merge carries the counts, so no group table or second pass is built. It declines (the general driver serves) for any other shape, a key column with a NULL, and a heavy key. `cd_strkey_fused_served_count` and `cd_strkey_fused_heavy_decline_count` are its route witnesses.
- `agg_cd_group_topk`: the bounded drain of a `TOPN(k)` above a grouped COUNT(DISTINCT): the aggregate columns of every group go through the caller's own `_execute_topn_sink` and comparator (`CdGroupTopKHint`), and the string key is built for the k survivors only. It changes cost, never the rows or their order, and declines (every group emitted) for a hint it does not serve.
- `distinct_state_untyped`: `DistinctState_Untyped`, the same DISTINCT dedup over a key and payload layout known only at run time (a list of `ColDescriptor`s): keys and pass-through payloads are stored in a `column_format` slot store, located through `op_join_build`'s hash directory, and read back per column in first-seen order (payloads carry each key's first occurrence). Every NULL key is one value apart from every non-NULL value, float keys follow the float model (every NaN one value, `-0.0` equals `0.0`), and DECIMAL128 keys compare both words; the `*_validity` readers say which cells are NULL.
- `median_parallel_drain`: `parallel_group_finalize_column`, which finalizes each occupied group of an aggregate (the stage MEDIAN drain) and appends the output column, fanning the groups out over the dispatcher's workers from 256 groups up; the column is the same either way.

The numbering of the string encode is the driver's output group order, so every body must number identically; the tests hold each parallel body to the serial one. The `cd_*_count` / `reset_*` functions are process-wide counters that let a test see which route ran. The encode entry points take the raw value and offset buffers of a column and are package-private.

## Examples

A per-worker distinct-pair set admits each (aggregate slot, group, value) pair once, and allocates nothing until the first insert.

```mojo module
from op_agg_distinct.agg_cd_distinct_set import CdDistinctSet, cd_pair_tag
from std.testing import assert_equal, assert_false, assert_true


def main() raises:
    var s = CdDistinctSet()
    s.reserve_hint(100)
    assert_equal(s.capacity(), 0)

    var group7 = cd_pair_tag(0, 7)
    assert_true(s.admit(group7, Int64(42)))
    assert_false(s.admit(group7, Int64(42)))
    assert_true(s.admit(group7, Int64(43)))
    assert_true(s.admit(cd_pair_tag(0, 8), Int64(42)))
    assert_true(s.admit(cd_pair_tag(1, 7), Int64(42)))
    assert_equal(s.count(), 4)
```

The global group directory maps each worker's group ids onto one numbering in first-seen order, with the NULL key as its own group.

```mojo module
from op_agg_distinct.cd_global_dir import CdGlobalDir
from std.testing import assert_equal


def main() raises:
    var d = CdGlobalDir()
    var keys0: List[Int] = [5, 7]
    var nulls0: List[Bool] = [False, False]
    var keys1: List[Int] = [7, 9, 0]
    var nulls1: List[Bool] = [False, False, True]

    var map0 = d.map_worker(keys0, nulls0)
    var map1 = d.map_worker(keys1, nulls1)

    assert_equal(map0[0], 0)
    assert_equal(map0[1], 1)
    assert_equal(map1[0], 1)
    assert_equal(map1[1], 2)
    assert_equal(map1[2], 3)
    assert_equal(d.null_gid, 3)
    assert_equal(len(d.keys), 4)
    assert_equal(d.runs[1], 2)
```
