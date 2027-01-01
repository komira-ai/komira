# Row sampling: DataFrame.sample, LazyFrame.sample and a repeatable random split

Status: design; slices 1 (xxh3 in `hashing`) and 2 (the hash and `EXPR_ROW_SAMPLE`) are built, the rest is not. **EXISTS** marks code on `main`. **PROPOSED** marks something new.
*(inferred)* marks a statement the author deduced rather than read. *(to confirm)* marks a fact the
named slice checks first. No slice is built before the owner approves this document. Tracked by
komira-ai/komira#2340, which blocks rank 64 of the
[common-tasks catalogue](../tasks/catalogue.json), "How do I sample random rows or split train and
test?".

komira's language SDKs are frame APIs, and libkomira's C API takes plans. SQL is parsed into a plan by
a separate library, designed on its own. So sampling ships on the frames, and this document adds no
SQL spelling ([Out of scope](#out-of-scope)).

## Questions for the owner

The rest of the document follows these recommendations.

**Already ruled by the owner:**

- Sampling ships on the frames only: pandas `df.sample`, and polars `sample` on `LazyFrame` and on
  `DataFrame`.
- The SQL surface (`USING SAMPLE`, `TABLESAMPLE`) is left to the SQL library's own design.
- The split verb is Spark's: `frame.random_split(weights, seed=None)`, a method of both frames, with
  the meaning of Spark's `DataFrame.randomSplit`. Weights are normalised to sum 1, each row lands in
  exactly one split, and the same seed gives the same splits
  ([decision 5](#5-three-sizes-and-the-operators-they-become)).
  It is not scikit-learn's `train_test_split`, and the question this document asked about that
  name (Q2) is closed.

**Open:**

| # | question | pandas / polars | recommendation |
|---|---|---|---|
| Q1 | Does komira return the library's rows for the same seed? | pandas draws from NumPy's generator, and polars from its own. Neither generator is repeatable across thread counts in a plan that runs in parallel. | **No.** komira promises a repeatable sample of its own. The same seed over the same data gives the same rows on every run, at every thread count, on every platform and in every later release. The user docs say so in one sentence (see [What the user sees](#what-the-user-sees)), and a ruling of [dataframe_surface.md](dataframe_surface.md) §8 lists the departure ([decision 7](#7-the-departure-from-the-libraries)). |
| Q3 | Is `df.sample(frac=0.2)` an exact count? | pandas returns `round(frac * len(df))` rows. polars returns `int(fraction * height)` rows. Both counts are exact. | **Yes, exact.** It costs a sort of the whole input by sample key ([decision 5](#5-three-sizes-and-the-operators-they-become)). `sample` offers no approximate share, so a fraction has one meaning there. The only approximate sizes are `random_split`'s, which are Spark's meaning. |

## What the user sees

The PROPOSED surface once every slice has landed:

```python
import komira
from komira import pl

df = komira.read_parquet("events.parquet")
five = df.sample(n=5, random_state=7)              # exactly 5 rows
fifth = df.sample(frac=0.2, random_state=7)        # exactly round(0.2 * len) rows
train, test = df.random_split([0.8, 0.2], seed=7)  # each row in exactly one

lf = pl.scan_parquet("events.parquet")
lf.sample(n=5, seed=7).collect()
lf.sample(fraction=0.2, seed=7).collect()
train, test = lf.random_split([0.8, 0.2], seed=7)
```

The sentence the user docs carry, word for word:

> komira's sample is repeatable: with the same seed, over the same files with the same rows in
> each, it returns the same rows on every run, with any number of threads, and in later releases.
> It does not return the rows pandas, polars or Spark return for that seed. Without a seed, each
> `sample` or `random_split` call picks a new seed, and `explain()` shows the seed it picked.

What does not change: every sample form that [Out of scope](#out-of-scope) lists stays refused by
name.

## What exists today

All **EXISTS**, checked on `main`:

- **The plan has no sample node.**
  - `src/plan_ir/logical_plan.mojo` declares `PLAN_SCAN` (0) to `PLAN_STEP` (20). Ids 16 and 17 are
    retired.
  - The plan's one expression that hashes is `EXPR_ROW_SAMPLE` (engine tag 31 in
    `src/plan_expr/expr.mojo`). Nothing in this tree produces it yet: no node expands into it, and
    only an OPTIMIZED plan carries it.
  - No scan produces a row-position column.
- **The Python skins refuse it.**
  - `python/komira/_refusals.py` holds `.sample() is not supported: it picks rows at random, and a
    plan names no random rows` for `DataFrame` and `Series`. This is the same text as the refusal
    table in [dataframe_surface_verbs.md](dataframe_surface_verbs.md).
  - `komira.pl` has no row for it, so `lf.sample` raises Python's own `AttributeError`.
  - `komira.pl` has `LazyFrame` and no `DataFrame` (`python/komira/pl/__init__.py`, `__all__`).
- **SQL refuses the clause by name.** `src/sql/sql_parser.mojo` `_refuse_unsupported_clause` refuses
  `TABLESAMPLE` / `USING SAMPLE`, and `src/sql/sql_fn_table.mojo` refuses `random` and `setseed`
  with `_R_NONDET`.
  - `_R_NONDET` gives the reason a per-row random cannot work in this engine: it "would produce a
    different column for the same query depending on batch size and parallelism".
  - This document changes neither refusal.
- **What a design can build on:**
  - **TopN is the same on any worker count.** `PLAN_TOPN` is cut as `SINK_TOPN`
    (`src/pipeline_exec/sink_sort.mojo`). Each worker keeps its smallest `offset + n` rows, ties
    broken by source position, and `combine` merges them. The result equals the full sort's slice
    on any worker count.
  - **`LIMIT` is not.** It shares one atomic budget across workers (`src/pipeline_exec/op_limit.mojo`),
    so which rows survive depends on the schedule.
  - **Stable hashes and entropy exist, in part.**
    - `src/hashing/src/hashing/xxh3.mojo` is an xxh3-64 scalar reference for row-block keys, in
      `hashing` since slice 1 (it was `src/row_format/xxh3.mojo`). Its header promises
      cross-version and cross-architecture stability for inputs up to 240 bytes.
    - Its public seeded entry, `xxh3_64_seeded_span(bytes, seed)`, takes any seed and has the same
      240-byte limit and refusal as `xxh3_64_scalar_span`, which is the seed 0 case. It has vectors
      for nonzero seeds. `hashing` also holds `H`, the key, the in-range test and the mix
      (`src/hashing/src/hashing/row_sample.mojo`).
    - `src/hashing` holds `fnv1a_64`, which uses the published constants.
    - `crypto.system_entropy` (`src/crypto/src/crypto/rng.mojo`) reads the operating system's random
      source.
  - **The plan cache sees what the render shows.** `LogicalPlan.structural_hash` is FNV-1a over the
    plan's render (`src/plan_ir/plan_display.mojo`). A field the render leaves out is merged in the
    plan-compile cache, which is a wrong answer, not a slow one.
  - **Filters do not move across unknown nodes.** The optimizer's filter, limit and projection rules
    leave a node they do not know in place and do not move a filter below it
    (`src/optimizer/optimizer_filter.mojo`, `optimizer_misc.mojo`). A node with no cutter arm fails
    at lower with `LOWERING_UNCUTTABLE_NODE`.
- **Rank 64 has no page.** `docs/tasks/catalogue.json` lists it as a `gap` naming
  komira-ai/komira#2340, and `python/docs/tasks/` has no `64-*` directory.

## The decisions

### 1. Rows are chosen by a seeded hash of a stable row identity, not by a random stream

A random stream fails for the reason `_R_NONDET` gives. Each worker draws in claim order, so the
rows a stream picks depend on the number of workers, the morsel size and the schedule. komira
instead gives every row a 64-bit **row identity** `id` that does not depend on how the work was
split. Its sample hash is then

```
H(seed, id) = xxh3_64(seed, le64(id))          (sample version 1)
```

`le64` is the little-endian 8-byte encoding. A row's fate depends on its `H` in one of two ways.

**By a range of `H` (`random_split`).** A split keeps a row when `lo ≤ H < hi`:

- `lo` and `hi` are integers the producer computes from the normalised weights (decision 5).
- A row's fate depends only on its own identity, so the answer is the same however the rows are
  split.
- Splits with adjacent ranges are disjoint and together hold every row.
- A split commutes with any filter: filtering then splitting keeps the same rows as splitting then
  filtering.

**By rank (`sample`).** A sample keeps the rows with the smallest `(H, id)`:

- `H` is compared unsigned and `id` as an `Int64`.
- `ROWS(n)` keeps the first `n` rows in that order, and `FRACTION_EXACT` keeps the first `g(N)`
  (decision 5).
- For `ROWS(n)` this is a TopN, and TopN already gives the same rows on any worker count.

Only rows whose ids collide tie on both keys (decision 2). TopN then breaks the tie by source
position, which does not depend on the schedule. So the promise holds up to id collisions, which this
document accepts.

**The rule is part of the format.** A plan names its `sample_version` (1). Version 1 fixes
everything that decides which rows are kept:

- the hash `H`, `mix` and `fnv1a_64`;
- the identity table of decision 2, with the scan-root rule;
- the encoding of group keys for an aggregate's identity, which is defined for this purpose and
  not borrowed from `src/row_format`, whose encoding may change;
- the outer-join constant;
- the rounding rules and the split's boundary rule.

A reader refuses a version it does not know, and no release changes what version 1 means. A later
change to any of these is version 2. This is what lets a seeded plan from one release return the
same rows in every later one, as [optimized_plan.md](optimized_plan.md) §9.1 requires of every plan
("on the same pinned data it produces the result it" produced).

- Rejected: a seeded random stream per worker. The answer would depend on the schedule, which is
  the objection `_R_NONDET` already makes.
- Rejected: a hash of the row's column values. Equal rows would share one fate, so two duplicate
  rows would always be kept or dropped together. That is not a sample of rows.

### 2. The row identity of each relation

The identity is defined over the plan, so it is the same however the engine runs the plan. Each
rule below gives the identity of a node's output rows. "Preserves" means each output row keeps
the identity of the input row it came from. `mix(a, b) = xxh3_64(0, le64(a) ‖ le64(b))`.

| relation | identity |
|---|---|
| scan of files (Parquet, CSV, JSON lines; one file, a list, a glob, a directory, Hive partitions) | `mix(fnv1a_64(rel_path), row)`. `rel_path` is the file's path relative to the scan root (below). `row` is the 0-based position of the row in its file. **Parquet:** the rows of the earlier row groups, read from the footer, plus the offset in the row group. It is the position in the file under every skip the reader makes: row groups pruned by statistics, pages skipped by the page index, rows dropped by a filter fused into the reader. **CSV and JSON lines:** the record number, counted in file order by the reader. A header line does not count. A record the reader skips as malformed does count, so skipping one does not shift the rest. *(to confirm in slice 3: the CSV reader reads the whole file before its first morsel, and the JSON-lines reader reads whole-line chunks in order, so each can number its records serially.)* |
| scan of a resident Arrow table (`komira_register_arrow_stream`, removed in ABI 2.0, 2027-01-01; the rule is for any resident table a plan reads) | `mix(0, row)`, the row's position in the stream |
| Iceberg scan | `mix(fnv1a_64(rel_path), pos)`, the data file's path relative to the table location and Iceberg's own row position. Delete files remove rows but do not renumber them. *(to confirm in slice 5)* |
| filter, project, sort, limit, TopN, window (`PARTITION_BY`), partition TopN, cast-to-varchar | preserves |
| a shared subplan (`CSE_REF`) | the identity of its canonical subtree, so every reference agrees |
| inner, cross, semi, anti and as-of join | `mix(left_id, right_id)`. A semi or anti join keeps `left_id`. An as-of join matches at most one right row per left row, so it takes `mix(left_id, right_id)` the same way. |
| outer join, the side with no match | that side's id is the constant `0xFFFF_FFFF_FFFF_FFFF` |
| aggregate, distinct | `xxh3` of the group key's sample-identity encoding (defined for sample version 1, decision 1), which is unique per output row. A global aggregate's one row has `mix(0, 0)`. |
| union of branches | `mix(branch_index, id)` |
| UDF frame function (`MAP_BATCHES`), UDF source (`STEP`), an unbounded (streaming) scan, and every node kind not named in this table, now or later | none. The expansion pass refuses the sample with `SAMPLE_NO_ROW_IDENTITY`, which names the node kind (decision 9). A new node kind gets an identity row here, or it stays refused. |

**The scan root.**

- **A glob or a directory:** the root is the directory it names, the part before the first
  wildcard. Adding a file under that root adds identities and changes none.
- **An explicit list of files:** the root is the longest common directory of the list. Adding a
  file from outside that directory moves the root and changes every identity of the scan, and the
  user docs say so.
- **A single file:** `rel_path` is its file name.

So the same files read through another absolute path, from another machine, or listed in another
order give the same identities.

**Two samples in one plan.** Two scans can number their rows alike, for example two single files
with the same file name. If both are sampled with the same seed and then joined, the two samples are
correlated:

- **Unseeded samples** each draw their own seed (decision 6), so this cannot happen by chance.
- **Explicit seeds:** a user who passes the same seed to both asks for it. The verb's page says to
  use different seeds there.

Identities can collide, since 64 bits holds about `N² / 2^65` colliding pairs among `N` rows. Two
rows that collide share their fate. The user docs do not mention this.

- Rejected: the file's ordinal in the listing as its identity. Adding a file renumbers the files
  after it.
- Rejected: the absolute path. Moving the data would change the sample.
- Rejected: the morsel's `partition_id` and the row's offset in the morsel. The Parquet partition
  id is stable (`claimed_row_group × 2^20 + unit`), but the offset in a morsel moves with the morsel
  size and with filters fused below the sample.

### 3. One plan node, expanded by the optimizer into nodes that exist

**PROPOSED:** `PLAN_SAMPLE`, a single-child node with payload `SampleData`.

Its numbers are not fixed here. It takes the next free engine tag and `PlanTag` when its slice
lands. [optimized_plan_sources.md](optimized_plan_sources.md) already reserves:

- engine tags 21 and 22 (wire 22 and 23) for index lookup and expand.

So if those land first, the sample takes engine tag 23 (`PlanTag` 24).

The expression took its numbers in slice 2: `EXPR_ROW_SAMPLE` is engine tag 31 and `ExprTag` 32, the
`WireExpr` arm is field 31, and the OPTIMIZED plan's `format_version` is 2. Vector distance, which
the same document reserves, takes the next free numbers when it lands.

| field | meaning |
|---|---|
| `size` | one of `ROWS(n)`, `FRACTION_EXACT(fraction, rounding)`, `HASH_RANGE(lo, hi)` (decision 5), a oneof so a later size is an additive case |
| `seed` | `UInt64`, always set: an unseeded sample is given a seed by its producer (decision 6) |
| `sample_version` | 1 (decision 1) |

The producers write only this node:

- the pandas-shaped skin;
- the polars-shaped skin;
- the Mojo plan builder in `src/sdk`, which the Mojo frame API uses;
- `random_split` on both frames, which writes one node per split, all with the same seed.

A new optimizer pass, `expand_row_samples`, runs as the first step of the optimizer driver
(`src/optimizer/optimizer_driver.mojo`). That is after the caller's `view_resolution_pass` and before
step 1 (`partition_prune_scans`), and the driver's order comment gains the step. The pass rewrites
each `PLAN_SAMPLE` into nodes the engine already runs:

1. It asks each scan below the sample for its row-identity column. This is a new optional `ScanData`
   field, `row_id`, which carries a column name the pass picks so that it clashes with no column of
   the schema.
2. Through each node between the scan and the sample, it carries or builds the identity by
   decision 2's table, adding a projection of `mix(...)` above a join.
3. It replaces the sample:
   - `ROWS(n)` becomes `TOPN([row_sample_key(seed, id), id], n)`.
   - `FRACTION_EXACT` becomes `SORT([row_sample_key(seed, id), id])` under a count-relative range
     (decision 5).
   - `HASH_RANGE(lo, hi)` becomes `FILTER(row_sample_in_range(seed, lo, hi, id))`.
4. It adds a projection on top that drops the helper columns.

`row_sample_key`, `row_sample_in_range` and `mix` are the three ops of one **EXISTS** expression
kind, `EXPR_ROW_SAMPLE`. The pass that builds it from `PLAN_SAMPLE` is still **PROPOSED**.
`row_sample_key` returns `H xor 2^63` as `Int64`, so signed order is `H`'s unsigned order, and no
unsigned column type is needed.

After the expansion, the other rules see a TopN, a sort under a range or a filter, and they are
already right:

- **No filter moves below a TopN or a sort.** An exact sample needs that: a filter above a sample is
  not the same as a sample of the filtered rows.
- **Filter pushdown may move other predicates past a split's filter.** That is correct, because a
  split commutes with filters (decision 1). The predicate cannot be pushed into a Parquet reader, so
  it stays a fused filter above the scan.
- **Lowering never sees `PLAN_SAMPLE`.** It follows the rule `PLAN_VIEW_REF` follows: a sample node
  that reaches the cutter is a bug, refused as `LOWERING_UNCUTTABLE_NODE`.

The node, not a desugar in each producer, is the choice because the identity rules of decision 2
then live in one place, the Mojo pass. If each producer desugared, both Python skins, the Mojo
builder and any later SDK would each carry the identity rules for joins and aggregates, and they
could drift apart. A desugar would also lose the user's words in `explain`. The node renders as
`Sample(rows 5, seed=7)` in the logical plan, and the optimized plan shows the TopN, sort or filter
it became.

**The wire, additive only (B8):**

- **The RAW plan.** `WirePlan` gains the arm `sample`, field 25. Fields 23 and 24 are held for
  `index_lookup` and `expand` (optimized_plan.md §5.2). `PlanTag.SAMPLE` is added, numbered as above,
  and so is a `WireSampleNode` message.
- **The OPTIMIZED plan.** It never carries the node. It carries the expansion: the `EXPR_ROW_SAMPLE`
  arm, the scan's `row_id` field and the count-relative range.
  - These are new fields under a new `format_version` (§9.2). Slice 2 added `format_version` 2
    with the first of them, the `EXPR_ROW_SAMPLE` arm (optimized_plan.md §5.2 and §9.2). The
    scan's `row_id` and the count-relative range are still **PROPOSED**.
  - The RAW plan refuses all three by name, so a producer has one way to write a sample.
  - A plan that does not sample keeps its older `format_version`.

- Rejected: a desugar in each producer, onto a seeded hash and then a TopN. It needs the same
  expression kind and scan field, and it puts the identity rules in every producer.
- Rejected: an engine operator with its own sink. Exact `n` reuses `SINK_TOPN`, which is already
  deterministic, an exact fraction reuses `SINK_SORT`, and a split is a fused filter. A new sink
  would repeat that work.
- Rejected: optional sample fields on `WireScanNode`. They would cover a sample of a table, but not
  a frame sampled after a filter or a join.

### 4. Where the sample runs

The sample applies where the verb stands in the chain: `df[df.x > 0].sample(n=5)` samples the
filtered rows, and `df.sample(n=5)[df.x > 0]` filters a sample of five rows. The skin keeps that
order, and the TopN keeps the optimizer from changing it. A split's position does not change its
rows, since it commutes with filters.

The row-order rule of [dataframe_surface.md](dataframe_surface.md) §7 carries over:

- A sample of an ordered frame is placed below its sort, so the frame stays ordered, as a filter
  does.
- A sample of an unordered frame promises no order.

### 5. Three sizes and the operators they become

| spelling | size | rows returned | operator after expansion | memory |
|---|---|---|---|---|
| `df.sample(n=)`, `lf.sample(n=)` | `ROWS(n)` | exactly `n`; an error when the input has fewer (decision 9) | `SINK_TOPN` | `n` rows per worker |
| `df.sample(frac=)` | `FRACTION_EXACT`, pandas' rounding | exactly `round(f × N)`, Python's `round` (half to even) | `SINK_SORT` with a range set at `combine` | the whole input, spilled as a sort spills |
| `lf.sample(fraction=)` | `FRACTION_EXACT`, polars' rounding | exactly `floor(f × N)` | as above | as above |
| `df.random_split(weights, seed=)`, `lf.random_split(weights, seed=)` | `HASH_RANGE(lo, hi)`, one node per split | each row in exactly one split, split `i` with chance `w_i / Σw`; the counts are not exact, as in Spark | fused filter | none |

The pandas and polars roundings are *(to confirm against the pinned pandas 3.0.6 and polars 1.44.2 in
slice 7)*.

**The rounding is exact.** The fraction is carried in the plan as the IEEE double the user gave.

- **pandas:** `f × N` is the double product with `N` converted to a double. It is then rounded half
  to even, as Python computes `round(frac * n)`.
- **polars:** the same product, truncated.

The engine applies the rule the plan names, so the skins never compute `N`.

**The count-relative range.** `FRACTION_EXACT` needs the input's count `N`, which is known only when
the sort's `combine` has every row. So **PROPOSED** `LimitData` gains an optional field
`count_relative`.

- Its start and end are each a fixed count, `fraction × N` under a named rounding, or `N`.
- It is cut only over a sort, as a `SINK_SORT` range resolved at `combine`.
- It is admitted only in the OPTIMIZED plan.

**The split.** `random_split(weights, seed=None)` follows Spark's `DataFrame.randomSplit`:

- **Weights are normalised.** With `S = Σ w_i`, the cumulative boundaries are `c_0 = 0` and
  `c_k = c_(k-1) + w_k / S`, computed in IEEE doubles in that order, as Spark computes them.
- **Each split is a range of `H`.** Split `k` is `HASH_RANGE(lo_k, hi_k)`, where
  `lo_k = floor(c_(k-1) × 2^64)` and `hi_k = floor(c_k × 2^64)`. The last split has no upper bound,
  so a rounding error in the last boundary cannot drop a row.
  - Multiplying a double by `2^64` is exact, so both bounds are exact integers.
  - The Python skins and the Mojo builder compute the same bounds, and the bytes test holds them
    equal.
- **Every row lands in exactly one split,** because the ranges are adjacent and cover `[0, 2^64)`.
  Split `k` holds about `w_k / S` of the rows. The counts are not exact, which is also true of
  Spark's.
- **The same seed gives the same splits.** All splits of one call share one seed, drawn once when the
  call has none.
- **The splits are separate plans.** Each is a frame that runs on its own, so the promise that they
  are disjoint and cover the input holds only while the files do not change between their runs.
  Spark says the same of its splits.
- **The result is a Python list of frames,** one per weight, in the order of the weights, each a frame
  of the same kind as the one called.

- Rejected: scikit-learn's `train_test_split`, ruled out by the owner.
- Rejected: exact split sizes. They would cost a sort of the whole input, and Spark's meaning is
  approximate.
- Rejected: an approximate share for `sample`'s `frac` or `fraction`. Neither library's argument
  means that, so it would be a near miss (dataframe_surface.md §6). The hash range is used only by
  `random_split`, whose Spark meaning it is.

### 6. Seeds, unseeded samples and the plan cache

- **The seed is always in the plan.** It is rendered by `plan_display`, so it is part of
  `structural_hash` and of the plan-compile cache key.
  - Two samples that differ only in seed never share a cache entry, and the same seed over the same
    plan does.
  - The seed is also in the OPTIMIZED plan's canonical body and digest.
- **An unseeded sample gets its seed when the user asks for the sample:**
  - **pandas skin:** `df.sample(n=5)` draws its seed when it is called, as pandas draws its rows
    when called. `s = df.sample(5)` is then one fixed sample, and `s.materialize()` twice returns
    the same rows. A second `df.sample(5)` draws again.
  - **polars skin:** `lf.sample(n=5)` behaves the same, drawing when it is called.
  - **Mojo plan builder:** the same, drawing with `crypto.system_entropy`.
  - **Both Python skins** draw 64 bits from the operating system (`secrets.randbits(64)`) through one
    private function that a test replaces with a fixed value.
  - Each unseeded sample is a new plan, so it never hits the plan-compile cache. The verb's page
    says so.
- **`explain()` shows the seed**, so any sample can be repeated.
- **Seed range.** An `int` from 0 to `2**64 - 1`. Anything else is refused (decision 9).
- **Why the seed is fixed in the plan, and not drawn when the plan runs.** optimized_plan.md §9.1
  promises the same result for the same plan on the same pinned data, and a seed drawn at run time
  would break that promise. Here the seed is part of the plan's identity, so the cache key is honest.

### 7. The departure from the libraries

[dataframe_surface.md](dataframe_surface.md) §8 gets a ruling, marked **differs**, for pandas
`random_state` and polars `seed`. This is the "departure that section 8 lists" which §6's
no-near-miss rule allows.

- **What komira promises:**
  - the size;
  - the subset: every sampled row is a row of the input;
  - repeatability, over the same seed and the same files, across runs, thread counts, platforms and
    later releases.
- **What komira does not promise:** that the rows are the library's rows for that seed.
- **One more difference:** a frame's `n` larger than the input raises at the terminal, not at the
  call (decision 9).

The end-to-end tests against the pinned libraries compare only what the libraries fix: the count and
that the result is a subset of the input.

### 8. The surfaces

**pandas-shaped skin.** `DataFrame.sample(n=None, frac=None, replace=False, weights=None,
random_state=None, axis=None, ignore_index=False)`, pandas' signature:

- The refusal row for `sample` leaves `DataFrame`.
- `Series.sample` stays refused, as the `Series` table gains no verb here.

**polars-shaped skin.** `LazyFrame.sample(n=None, *, fraction=None, with_replacement=False,
shuffle=None, seed=None)`, the signature of polars' `DataFrame.sample`:

- The owner ruled `sample` onto `LazyFrame` as well as `DataFrame`, and the verb table marks
  `LazyFrame.sample` as komira's: polars has it on `DataFrame` only.
- `komira.pl` has no `DataFrame` today, so `DataFrame.sample` comes with that class, with the same
  signature and the same node.

**The split.** `random_split(weights, seed=None)` on `komira.DataFrame` and on
`komira.pl.LazyFrame`, with Spark's name in snake case and Spark's meaning:

- The owner ruled the name. The verb tables mark it as following Spark, since neither pandas nor
  polars has a split verb.
- `weights` is a list or tuple of non-negative numbers, at least one of them positive.
- `seed` takes an `int` in the same range as `sample`'s seed.
- It returns a list of frames of the same kind, one per weight.

**Mojo.** The plan builder in `src/sdk` gains `sample(n=, fraction=, seed=)` in the polars shape, and
`random_split(weights, seed=)`. It is the builder the Mojo frame API uses. Its plan is the bytes the Python skins must equal
(dataframe_surface.md §11).

**TypeScript.** Not in this document. Its frame API can write the same node later, with no change to
this design.

The capability matrix (`tests/surface_capability_matrix.bzl`) gains a `sample` row grounded on
`PLAN_SAMPLE`, with cells for `pandas`, `polars` and `mojo_polars`.

### 9. Refusals and errors, each by name

**Python, at the call** (dataframe_surface.md §6):

| call | what it raises |
|---|---|
| `n` and `frac` (or `fraction`) both given | `ValueError`, the library's own message |
| `frac > 1` or `fraction > 1` | `ValueError`, the library's own message (both require replacement for it) |
| a negative `n`, a negative fraction | `ValueError`, the library's own message |
| `replace=True`, `with_replacement=True` | `UnsupportedOperation` |
| `weights=` | `UnsupportedOperation` |
| `random_state=` a `Generator`, `RandomState` or array; a seed outside `[0, 2**64)` | `UnsupportedOperation`, saying to pass an `int` in that range |
| `axis=1` | `UnsupportedOperation` |
| polars `shuffle=True` | `UnsupportedOperation`, saying "a plan has no random row order; sort the sample" |
| `random_split` with an empty `weights`, a negative weight, or weights that sum to 0 | `ValueError`, with the meaning of Spark's messages *(to confirm the wording in slice 8)* |
| `random_split` with a non-numeric weight | `TypeError` |
| `random_split` with a seed that is not an `int` in `[0, 2**64)` | `UnsupportedOperation`, saying to pass an `int` in that range |

- `shuffle=None` and `shuffle=False` are accepted. False keeps an ordered frame ordered (decision 4).
- pandas `ignore_index` is accepted and does nothing, as in `sort_values`, since a frame has no index.
- `n` defaults to 1 when neither `n` nor `frac` is given, as both libraries do.

**At the terminal:**

- **`SAMPLE_LARGER_THAN_INPUT`:** a `ROWS(n)` sample whose input has fewer than `n` rows raises
  `KomiraError` with this code. The libraries raise at the call, but komira knows the count only
  when the plan runs. Decision 7's ruling lists the difference.
- **`SAMPLE_NO_ROW_IDENTITY`:** a sample over a relation with no identity in decision 2's table (a
  UDF frame function or source, an unbounded scan, or a node kind the table does not name) raises
  `KomiraError` with this code. It names the node kind with the sentence "these rows have no stable
  identity to sample".

## Out of scope

- **SQL** (`USING SAMPLE`, `TABLESAMPLE`, `random()`, `setseed()`). SQL moves to a separate library
  with its own design. The refusals in `src/sql` stay as they are.
- **Other sampling methods:** with replacement, weighted, stratified or per-group, and block
  sampling.
- **A random row order:** `shuffle=True`.
- **Sampling an unbounded (streaming) scan.**
- **Estimators** that scale a sample's aggregates up to the whole table.
- **`Series.sample`, the TypeScript frame API and Excel.** Each can later write the same node without
  changing this design.

## What must always hold?

- **Repeatability.** For a plan with seed `s`, over the same files with the same rows in each, the
  sampled rows are the same on every run, at every worker count and morsel size, on every release
  platform, and in every later release.
- **The size is exact where the verb says so.** `ROWS(n)` returns `n` rows or raises
  `SAMPLE_LARGER_THAN_INPUT`. `FRACTION_EXACT` returns `g(N)` rows, where `g` is the rounding rule
  the plan names (decision 5). A split's size is approximate, as in Spark.
- **A sample is a subset of its input.** As a multiset, every sampled row is a row of the input.
- **The splits of one `random_split` partition the input.** Over the same data, every input row is
  in exactly one split.
- **A split commutes with a filter.** `Split(Filter(X))` and `Filter(Split(X))` keep the same rows,
  because a filter preserves identity.
- **The seed is in the render.** Plans that differ only in seed have different `structural_hash`
  values.
- **The engine never sees the node.** No `PLAN_SAMPLE` reaches lowering, and no RAW plan carries
  `EXPR_ROW_SAMPLE`, `row_id` or `count_relative`.
- **A sample with no row identity is refused by name.** It never runs over rows in the order they
  happened to arrive.

## How is it tested?

No test draws a random number. Seeds are fixed, and an unseeded sample gets its seed from an entropy
source that the test replaces. Every check is one of the following.

1. **Known-answer vectors.**
   - **The hash.** `H`, `mix` and `fnv1a_64` on fixed inputs, held to xxHash's and FNV's published
     vectors.
   - **The recorded results.** For seeds 0, 7 and `2**64 - 1`, over a 1000-row fixture, the test
     records the ids that `ROWS(10)` and `FRACTION_EXACT(0.2)` keep, under each rounding, and the
     ids in each split of `random_split([0.7, 0.2, 0.1])`.
   - **The split's bounds.** The `lo` and `hi` integers for fixed weight lists, among them `[1, 1]`,
     `[0.8, 0.2]`, `[1, 2, 3]` and `[0.1] * 10`.
   - **What changing the hash costs.** Changing the hash's bits fails these recorded results, and
     the golden corpus of optimized_plan.md §9.4 then holds them across releases.
2. **Properties on fixed seeds.** Each holds for every seed in a fixed list of 32:
   - exact `n`, and the exact count of each rounding rule;
   - the result is a subset of the input;
   - the splits of one call are disjoint and together hold the input;
   - a split commutes with a filter;
   - a sample over a filter keeps only rows that pass the filter.
3. **The same rows however the work is split.** The same plan is run:
   - with 1, 2 and 8 workers, and with three morsel sizes;
   - with a Parquet file written as 1 and as 7 row groups;
   - with row groups pruned by a filter, and pages skipped by the page index;
   - with a malformed CSV record skipped;
   - with the files of a glob listed in two orders.

   The sampled ids are compared for equality. These tests run on the farm like every welded test,
   and they assert no timing (T10).
4. **Boundary cases:**
   - **Sizes:** `n = 0`, `n = N`, `n > N` (`SAMPLE_LARGER_THAN_INPUT`), `frac = 0`, `frac = 1`, and
     each rounding's ties at one half.
   - **Weights:** one weight, which keeps every row; a zero weight, which gives an empty split;
     weights scaled by a power of two, which give the same bounds; many small weights.
   - **Inputs:** an empty input; one row; duplicate rows, which are sampled independently; rows
     that are all NULL.
   - **Seeds:** 0 and `2**64 - 1`.
   - **Joins:** an outer join's unmatched rows.
5. **Refusals,** each by its full message (T13), every row of decision 9.
   - There is one `SAMPLE_NO_ROW_IDENTITY` test for each node kind that has no identity.
   - A census test fails when a plan tag has neither an identity row nor a refusal.
6. **Plan identity:**
   - **The seed changes the hash.** Two samples that differ only in seed have different
     `structural_hash` values. This is the shape of
     `test_same_name_different_params_do_not_share_a_plan_cache_key`.
   - **Each unseeded draw is new.** Two unseeded `sample` calls, with the entropy replaced by two
     different values, give two plans, and `explain` shows each seed. The splits of one unseeded
     `random_split` share one drawn seed.
   - **The skins agree.** The pandas skin, the polars skin and the Mojo builder give equal bytes for
     the same sample (dataframe_surface.md §11).
   - **The wire round trips.** RAW and OPTIMIZED both round trip, and RAW refuses the three
     expansion fields.
7. **Compatibility (B8).** Slice 2, which adds the new `format_version`, names both tests in its
   pull request. Slices 3, 4 and 6, which each add a field under that version, extend them.
   - **The new release on old data.** The golden corpus of optimized_plan.md §9.4 holds plans that
     earlier releases emitted. Every one still decodes and runs to its recorded output, since none
     uses the new fields.
   - **The previous release on new data.** A sample plan carries the new `format_version`, so a
     reader of the previous version refuses it with `OPTIMIZED_PLAN_VERSION_UNSUPPORTED` (§9.5).
     - The test runs the reader's version check with the previous release's admitted set, held in
       the test.
     - Running the previous release's binary is not done, because T12 forbids fetching it.
   - **The seeded sample plans join the corpus.** That holds their rows in every later release.
8. **The task page.** `//python/docs/tasks:64-sample-random-rows-split-train-test` runs `example.py`
   from the installed wheel and compares its output byte for byte. The output is fixed because
   every sample in it is seeded.

These cases cover each input that decides which rows a sample keeps:

- each size, rounding, weight list and seed range;
- an empty, short or exact input, duplicates and NULLs;
- each relation of decision 2's table;
- each way the work can be split: workers, morsels, row groups and file order.

## Order of work

Each slice is one pull request, and the slices land on `main` in this order. Each slice that changes
behaviour starts with tests that fail on `main` and pass after it. Only slice 9 changes the
catalogue.

1. **Move xxh3 to `hashing`** (`row_format`, `hashing`):
   - A move with no change in behaviour, so that an expression kernel does not depend on the row
     format. Its existing tests move with it and stay green. Built, and the layering confirmed:
     `plan_expr`'s closure does not hold `row_format` (its `BUCK` file refuses it with
     `closure_excludes`), and `hashing` has no dependencies, so slice 2 adds `hashing` to
     `plan_expr` without bringing anything else.
2. **The hash and `EXPR_ROW_SAMPLE`** (`hashing`, `plan_expr`, `plan_proto`, `plan_wire`):
   - A public seeded xxh3 entry, `H`, and the key, in-range and mix ops.
   - The expression kind with its render, its evaluation, and its OPTIMIZED-only wire arm.
   - The new `format_version`.
   - Fails first: the known-answer vectors (nonzero seeds included), the in-range bounds, the
     render-in-hash test, RAW
     refusing the arm, and the two compatibility tests of
     [How is it tested?](#how-is-it-tested) item 7.
   - Built. `EXPR_ROW_SAMPLE` is engine tag 31, `ExprTag` 32 and `WireExpr` field 31, and an
     OPTIMIZED plan that holds it declares `format_version` 2. The RAW plan refuses the arm by
     name. A plan without it keeps `format_version` 1. Nothing produces the expression yet: slice 4
     does.
3. **Row identity at the scans** (`plan_ir`, `parquet_scan`, `op_sources`, `pipeline_exec`,
   `plan_wire`):
   - `ScanData.row_id` for Parquet, CSV, JSON lines and resident tables, and the scan-root rule.
   - Fails first: the ids are equal across worker counts, morsel sizes, row-group layouts, pruned
     row groups, skipped pages, a skipped malformed record and file order.
4. **`PLAN_SAMPLE` and `expand_row_samples`** for chains of scans, filters and projections, with
   `ROWS` and `HASH_RANGE` (`plan_ir`, `optimizer`, `plan_proto`, `plan_wire`, `sdk`, `tests`):
   - The node, its wire arm and its census rows.
   - The Mojo builder's `sample(n=, seed=)` and `random_split(weights, seed=)`.
   - The `sample` row of `tests/surface_capability_matrix.bzl`.
   - Until slice 5, a sample over a join or an aggregate is refused with `SAMPLE_NO_ROW_IDENTITY`.
   - Fails first:
     - the properties on fixed seeds, the splits' partition among them;
     - the same rows on any worker count, end to end through `run_plan`;
     - `SAMPLE_LARGER_THAN_INPUT`;
     - the identity census;
     - the seeded sample plans added to the golden corpus.
5. **Identity through joins, aggregates, distinct, union and Iceberg** (`optimizer`):
   - The remaining rows of decision 2's table.
   - Fails first: a sample of a joined plan and of an aggregated plan, an outer join's unmatched
     rows, and the same rows on any worker count for each.
6. **`FRACTION_EXACT` and the count-relative range** (`plan_ir`, `optimizer`, `lowering`,
   `pipeline_exec`, `plan_wire`, `sdk`):
   - The Mojo builder's `sample(fraction=)`.
   - Fails first:
     - exact counts for pandas' and polars' rounding, including the ties at one half;
     - RAW refuses `count_relative`.
7. **`DataFrame.sample` and `komira.pl` `LazyFrame.sample`** (`python`):
   - Narrows the `sample` refusal row from both `DataFrame` and `Series` to `Series` only, in
     `_refusals.py` and in dataframe_surface_verbs.md.
   - The polars `DataFrame.sample` is not in this slice. It lands with `komira.pl`'s `DataFrame`
     class, which no slice here builds (see [the limits](#what-are-the-limits-and-open-questions)).
   - Adds the verb rows, the §8 ruling, and the pages `python/docs/dataframe/sample.md` and
     `python/docs/pl/frames.md`.
   - Fails first:
     - node-structure tests;
     - bytes equal to the Mojo builder's;
     - the refusals of decision 9 and `SAMPLE_LARGER_THAN_INPUT` at the terminal;
     - the unseeded draw with the entropy replaced;
     - end-to-end tests against the pinned libraries on count and subset.
8. **`random_split` on both frames** (`python`):
   - The verb rows of both skins, marked as following Spark, and the pages
     `python/docs/dataframe/sample.md` and `python/docs/pl/frames.md`.
   - Fails first:
     - node-structure tests, and bytes equal to the Mojo builder's;
     - the splits are disjoint and together hold the input, end to end;
     - the refusals of decision 9;
     - one drawn seed shared by the splits of an unseeded call, with the entropy replaced.
9. **The catalogue task, rank 64** (`python/docs/tasks`, `docs/tasks`):
   - `python/docs/tasks/64-sample-random-rows-split-train-test/` with `example.py`,
     `expected_output.txt` and `page.md`, which links the other two as
     [docs/tasks/README.md](../tasks/README.md) says.
   - The example shows `df.sample(n=, random_state=)`, `lf.sample(fraction=, seed=)` and
     `random_split`, each seeded, and it prints sorted rows.
   - The rank 64 entry of `catalogue.json` becomes `works` and drops its `issues`.
   - Fails first: the `//python/docs/tasks:64-sample-random-rows-split-train-test` target and
     `//python/docs/tasks:pages`.

Dependencies:

- Slice 2 needs slice 1. Slice 3 is independent of both.
- Slice 4 needs slices 2 and 3.
- Slices 5 and 6 need slice 4.
- Slice 7 needs slices 4 and 6.
- Slice 8 needs slice 7.
- Slice 9 needs slices 7 and 8.

## What are the limits and open questions?

- **The sample is only as stable as the files.** Rewriting a file with its rows in another order
  changes the sample, and so does renaming a file below the scan root. Rewriting a file with the
  same rows in the same order and another row-group layout does not.
- **An exact fraction costs a sort of the whole input.** `FRACTION_EXACT` sorts every row by its
  sample key. An exact `n` holds only `n` rows per worker, and a split holds none.
- **A split's sizes are approximate.** `random_split([0.8, 0.2])` over 10 rows can give 7 and 3, as
  Spark's can. A user who needs exact sizes takes `sample(n=)` for one side.
- **The polars `DataFrame.sample` waits for the class.** The owner ruled it, but `komira.pl` has no
  `DataFrame` today, and this document does not design one. When that class is designed, its
  `sample` takes polars' signature and writes `PLAN_SAMPLE`, as `LazyFrame.sample` does.

## Where is the code?

| what | where |
|---|---|
| plan tags, the render that is the cache key | `src/plan_ir/logical_plan.mojo`, `src/plan_ir/plan_display.mojo` |
| TopN and the sort sink | `src/pipeline_exec/sink_sort.mojo`, `src/op_sort/` |
| the optimizer's pass order | `src/optimizer/optimizer_driver.mojo` |
| the Python refusal today | `python/komira/_refusals.py`, [dataframe_surface_verbs.md](dataframe_surface_verbs.md) |
| the hashes and entropy | `src/hashing/` (`fnv1a.mojo`, `row_sample.mojo`, `xxh3.mojo`), `src/crypto/src/crypto/rng.mojo` |
| the SQL refusals, unchanged | `src/sql/sql_parser.mojo` (`_refuse_unsupported_clause`), `src/sql/sql_fn_table.mojo` (`_R_NONDET`) |
| the task framework | [docs/tasks/README.md](../tasks/README.md), `python/docs/tasks/BUCK` |
