# komira_direct: the typed Mojo SDK

Status: design, not built. **EXISTS** names code on `main`. **PROPOSED** is new. **MEASURED** names a
number this document's author produced with the command given. A statement the author deduced rather
than read or measured is marked *(inferred)*. The owner reads this design before any code.

## The answer in short

- A user of `komira_direct` declares each table's schema as a Mojo struct, and writes the
  physical plan (the pipelines, the operator in each and the sink that ends each) with values whose
  types carry that schema. A column is named with its type: `orders.col["amount", Float64]()`.
- The compiler refuses a plan that names a column its schema does not have, gives a column the
  wrong type, filters on something that is not a boolean, sums a string, compares or joins values of
  two types, reads a pipeline of another schema, or declares an output whose fields do not match what
  the plan produces. A standalone probe on the pinned compiler shows each of those refusals (§2);
  the one check it did not try is a schema field whose Mojo type has no Arrow type. The API of §1 is
  the design: the probe compiled its pieces in a smaller spelling, not those programs as written.
- `komira_direct` emits the same physical plan the engine's lowering emits for the same SQL, and
  runs it on the same executor in the user's process. That is why a `komira_direct` program and a
  `komira` program give the same answer: the same sinks and kernels compute both (§4).
- Linking the engine is expensive. One `mojo build` of a program that imports `sdk_exec` took
  **12 min 27 s** of compiling (15 min wall) on a build-farm worker with every library already
  compiled, and the program is
  **19,734,704 bytes** (§5). Every program pays that on every build. A `komira` program does not.
- The public API is `komira_direct`'s own names, `komira_error`'s, and the `arrow` types a result
  hands back. The engine libraries below it are published so that mopm can install them, and their
  names promise nothing. `komira_direct`'s names change additively only (§6).
- No public name takes or returns a pointer. `komira_direct` has no FFI (§7).
- Six slices build it. The first four need nothing published, and the task pages' Mojo direct tab
  comes last (§9).

## The rulings this design starts from

The owner's model of the Mojo SDKs is written in the Mojo SDK design (komira-ai/komira#2496,
`docs/design/mojo_sdk.md` on its branch), and this design takes it as fixed. That design is still
open: its section and slice numbers cited here are those of its branch, and a slice here that needs
one of its slices waits for it to land.

- The untyped Mojo SDK is the package `komira`. It calls the shared library `libkomira` through its
  C interface with a logical plan, as the Python and TypeScript packages do (SQL text is not a surface of
  any of them; it runs in the SQL shell), and it does
  not link the engine. The owner gave the reason: "compiling the engine was so expensive that it
  didn't make sense for the untyped path to do that".
- `komira_direct` is the typed Mojo SDK ("the typed mojo SDK is komira_direct"). It is the one
  surface that links the engine's Mojo libraries, and the one for writing physical plans.
- The two look nothing alike, on purpose. The untyped `komira` is the frame surface the
  other languages have, the polars-like one: a lazy frame that builds a logical plan, with no SQL
  text (the Mojo SDK design's slice 5). `komira_direct` is a completely different, typed surface:
  the user writes the physical plan itself (pipelines, operators, sinks) and has no frame verbs, no
  SQL text and no optimizer. Nothing in this design gives `komira_direct` a polars-shaped name.
- There is no third Mojo SDK.
- Both import `komira_error`, the one package of the errors every Mojo komira package raises, each
  with its stage (`SETUP`, `PARSE`, `BIND`, `OPTIMIZE`, `PHYSICAL_PLAN`, `RUNTIME`).
- The task pages give `komira_direct` its own tab, "Mojo direct", form key `mojo_plan`, tree
  `src/komira_direct/docs/tasks/` ([task_examples_languages.md](task_examples_languages.md),
  sections 7 and 8). The site launches with SQL, Python, TypeScript and Mojo and does not wait for
  that tab: Mojo direct joins once `komira_direct` exists and its examples are written.

This document is the follow-up that design names. Its §5 is the physical-plan builder that
`komira_direct` is, and this design keeps it: the vocabulary (`Engine`, `PhysicalPlan`, `parquet`,
`filter`, `project`, `limit`, `hash_aggregate`, `sort`, `top_n`, `hash_join`, `count_rows`,
`sum_of`), the IR kept behind the builder's words, the invariants lowering keeps and the builder
checks instead, the package boundary (`komira_direct` depends on `komira_error` and the engine,
never on `komira` or the shared library), the engine closure to publish and its order (its slices 6
and 7), the executor's own checks (its slice 8), and the printed result (`format_table`'s text, as
`komira` prints it). Its §6 leaves compile-time schemas to "a later step" that "needs a design of
its own". This design is that step, made the first release, because the owner ruled that
`komira_direct` *is* the typed SDK. What it changes in §5's sketch:
- schemas are Mojo structs, known when the program is compiled, where §5 reads them from the files
  when the plan is submitted;
- a column is `p.col["fare", Float64]()` on a typed pipeline, where §5 writes `col("fare")`, and
  `PipelineId` becomes `Pipeline[S]`, which carries its schema;
- every aggregate, projection and join names its output struct (`hash_aggregate[Totals]`);
- a sink's output is read through the handle the sink returns (§1, "Handles"), where §5 writes
  `output_of(p)`.

Where the two documents differ on `komira_direct`, this one is its design.

## Words this document uses

- **schema struct**: a Mojo struct whose fields are a table's columns, in order, each with its
  Mojo type. `Optional[T]` marks a column that may hold NULL.
- **pipeline**: a run of operators over morsels of rows that ends in one **sink**, the step that
  gathers its rows (aggregate, sort, collect, hash build). The engine's word is *segment*.
- **physical plan**: the pipelines, their operators and sinks, and the edges between them, as the
  executor runs them (`physical_plan`, IR version 26).
- **lowering**: the engine step that turns a logical plan, the output of SQL's binder, into a
  physical plan (`lowering.lower`).
- **typed value**: a `komira_direct` value whose Mojo type names a schema struct or a column type, so
  the compiler can check where it is used: `Pipeline[Orders]`, `Expr[Orders, Float64]`.
- **compile refusal**: a `comptime assert` in `komira_direct` that stops the user's build with a
  message naming the fault.
- **submit check**: a check `Engine.run` makes before any pipeline runs.
- **closure**: every library a library needs, directly or through the libraries it needs.
- **the probe**: the standalone Mojo program of §2, built on the build farm for this design and not
  committed.

## 1. What a user writes

Three catalogue tasks, each the first SQL query of the task's Python example
(`python/docs/tasks/<rank>-<slug>/example.py`, **EXISTS**), written as a typed physical plan. Each
program writes its own input first, as every task example does, and prints its result with
`print(result)`, whose text is `format_table`'s (§4). **PROPOSED**, all of it.

### Rank 4, "How do I group by a column and sum another column?"

The SQL is `SELECT region, sum(amount) AS total FROM orders GROUP BY region ORDER BY region`.

```mojo
from komira_direct import Engine, PhysicalPlan, asc, csv, keys, aggs, sum_of


@fieldwise_init
struct Orders(Copyable, Movable):
    var order_id: Int64
    var region: String
    var amount: Float64


@fieldwise_init
struct Totals(Copyable, Movable):
    var region: String
    var total: Float64


def main() raises:
    with open("orders.csv", "w") as f:
        f.write("order_id,region,amount\n1,east,120.5\n2,west,80.0\n")
        f.write("3,east,45.25\n4,north,200.0\n5,west,150.5\n")

    var plan = PhysicalPlan()
    # Pipeline 0: scan the file and end in a hash aggregate on region.
    var orders = plan.scan(csv[Orders]("orders.csv"))
    var totals = plan.hash_aggregate[Totals](
        orders,
        keys(orders.col["region", String]()),
        aggs(sum_of(orders.col["amount", Float64]())),
    )
    # Pipeline 1: read the aggregate's output and end in a sort on region.
    var by_region = plan.sort(totals, asc(totals.col["region", String]()))
    var result = Engine().run(plan^, by_region)
    print(result)
```

It prints *(inferred, from `format_table`'s code in `src/sdk/table_display.mojo`; nothing ran it)*:

```text
+--------+--------+
| region | total  |
| str    | f64    |
+--------+--------+
| east   | 165.75 |
| north  |  200.0 |
| west   |  230.5 |
+--------+--------+
3 rows
```

What the types say:
- `plan.scan(csv[Orders](path))` is a `Pipeline[Orders]`. The CSV file is read with exactly the
  struct's column names and types, in order. No type is inferred from the file.
- `Totals` is the aggregate's output. Its fields are the keys and then the aggregates, in order. The
  field names name the output columns, so `total` is the alias SQL's `AS total` gives. The compiler
  checks that `Totals.region` has the key's type and `Totals.total` the sum's type.
- `hash_aggregate[Totals]` returns a `Pipeline[Totals]`, so the sort can name only `Totals`'s
  columns.
- The sort is a second pipeline, because the aggregate is a sink: it must see every row before it
  emits one. The plan says so by its shape, as a physical plan does.

### Rank 10, "How do I join two tables on a key?"

The SQL is `SELECT o.order_id AS order_id, c.name AS name, o.amount AS amount FROM orders AS o JOIN
customers AS c ON o.customer_id = c.customer_id ORDER BY order_id`.

```mojo
from komira_direct import Engine, PhysicalPlan, asc, csv


@fieldwise_init
struct Customers(Copyable, Movable):
    var customer_id: Int64
    var name: String
    var city: String


@fieldwise_init
struct Orders(Copyable, Movable):
    var order_id: Int64
    var customer_id: Int64
    var amount: Int64
    var city: String


@fieldwise_init
struct Named(Copyable, Movable):
    var order_id: Int64
    var name: String
    var amount: Int64


def main() raises:
    with open("customers.csv", "w") as f:
        f.write("customer_id,name,city\n1,Ana,Oslo\n2,Bo,Lima\n3,Cy,Rome\n")
    with open("orders.csv", "w") as f:
        f.write("order_id,customer_id,amount,city\n10,1,120,Oslo\n11,2,80,Bergen\n")
        f.write("12,1,45,Oslo\n13,4,200,Rome\n")

    var plan = PhysicalPlan()
    # Pipeline 0 builds the hash table from customers.
    var customers = plan.scan(csv[Customers]("customers.csv"))
    # Pipeline 1 scans orders and probes it; it waits for pipeline 0.
    var orders = plan.scan(csv[Orders]("orders.csv"))
    var named = plan.hash_join[Named](
        probe=orders,
        build=customers,
        on=(orders.col["customer_id", Int64](), customers.col["customer_id", Int64]()),
    )
    var by_order = plan.sort(named, asc(named.col["order_id", Int64]()))
    print(Engine().run(plan^, by_order))
```

What the types say:
- The two keys must have one type. `orders.col["customer_id", Int64]()` against
  `customers.col["name", String]()` does not compile.
- `Named` is the join's output: each field is taken by name from the probe side or the build side,
  and must have that column's type there, or the program does not compile. A name both sides have
  (`city` here) is the probe side's column; the build side's copy is `city_right`. That is the name
  the engine's join already gives it (`lowering.cut_join.probe_output_names`, **EXISTS**), so a
  program can keep both cities and the emitted plan is the one lowering emits. `Named`'s field order
  is the output's column order.
- Which side builds is the user's choice, written as `build=`. That is what a physical plan offers
  and SQL does not.

The task's second query is a LEFT JOIN. Under the same API, a build-side field of the output must
be `Optional[T]`, since an unmatched probe row has no build row (`name: Optional[String]`), and a
non-`Optional` build-side field is a compile refusal. That arrives with slice 4 (§9).

### Rank 2, "How do I select columns and filter rows?"

The SQL is `SELECT order_id, customer, amount FROM orders WHERE amount > 100 ORDER BY order_id`.

```mojo
from komira_direct import Engine, PhysicalPlan, asc, csv, columns


@fieldwise_init
struct Orders(Copyable, Movable):
    var order_id: Int64
    var customer: String
    var region: String
    var amount: Int64


@fieldwise_init
struct Big(Copyable, Movable):
    var order_id: Int64
    var customer: String
    var amount: Int64


def main() raises:
    with open("orders.csv", "w") as f:
        f.write("order_id,customer,region,amount\n1,Ana,east,120\n2,Bo,west,80\n")
        f.write("3,Ana,east,45\n4,Cy,north,200\n5,Bo,west,150\n")

    var plan = PhysicalPlan()
    var orders = plan.scan(csv[Orders]("orders.csv"))
    plan.filter(orders, orders.col["amount", Int64]() > 100)
    var big = plan.project[Big](orders, columns)
    var by_order = plan.sort(big, asc(big.col["order_id", Int64]()))
    print(Engine().run(plan^, by_order))
```

- `plan.filter(p, e)` needs an `Expr[Orders, Bool]`. `orders.col["amount", Int64]() > 100` is one:
  comparing an `Int64` column with an `Int64` literal.
- `plan.project[Big](orders, columns)` keeps the columns named by `Big`'s fields, each checked
  against `Orders` by name and type. `columns` says "by name"; a projection that computes columns
  takes one expression per field instead (`plan.project[Out](p, exprs(...))`), each checked against
  its field's type.
- `filter` and `project` add an operator to the pipeline `orders` and end nothing. `project`
  returns a `Pipeline[Big]` for the same pipeline, with the narrower schema, so the operators after
  it see only `Big`'s columns, and it retires the handle `orders` (below).

### The names, and what each emits

| name (**PROPOSED**) | what it is | the engine's plan it emits (**EXISTS** below it) |
|---|---|---|
| `Engine(threads: Optional[Int] = None, memory_limit: Optional[Int] = None) raises` | one engine in the user's process; `Movable`, not `Copyable` | `sdk_exec.EngineContext(EngineOptions(worker_count, memory_budget_bytes))` |
| `PhysicalPlan()` | the plan being written; `Movable` | a list of `SegmentDescPod` and a `ParamTable`, kept private |
| `csv[S](path)`, `parquet[S](path)` | a source whose rows have schema `S` | `SourceSpecPod.csv(CsvSourceSpec(path, UInt8(ord(",")), True, 0, names_of[S], types_of[S]))`; `SourceSpecPod.parquet(path, names_of[S], None, True)` |
| `plan.scan(source) -> Pipeline[S]` | opens a pipeline | a new `SegmentDescPod` with that source, its id its position |
| `p.col[name, T]() -> Expr[S, T]` | a column of `p`'s schema with its type | `Expr.col_ref(name)` |
| comparisons, `+ - * /`, `&`, `\|`, `~`, `is_null()` on `Expr[S, T]` | typed expressions: a comparison is `Expr[S, Bool]`; arithmetic keeps `T`; `&`, `\|` and `~` need `Bool` | `Expr.binary(BIN_GT, ...)` and the rest |
| `plan.filter(p, e: Expr[S, Bool])` | keeps the rows where `e` is true | `MorselOp.filter(e)` appended to `p`'s pipeline |
| `plan.project[Out](p, columns)` or `(p, exprs(...))` | narrows or computes columns; returns `Pipeline[Out]` | `MorselOp.project(exprs, names_of[Out])` |
| `plan.limit(p, n)` | the first `n` rows of its input | `MorselOp.limit(n)` |
| `plan.hash_aggregate[Out](p, keys(...), aggs(...)) -> Pipeline[Out]` | ends `p` in a grouped aggregate; with `keys()` empty, one row | sink `SINK_AGG` with `AggSinkData(keys, aggs, schema_of[Out])` in `params.agg`, the key type tag and orientation as lowering chooses them (§3) |
| `count_rows()`, `count(e)`, `sum_of(e)`, `min_of(e)`, `max_of(e)`, `mean_of(e)` | aggregates; `sum_of` and `mean_of` need a number | `AggExpr(AGG_COUNT, None, ...)`, `AggExpr(AGG_SUM, e, ...)` and the rest |
| `plan.hash_join[Out](probe=, build=, on=(k1, k2)) -> Pipeline[Out]` | ends `build` in a hash table and probes it from `probe`'s pipeline | `build` ends in `SINK_HASH_BUILD`; `MorselOp.join_probe(build_id, [k1], [k2], JOIN_INNER)` on `probe`, with the build pipeline in its `deps` on edge `EDGE_E3_PUBLISH_WAIT`; then a projection to `Out` |
| `plan.sort(p, asc(e), desc(e), ...) -> Pipeline[S]` | ends `p`'s pipeline in a sort | `SINK_SORT` with `SortSinkData` in `params.sort` |
| `plan.top_n(p, n, asc(e), ...)` | the first `n` rows in that order | `SINK_TOPN` with `TopNSinkData` |
| `engine.run(plan^, result: Pipeline[S]) raises -> Result` | runs the plan as written and returns the rows of `result` | the submit checks (§2), then `run_lowered_plan_with(ctx, LoweredPlan(segments, params, result_id), LocalOnlyScanFs())` |
| `Result` | the answer: `num_rows()`, `schema()`, `batch()` (a `ref [self] RecordBatch`), `Writable` | the result `RecordBatch`, formatted once by `format_table` when it is built |

**Handles.** A `Pipeline[S]` is a handle: rows of schema `S` at one point of the plan.
- A call that adds an operator and keeps the schema (`filter`, `limit`) keeps the handle.
- A call that changes the schema (`project`, the probe side of `hash_join`) or ends a pipeline
  (`hash_aggregate`, `sort`, `top_n`, the build side of `hash_join`) retires each handle it took and
  returns a new one.
- A handle returned by a call that ends a pipeline stands for that sink's output. The first call
  that adds to it opens a new pipeline reading the sink (`SourceSpecPod.from_sink_output`, with the
  sink's pipeline in `deps` on edge `EDGE_E3_PUBLISH_WAIT`). Given to `run` with nothing added, it
  makes the sink's own pipeline the result. So rank 4 has two pipelines: the scan ending in the
  aggregate, and the one reading the aggregate and ending in the sort.
- A call given a retired handle raises at once, `PHYSICAL_PLAN_HANDLE_RETIRED`, naming the handle's
  pipeline and the call that retired it. This is a run-time check, raised while the plan is written.
  The compiler cannot make it: a handle is a copyable id so that one call can name it twice
  (`plan.filter(orders, orders.col["amount", Int64]() > 100)`), which a move-only handle would forbid.

`keys(...)`, `aggs(...)`, `exprs(...)` and `asc`/`desc` take any number of typed values. Whether
they are one variadic type pack or overloads by arity (as `plan_expr.typed_schema.schema_of` has
for 1 to 16 columns, **EXISTS**) is slice 2's choice; the probe compiled the one-key, one-aggregate
form only.

## 2. What the compiler checks

### The probe

Before writing this design, its author built a standalone Mojo program on the build farm against the
pinned compiler (Mojo 1.1.0, `tools/build/platforms/table.bzl`), as the repository asks of any claim
about the compiler (AGENTS.md M13). It uses no komira code: a toy `Plan`, `Pipeline[S]`,
`Expr[S, T]`, `Agg[S, T]`, `sum_of`, `filter`, `group_by[Out]` and `inner_join[Out]`, each
checking its arguments with `reflect[S]` and `comptime assert`. Then one copy of the program per
fault, each changing one line, built to see the compiler refuse it. **MEASURED**: the commands were
`./buck2 build //<probe dir>:<case>` for each case, with the probe's directory left uncommitted.

The mechanism, all of it Mojo that **EXISTS** in the tree already:
- **Field names and types of a struct at compile time**: `reflect[S]`, with `field_count()`,
  `field_names()` and `field_types()`. `src/sdk/auto_schema.mojo` (`derive_schema[T]`) and
  `src/kernels/comptime_field_validation.mojo` use it.
- **A refusal with a message**: `comptime assert cond, "message"`, used across `src/` (for example
  `arrow.batch_view.scalar_arrow_type`, which refuses an unhandled `DType` at compile time).
- **Type equality at compile time**: `T == Float64` inside a `comptime` condition, as
  `auto_schema.mojo`'s `_dtype_tag_for` does.
- **A struct parametrised by types**: `Pipeline[S: AnyType]`, `Expr[S: AnyType, T: AnyType]`, so
  that an `Expr[Orders, Float64]` is a different type from an `Expr[Orders, Bool]` or an
  `Expr[Customers, Float64]`, and a mismatch is an ordinary type error.

### The checks

| fault in the user's plan | how the compiler sees it | the probe |
|---|---|---|
| a column name the schema does not have (`orders.col["amont", Float64]()`) | `comptime assert` over `reflect[S].field_names()` | refused: `constraint failed: komira_direct: the schema has no column of this name` |
| a column given the wrong type (`orders.col["amount", Int64]()` when `amount` is `Float64`) | `comptime assert` that the field of that name has type `T` | refused: `constraint failed: komira_direct: the column does not have this type` |
| a filter on a non-boolean (`plan.filter(orders, orders.col["amount", Float64]())`) | `filter` takes `Expr[S, Bool]`: a type error | refused: `invalid call to 'filter': value passed to 'pred' cannot be converted from 'Expr[Orders, Float64]' to 'Expr[Orders, Bool]'` |
| a comparison of two types (`String` column `>` a `Float64`) | `__gt__` takes the same `T`: a type error | refused: `invalid call to '__gt__': value passed to 'rhs' cannot be converted from 'Expr[Orders, Float64]' to 'Expr[Orders, String]'` |
| a literal of another type (`orders.col["region", String]() > 10.0`) | the literal overload takes `T` | refused: `no matching method in call to '__gt__'` |
| a sum or mean over a non-number (`sum_of(orders.col["region", String]())`) | `comptime assert` that `T` is numeric | refused: `constraint failed: komira_direct: sum_of needs a numeric column` |
| join keys of two types | `hash_join` takes `Expr[P, K]` and `Expr[B, K]` with one `K`: a type error | refused (the probe's join is named `inner_join`): `invalid call to 'inner_join': value passed to 'build_key' cannot be converted from 'Expr[Customers, String]' to 'Expr[Customers, Int64]'` |
| an aggregate output field of the wrong type (`Totals.total: Int64` for a `Float64` sum) | `comptime assert` field by field over `reflect[Out]` | refused: `constraint failed: komira_direct: output field 1 does not have the aggregate's type` |
| a join output field in neither input, or of another type there | `comptime assert` over both inputs' fields | refused: `constraint failed: komira_direct: an output field is in neither input with that type` |
| an expression of one pipeline used on another (`plan.filter(customers, orders.col[...]...)`) | `filter` takes `Pipeline[S]` and `Expr[S, Bool]` with one `S`: a type error | refused: `invalid call to 'filter': value passed to 'pred' cannot be converted from 'Expr[Orders, Bool]' to 'Expr[Customers, Bool]'` |
| a column of a schema struct whose Mojo type has no Arrow type (say a `List[Int]` field) | `comptime assert` in `types_of[S]`, which maps each field type | not probed; `scalar_arrow_type` is the precedent |

One spelling the probe tried did not work, and the design does not use it. Inferring a column's
type from its name alone, `orders.col["amount"]()` returning `Expr[Orders, Float64]`, needs the
return type to be computed from the name. Three spellings of that (a parametric `comptime` alias
indexing `field_types()` by a computed index, the same through an `Int(...)` conversion, and a
struct holding the index and the type as `comptime` members) all left the type unreduced, for
example `Expr[Orders, _Field[Orders, "amount"].T]`, which the compiler did not accept as
`Expr[Orders, Float64]` (**MEASURED**, the probe's builds). So the user writes the type,
`col["amount", Float64]`, and the compiler checks it. That also puts each column's type in the
program's text, where a reader sees it.

The probe's code and output are in [The probe's record](#the-probes-record).

### What stays a run-time check, and when it runs

The compiler knows the plan and the schema structs. It does not know the files. So these are
**submit checks**, made by `Engine.run` before any pipeline runs, each a `komira_error.KomiraError`
at stage `PHYSICAL_PLAN` naming the file, the column and both types:

| check | code (**PROPOSED**) |
|---|---|
| a Parquet file's footer schema has each field of `S` by name, with that Arrow type (`parquet_footers.ParquetFooters.footer_schema`, **EXISTS**) | `PHYSICAL_PLAN_SCHEMA_MISMATCH` |
| a CSV file's header names `S`'s fields in order. The reader refuses that today with `CSV_SOURCE_SCHEMA_MISMATCH` (`pipeline_exec/source_csv.mojo`, **EXISTS**) | that code, at stage `RUNTIME`, because the CSV reader finds it while reading |
| the sink of each pipeline is one the executor serves (the capability table, `physical_plan.sink_capability`, which `check_plan` runs on every segment since the Mojo SDK design's slice 8) | `PHYSICAL_PLAN_SINK_UNSERVED` |
| the result pipeline is the plan's one root | `PHYSICAL_PLAN_RESULT_NOT_ROOT` |
| a schema field of type `Int128` reads a Parquet `DECIMAL(38, 0)` column; a decimal column with another precision or a scale has no field type in this design, and reading one is refused by name | `PHYSICAL_PLAN_SCHEMA_MISMATCH` |

A few things are values, not types, and only running sees them: a NULL in a column the struct
declares without `Optional` (refused at the scan with `PHYSICAL_PLAN_NULL_IN_REQUIRED_COLUMN`, stage
`RUNTIME`, naming the column and the file), an integer overflow, a memory budget exceeded. Those are
`RUNTIME`, with the executor's own codes, the same codes a `komira` query gives.

What can no longer go wrong, because the builder writes it and the user cannot: sink parameter
indices, edge tags, the IR version, the key type tag, `spec_is_total`, and the order key that makes
a float sum independent of the worker count. The Mojo SDK design's §5 lists each invariant lowering
keeps and that a hand-built plan could break. Each row there is now either a compile refusal above,
a submit check above, or written by the builder.

## 3. How a typed plan becomes the engine's plan

`komira_direct` does not run a typed operator. It emits the same `SegmentDescPod`s, `MorselOp`s and
sink data that `lowering.lower` emits for the same query, and calls the same entry point,
`sdk_exec.run_lowered_plan_with` (**EXISTS**). The typed values hold the engine's own run-time
values privately: an `Expr[S, T]` holds a `plan_expr.Expr`, a `Pipeline[S]` holds a pipeline id.

For rank 4 the plan it emits is two pipelines *(inferred, by reading `lowering/cut_aggregate.mojo`,
`cut_sort.mojo` and `cut_scan.mojo` for the same SQL)*:

| pipeline | source | operators | sink |
|---|---|---|---|
| 0 | `SOURCE_CSV`, `CsvSourceSpec("orders.csv", UInt8(ord(",")), True, 0, ["order_id", "region", "amount"], [INT64, STRING, FLOAT64])` | none | `SINK_AGG`, key type `KEY_DTYPE_STRING`, `SINK_ORIENT_COLUMNAR`, order key `ORDER_ROW_RANGE` (a float sum), `AggSinkData([col_ref("region")], [sum(col_ref("amount")) AS total], {region: STRING, total: FLOAT64})` |
| 1 | `SOURCE_SINK_OUTPUT` of 0, edge `EDGE_E3_PUBLISH_WAIT` | none | `SINK_SORT`, `SortSinkData([col_ref("region")], ascending)`; the result |

The choices that follow from the user's plan are made the way lowering makes them, by calling the
same functions where they are public and by moving them where they are not (slice 2):
- the key type tag and the orientation of `SINK_AGG` (`lowering/cut_aggregate.mojo`, `_agg_triple`);
  `komira_direct` reads no Parquet dictionary facts, so it never picks `SINK_ORIENT_DICT_ENCODED`,
  which lowering picks only from footer facts. Both orientations give the same rows;
- `ORDER_ROW_RANGE` when a sum or mean is over a float (`_order_key_kind`);
- each pipeline's morsel size, from the host's profile (`host_profile.record_segment_morsel_rows`,
  **EXISTS**), so a float sum folds in the same grains as the SQL plan's;
- a join's column names: the probe side's, then the build side's, a build-side name the probe side
  also has suffixed `_right` (`cut_join.probe_output_names`); the projection to `Out` then puts the
  columns in `Out`'s order;
- an aggregate's declared output types, which the executor checks (`check_declared_type` in
  `pipeline_exec/agg_output.mojo`, **EXISTS**).

**Why not the typed operator tables.** The tree has operator tables typed at compile time over keys
and aggregates (`op_agg_stage.HashAggTable[KB, *Aggs]`, `op_sort.Stage_Sort`, `op_join_stage`'s
`JoinBuildTable`, **EXISTS**, tested, with no caller outside their tests). lowering_and_pipeline.md
§4.1 calls them "the right shape for a program written against the typed SDK". `komira_direct` does
not use them in this design, for three reasons:
- they are different kernels from the ones SQL runs, so a `komira_direct` answer could differ from
  a `komira` answer for the same task, which the task pages must not show;
- each program would instantiate its own tables, which adds to the compile time of §5;
- nothing in the tree runs a plan through them (`expr/stage_program.mojo` says its consumer "is not
  in komira").

The typing is in the front end: it decides what compiles. The engine underneath is the one every
SDK uses. A later design may specialise operators for a typed plan if a measurement shows a gain
worth a second set of kernels; it would then need the same cross-check test as §4.

**The interim IR.** lowering_and_pipeline.md §2.2 says no consumer of the interim physical IR exists
outside `pipeline_exec` until the self-contained IR lands. `komira_direct` is a second producer of
it, in the same process and the same build, and nothing serialises its plans. The Mojo SDK design
reads that condition as allowing this, and so does this design. The IR stays behind
`komira_direct`'s names: when one of the six changes listed there lands (inline sink parameters, no
`spec_is_total`, ...), the pull request that lands it updates `komira_direct`'s emitter and its
welded tests, and no user program changes.

## 4. The same answer as `komira`

A task page shows the Mojo tab (`komira`) and the Mojo direct tab (`komira_direct`) for the same
task. Both must print the same rows. Four things make that hold:

1. **One executor.** A `komira` query runs in `libkomira`: optimize, lower, then
   `run_lowered_plan_with`. A `komira_direct` plan runs `run_lowered_plan_with` in the user's
   process. Both are the engine at one commit, because every package of a release is built at one
   commit and pinned in lockstep (`packaging/conda/README.md`: dependencies at "the same version and
   the same build string"; [docs/releases.md](../releases.md)).
2. **The same plan shape.** `komira_direct` emits what lowering emits for the task's SQL (§3), with
   the same sink, key tag, order key and morsel size, so the same kernels fold the same rows in the
   same grains. A float sum gives the same bits.
3. **The same row order, written by the user.** A plan with no sort at its root promises no row
   order (query_semantics.md §4.8), in SQL and here alike. Every catalogue task's SQL ends in
   `ORDER BY`, so its typed plan ends in `plan.sort` on the same keys, which lowers to the same
   stable `SINK_SORT`.
4. **The same types.** `komira_direct`'s result types are SQL's for the same operation. One case
   needs care: a SQL `sum()` of an integer column returns `DECIMAL(38, 0)`
   (python/docs/tasks/4-group-by-column-and-sum/page.md, Notes). So `sum_of` over an `Int64` or
   `Int32` column is an `Expr` of type `Int128`, and an output field for it must be `Int128`,
   declared as `DECIMAL(38, 0)` to the executor, as `derive_schema` already maps `Int128`
   (`src/sdk/auto_schema.mojo`). `format_table` has no `DECIMAL128` cell today: `_cell_value` in
   `src/sdk/table_display.mojo` reads INT64, INT32, FLOAT64, FLOAT32 and strings. Slice 2 gives it
   one, with a test; then the printed table shows the same type and value as `komira`'s, which
   prints through the same function *(inferred until then)*. `count_rows()` and `count(e)` are
   `Int64`; `mean_of` is `Float64`, as SQL's `avg` (lowering_and_pipeline.md §4.3).

Three checks hold it, each in the pull request check:
- **The cross-check test** (welded into `komira_direct`, slice 2). For each typed plan of the
  README and of the task tree, a test runs the task's SQL text through `run_sql` of `sql_run`
  (**EXISTS**, `src/sql_shell/sql_run`; `sdk_exec.run_sql` was removed in ABI 2.0) on one `EngineContext`, takes the one batch of the `SqlOutcome` it returns (a refusal
  fails the test, naming its code), runs the typed plan on another, and asserts the two
  `RecordBatch`es are equal: the schema field by field, then every cell. It calls the engine
  in-process, not through the shared library, because `komira_direct` must not depend on `komira`.
  The shared library runs the same engine code at the same commit, through `sdk_exec`'s plan door
  (`komira_plan_stream`); it has no SQL call since ABI 2.0.
- **The two trees' outputs are one text.** For a task shown in both Mojo forms, the
  `expected_output.txt` of `src/komira/docs/tasks/<task>/` and of
  `src/komira_direct/docs/tasks/<task>/` are byte for byte equal. This is a new rule of the task
  checker (slice 6), `refuses_mojo_output_that_differs`, after the SQL form's
  `refuses_sql_output_that_differs` (task_examples_languages.md, **PROPOSED** there). Its negative
  case is a task whose Mojo direct output differs from its Mojo output by one cell.
- **Each tree's own run.** Each form's runner compares what the example prints with its own
  `expected_output.txt`, byte for byte (task_examples_languages.md, "One expected output per form").

The catalogue records Mojo direct for no task until the tree lands (slice 6), as
task_examples_languages.md has it. From then on a task is shown in Mojo direct only when
`komira_direct` can write its plan: its record is `not-shown` with a reason until then, and a task
the physical plan cannot express (a write to a database, rank 22) is `no-tab`. Neither holds the
site's launch back.

## 5. What it costs to link the engine

### How a Mojo program is built

- A `.mojoc` holds no machine code ([native_packaging.md](native_packaging.md);
  [tools/build/mojo/README.md](../../tools/build/mojo/README.md)). A program's one `mojo build`
  generates the machine code of every library of its closure, the engine included, into one
  executable.
- Nothing caches that code between two programs, or between two builds of one program whose source
  changed. In the repository's build each compile runs with its own cache directories under the
  action (`tools/build/mojo/tools/mojo_compile.zig`); Buck's action cache skips a build only when no
  input changed. A user's `mopm build` is a plain `mojo build` over the installed `.mojoc` files
  *(inferred: no mopm document in this repository says it caches generated code)*.
- So the cost below is paid by every `komira_direct` program, on every build after an edit.

### Measured

**MEASURED** on the build farm's Linux x86_64 workers, at `-O3` (the `mojo_binary` default) and
`--target-cpu` x86-64-v3. The engine program is `//src/sdk_exec:copy_runner`, at the measured
commit the one program in `sdk_exec`; it imports `sdk_exec`, whose closure is what `komira_direct`
links. Both programs of the table have since moved with the SQL-driven tests to `src/sql_shell`
(`//src/sql_shell:copy_runner`, and `//src/sql_shell:komira_bench_runner_main`, which now also runs
stored plans); the figures are those of the targets as named, at the measured commit.

| program | libraries reached, at the measured commit (`./buck2 uquery "kind(mojo_library, deps(<target>))"`; the count includes the test helpers a library's tests name) | one `mojo build` | executable |
|---|---|---|---|
| `//tools/build/examples:hello` | none | not measured (it came from the cache) | 6,056 bytes |
| the probe of §2 (std only) | none | 20.1 s of execution | 42,856 bytes |
| `//src/sdk_exec:copy_runner` | 83 libraries | **12 min 26.7 s of execution, 14 min 59.7 s wall** | **19,734,704 bytes** (text 19,713,967) |
| `//src/bench_runner:komira_bench_runner_main` | 87 libraries | not measured | 23,015,472 bytes |

How the build time was measured: a comment appended to `src/sdk_exec/copy_runner/main.mojo` (and
then removed) changed the one input of the program's `mojo build` action, so the farm ran only that
action, with every library's `.mojoc` from the cache:
`./buck2 build //src/sdk_exec:copy_runner` printed `Commands: 1 (cached: 0, remote: 1, local: 0)`,
`./buck2 log what-ran --format json` gave the action's duration, `14:59.7s`, and the action's
event in `./buck2 log show` gave `execution_time_us` 746,673,000 and `wall_time_us` 899,714,147 (the
rest is the worker fetching the inputs and storing the output; the queue time recorded was 0). The
probe's time is the same field of its own build, whose wall time was mostly farm queueing. One run
on one worker: a second run on another worker may differ, and the worker's core count is not recorded.
Sizes are `ls -lL` and `size` of the built file. The executable has no symbol table (`strip` does
not change its size) and needs the Mojo runtime libraries beside it (`libKGENCompilerRTShared.so`
and two more, about 24 MB with the C++ runtime, tools/build/mojo/README.md), which every Mojo
program needs, `hello` included.

What `komira_direct` adds to that closure is small: `komira_error` and its own sources. So a
`komira_direct` program costs about what `copy_runner` costs *(inferred: `copy_runner` may use less
of the engine than a plan builder does, so the compiler may drop more of it; one run on one worker
is one sample)*. Slice 2's README example is measured the same way, and its numbers go into the
package's README.

### What it costs the pull request check

- The check already builds programs of this size whenever a change reaches the engine:
  `copy_runner`, and each welded test of `sdk_exec` (the `test_srcs` of `src/sdk_exec/BUCK`): each
  file in `test_srcs` is built against the package as a program of its own
  ([tools/build/mojo/README.md](../../tools/build/mojo/README.md)), so over the same closure. A
  test program is built at `-O1`, not the `-O3` of the measurement above, so its time differs; it is
  not measured here. They run as remote actions in parallel, and come from the cache when nothing
  in their closure changed.
- `komira_direct` adds programs of the same kind: its welded test programs, its README examples
  and, from slice 6, one program per task its tree shows. Each is one engine-sized `mojo build` for
  a change that reaches the engine, and none for a change that does not. They are the build and
  unit tests of one package, which is what B9 allows a pull request to run; none is a release step,
  a new job or a slow test.
- Their number is kept small by design: the welded tests are grouped into a few test files, and
  one program runs the cross-check of every task (§4). The README examples are each a program,
  because the welded README gate builds each `mojo` fence of the README.
- The compile-refusal fixtures stop the compiler before it generates any code. The probe's
  refusals took 1 to 10 s of execution each, std only (**MEASURED**, the same field as above). With
  `komira_direct` imported the compiler first reads the closure's `.mojoc` files *(inferred: still
  far below a full build; slice 1 measures it)*.

### What it means for a user, said plainly

- A first build of a `komira_direct` program takes on the order of a quarter of an hour (12 to
  15 minutes measured), and so does every build after an edit to it. A `komira` program compiles
  `komira` and the few small libraries it imports, and runs the engine compiled once by the
  release.
- The program is about 20 MB, beside the Mojo runtime.
- So `komira_direct` is for a program whose plan is worth that: a fixed pipeline run many times, a
  plan SQL cannot say, or a choice the optimizer would not make. The README says that in its first
  paragraph, with these numbers, and points to `komira` for everything else.

### What would make it cheaper, and why this design does not do it

- **A lower optimisation level** for the engine's code in a user's build is not offered by
  `mojo build` per library *(inferred)*; one level applies to the whole program.
- **The engine in a shared library**, with only the typed front end compiled into the user's
  program, would need the physical plan to cross into the library: a wire form of the physical IR.
  That is the self-contained IR of lowering_and_pipeline.md §2.2, not built, and it would make
  `komira_direct` another client of `libkomira`, which is not the owner's model ("the one surface
  that links the engine").
- **A narrower closure.** The executor alone (`pipeline_exec`) has a smaller closure than
  `sdk_exec` (compare `./buck2 uquery "kind(mojo_library, deps(//src/pipeline_exec:pipeline_exec))"`
  with the same query over `//src/sdk_exec:sdk_exec`). `komira_direct` needs `sdk_exec` for
  `EngineContext` and `run_lowered_plan_with`, which bring the footer cache with
  them (ABI 2.0 removed the SQL catalog from the context). An execution context outside `sdk_exec` is a refactor of its own, after this design; slice 2
  measures how much of the build time the difference accounts for, before anyone proposes it.

## 6. Which engine libraries become public API, and what that promises

### What a user's program names

| package | names the user writes | public API of `komira_direct`? |
|---|---|---|
| `komira_direct` (**PROPOSED**) | `Engine`, `PhysicalPlan`, `Pipeline`, `Expr`, `Agg`, `Result`, the sources, operators, aggregates and sort keys of §1 | yes: every name bound in its `__init__.mojo` |
| `komira_error` (**PROPOSED** in the Mojo SDK design) | `KomiraError`, `Stage` | yes, shared with `komira` |
| `arrow` (**EXISTS**) | `RecordBatch`, `Schema`, `Field`, `ArrowType`, through `Result.batch()` and `Result.schema()` | yes, those four: a user who reads a result's cells uses them |
| `physical_plan`, `plan_expr`, `plan_ir`, `lowering`, `pipeline_exec`, `sdk_exec`, and the rest of the closure | none: `komira_direct` holds their values privately and never returns one | no |

So the engine libraries that become public API are one: `arrow`, for its result types. The rest are
published only because mopm installs a package's closure, and a user who imports one of them directly
gets no promise.

### What the repository promises today

- **No version promise exists.** "a version of komira is a commit, and the packages above carry
  `0.1.<n>`" ([docs/releases.md](../releases.md)). Every push to main publishes every package at one
  new `0.1.<n>`, and a dependency range `0.1` admits every one of them.
- **Packages move in lockstep.** Each package depends on its dependencies at the same version and
  build string (`packaging/conda/README.md`), so a user's `komira_direct` and the engine under it are
  always one commit. A program never meets an engine from another commit, which matters because the
  physical IR refuses any other version (`assert_physical_plan_ir_version_compatible`, **EXISTS**:
  two builds of different revisions exchanging native values "were measured to produce tcmalloc
  corruption" according to `src/physical_plan/physical_plan.mojo`).
- **No check compares a package's names between releases.** The README API coverage census
  ([readme_api_coverage.md](../readme_api_coverage.md)) counts how many of a package's
  `__init__.mojo` names its README uses; it does not refuse a removed name. `arrow`'s
  `__init__.mojo` binds no names, so the census counts none of its API.
- B8 holds formats, not Mojo names.

### What this design promises, and how it is held

- **`komira_direct`'s names change additively.** A program that compiles against one release
  compiles against the next: a new name, a new overload, a new optional argument with a default may
  be added; a name, a parameter or a field is never removed, renamed or re-typed. A rename keeps the
  old name as an alias that the README stops showing. This is the promise users of a typed API build
  on, since their program is checked against these names when it is compiled.
- **The `arrow` names above get the same promise**: `arrow.schema.RecordBatch`, `Schema` and
  `Field` and `arrow.arrow_types.ArrowType`, by those module paths (`arrow`'s `__init__.mojo` binds
  no names), and their members whose names do not start with an underscore. Underscore members are
  private by the repository's convention and outside the promise; some of them return pointers
  (`RecordBatch._column_ref`), which is why the line matters. `arrow`'s README states the promise
  when it is published (the Mojo SDK design's slice 1 publishes it).
- **Nothing else is promised.** The README of each engine library published for `komira_direct` says
  in one line that its names are internal to the engine and may change in any release. The physical
  IR changes about weekly (commits since 2026-10-01, `git log --since=2026-10-01 --oneline --
  src/<dir> | wc -l`: `sdk_exec` 41, `lowering` 25, `pipeline_exec` 24, `physical_plan` 12,
  `plan_expr` 7, `arrow` 2), which is why `komira_direct` hides it.
- **How it is held.** Every `komira_direct` program in the repository is a check of the promise: the
  README examples, the task tree and the welded tests compile against the names in every pull
  request's check. A pull request that has to edit one of them to compile is a change to a public
  interface, and it says so. `komira_direct`'s `__init__.mojo` binds every public name, so the README
  API coverage census counts them, and AGENTS.md T18 asks that each appears in a README example.
  This design adds no API-diff tool: the examples are the corpus, and a tool would duplicate what
  they hold *(B20)*.

## 7. The Mojo rules

- **No pointer type in a public API (M1).** Every public name of `komira_direct` holds values:
  - `Engine` holds an `EngineContext` in a private field;
  - `PhysicalPlan` holds a `List[SegmentDescPod]` and a `ParamTable` in private fields;
  - `Pipeline[S]` holds an `Int` pipeline id;
  - `Expr[S, T]` and `Agg[S, T]` hold a `plan_expr.Expr` or `AggExpr` in a private field;
  - `Result` holds a `RecordBatch` and the formatted text, and lends the batch as
    `ref [self] RecordBatch`.

  Some of those private values hold owned pointers inside (`Expr`'s children are `OwnedPointer`s,
  and `ParamTable`'s resident batches hold an `ArcPointer`). No public field or signature of
  `komira_direct` names them, which is what M1 asks. `komira_direct` adds no `Pointer` and no
  pointer of its own.
- **No FFI.** `komira_direct` calls no foreign function and has no `Pointer`, so it needs no
  `# SAFETY:` or `# FFI-BOUNDARY:` comment and no row in `tests/pointer_lint_ffi.tsv`. Native code
  stays in the engine libraries that own it. `//:pointer_lint` runs over it like every library.
- **Packaging (M11).** It is a `mojo_package` from its first commit: one `.mojoc`, `deps` naming
  its whole closure (`komira_error`, `sdk_exec` and the libraries of `sdk_exec`'s closure).
- **Files and tests.** Every file stays under 1,000 lines (M15); every test file is in `test_srcs`
  (T6); every public name appears in a README example (T18).
- **Errors.** Every refusal is `komira_error.KomiraError`: the submit checks at stage
  `PHYSICAL_PLAN`, the executor's refusals at `RUNTIME` with the engine's codes, and a refused
  `Engine` option at `SETUP`. Nothing reads an environment variable: options are arguments (S2).

## 8. Tests

The welded tests of `komira_direct`, each in `test_srcs`:
- **The tasks of §1**, each with the slice that adds it (ranks 4 and 2 in slice 2, rank 10 in slice
  3, rank 10's LEFT JOIN and rank 36 in slice 4), and the README examples: each plan's rows equal the
  SQL's through `run_sql` (§4), and its printed text equals the task's expected text.
- **Handles**: an operator added to a retired handle raises `PHYSICAL_PLAN_HANDLE_RETIRED` with its
  exact message; a sink handle given to `run` with nothing added gives that sink's rows.
- **Integer sums**: `sum_of` over an `Int64` column prints and compares as SQL's `DECIMAL(38, 0)`,
  with a sum past the `Int64` range.
- **The emitted plan.** For each operator and sink of §1, the emitted segments rendered with
  `lowering.render_lowered_plan` (**EXISTS**) equal the text lowering renders for the same SQL, with
  the lines that differ by design named (the dictionary orientation).
- **Each submit check**, by its exact message, stage and code: a Parquet file missing a field, a
  Parquet column of another type, a CSV header in another order, a NULL in a non-`Optional` column,
  an `Engine(threads=0)` and an `Engine(memory_limit=0)`.
- **Boundaries**: an empty file (zero rows through each sink: a grouped aggregate gives no row, an
  ungrouped one gives one row with a NULL sum and a zero count, as SQL does), more than 20 result
  rows (the printer's "more rows" line), a sort with ties (stable), a join with no match, a float sum
  at one and at many workers (the same bits).

The compile refusals of §2, one fixture each, run as a build action that compiles each fixture and
passes only when the compiler refuses it with that check's message (slice 1). A fixture that
compiles fails the action, so a check that stops refusing is caught (T15). Each fixture is a source
file the passing action reads, not a target that fails, so nothing in the pull request's query
universe is red. The rule's own negative case, a fixture that compiles, is the one target that must
fail: it sits under `tools/build/tests/negative/`, outside that universe, and a scenario of
`//tools/build/selftest` builds it and expects the failure, as the repository tests its other
negative fixtures (B6). These are `komira_direct`'s own checks, not Buck's or Mojo's.

Why that list is complete: it covers each compile refusal of §2 by a fixture, each submit check by a
test, each operator and sink by the plan comparison and the cross-check, and the boundaries where an
aggregate, a sort, a join or the printer behaves differently (no rows, ties, no match, past 20 rows,
worker count).

## 9. Slices, in order

| slice | what lands | ends with | needs |
|---|---|---|---|
| 1 | `mojo_compile_refusals` in `tools/build/mojo`: a rule and a Zig tool that compile each fixture and pass when the compiler refuses it with the expected message; its Zig unit tests; its negative case (a fixture that compiles) under `tools/build/tests/negative/` with its `//tools/build/selftest` scenario | the probe of §2 run by the rule as its first fixtures: each case refused with its message | nothing |
| 2 | `komira_direct`, unpublished: `Engine`, `PhysicalPlan`, `Pipeline`, `Expr`, `Agg`, `csv`, `parquet`, `filter`, `project`, `limit`, `hash_aggregate`, the aggregates, `sort`, `top_n`, `Result`; the compile refusals of §2; the submit checks; the tests of §8 for this slice; README examples that together use every public name of the slice (T18), ranks 4 and 2 among them; its row in `release/UNPUBLISHED.md` ("depends on an unpublished library") and in `docs/architecture.md`; the build time and size of its README example, measured as in §5 | ranks 4 and 2 as typed plans give the SQL's rows | slice 1; the executor's checks (the Mojo SDK design's slice 8) for `PHYSICAL_PLAN_SINK_UNSERVED` and `PHYSICAL_PLAN_RESULT_NOT_ROOT` |
| 3 | `hash_join`, with the README example of it | rank 10's first query as a typed plan gives the SQL's rows | 2 |
| 4 | `left_hash_join`, with `Optional` build-side fields | rank 10's second query and rank 36 | 3 |
| 5 | `komira_direct` published | the install test (`//release/readme_e2e/verify:komira_direct`) runs its README against the installed packages | 2; `sdk_exec` published (the Mojo SDK design's slices 6 and 7) |
| 6 | the Mojo direct tree `src/komira_direct/docs/tasks/`, form `mojo_plan`, with its profile row and catalogue records (task_examples_languages.md slice 6), and `refuses_mojo_output_that_differs` with its negative case | ranks 2, 4 and 10 shown in Mojo direct, each byte for byte equal to its Mojo page | 5, 4 (rank 10's page has its LEFT JOIN query); the Mojo tree (the Mojo SDK design's slice 2) |

Slices 1 to 4 need nothing published, so `komira_direct` can be written, reviewed and tested while
the engine's closure is still being published. A program built against it in this repository is not
shown to a reader until slice 5, because a page shows only what a reader can install
(task_examples_languages.md, section 7).

## What the design decides, and why

These are engineering choices. Each says what the design does and why.

- **Schemas are Mojo structs**, one field per column, `Optional[T]` for a nullable one. A struct is
  what `reflect` reads at compile time, what `derive_schema` already reads, and what a Mojo user
  already writes for a row.
- **A column is named with its type**, `col["amount", Float64]`. The probe showed the pinned
  compiler does not reduce a type computed from a name, and the stated type is checked anyway.
- **The output of every aggregate, projection and join is a struct the user declares.** It names
  the output columns (SQL's aliases) and lets the compiler check each against what the plan
  produces.
- **The plan is the engine's own plan, emitted, not a typed operator program.** One executor for
  every SDK is what makes the two Mojo tabs print the same rows (§3, §4).
- **Integer sums are `Int128`, as SQL's `DECIMAL(38, 0)`.** The same answer as `komira`, and no
  overflow a SQL query would not have.
- **Which side builds a join is the user's, written as `build=`.** A physical plan is where that
  choice belongs.
- **The public API is `komira_direct`'s names, `komira_error`'s, and `arrow`'s result types**, with an
  additive-only promise, held by the examples the check compiles (§6).
- **The cross-check calls `run_sql` in-process**, not through `komira`, so `komira_direct` keeps
  its boundary.
- **Compile refusals get a build rule of their own (slice 1)**, in Zig, because the repository's
  only compile-failure check today is a shell self-test that may not grow (T11).
- **`komira_direct` is built and tested before it is published**, so its API is reviewed while the
  engine's closure is published.
- **A handle is a copyable id, and a retired one raises while the plan is written.** One call can
  then name a pipeline twice, as every filter does; a move-only handle would forbid that.
- **A join's colliding build-side name is `<name>_right`**, the engine's own name, so the plan is
  the one lowering emits and both columns stay reachable.
- **Few programs link the engine in the check.** The welded tests are grouped into a few test files
  and the cross-check of every task runs in one program, because each program that links the engine
  is one engine-sized build (§5).
- **Short public helper names** (`keys`, `aggs`, `exprs`, `columns`, `asc`, `desc`) are module
  functions; a program with a name of its own that collides imports the module
  (`import komira_direct as kd`) and writes `kd.keys(...)`.
- **The link cost is stated in the README with the measured numbers**, because a user should know a
  build takes minutes before writing the first plan.

## What this design changes in other documents

- task_examples_languages.md, section 7, said a typed Mojo SDK "may come later; the owner has not
  ruled on it" and would add a form of its own. The owner has ruled that `komira_direct` is the
  typed SDK, so this pull request changes that paragraph to say the Mojo direct form is the typed
  SDK and links here. It also names `komira_direct` the typed Mojo SDK where that document defines
  the form, and points the places that waited on "the Mojo SDK design's slice 9" to this design's
  slice 5, which publishes `komira_direct`.

## What this design does not change

- No code, no wire format, no C call, no published package.
- The Mojo SDK design's `komira`, `komira_error`, the engine closure and its order are as that
  design has them.
- The physical IR, lowering and the executor: `komira_direct` emits what they accept today. The
  executor's checks it relies on are the Mojo SDK design's slice 8.

## The probe's record

Every case was built with `./buck2 build //<probe dir>:<case>` on the farm
(`Commands: N (cached: 0, remote: N, local: 0)` for each run) against Mojo 1.1.0. The program that
compiles prints the plan it would emit (the toy numbers a pipeline by the line that opened it):

```text
scan orders.csv fields=4
filter p0 (amount > 10.0)
hash_aggregate p0 key=region sum(amount) as total
scan customers.csv fields=2
join probe=p0 build=p3 on customer_id=customer_id
```

Its core, the two checks every other check builds on:

```mojo
def _index_of[S: AnyType, name: StringLiteral]() -> Int:
    comptime r = reflect[S]
    var names = List[String]()
    comptime for i in range(r.field_count()):
        names.append(String(r.field_names()[i]))
    for i in range(len(names)):
        if names[i] == String(name):
            return i
    return -1


@fieldwise_init
struct Pipeline[S: AnyType](Copyable, Movable):
    var id: Int

    def col[name: StringLiteral, T: AnyType](self) -> Expr[Self.S, T]:
        comptime assert _index_of[Self.S, name]() >= 0, "komira_direct: the schema has no column of this name"
        comptime assert _has_typed[Self.S, T](String(name)), "komira_direct: the column does not have this type"
        return Expr[Self.S, T](String(name))
```

What it showed beyond the table of §2:
- A `def` that loops over a struct's field names runs at compile time inside a `comptime assert`,
  with column names of six characters (`amount`, `region`). `plan_expr/typed_schema.mojo` records a
  compile-time failure when a `String` shorter than about eight characters is *appended to*; the
  probe compares such names and does not append, and its messages are literals.
- A message can name the check but not, in this form, the column: building the message from the
  name would append to a `String` at compile time, the case above. Slice 2 tries a message that
  names the column; if the pinned compiler refuses it, the column is named by the compiler's own
  note, which already prints the parameter (`call expansion failed with parameter value(s): (...,
  "...": amont, ...)`).
- When two checks apply, the compiler reports the first one it meets. A wrong column type used in a
  comparison is reported as the comparison's type error, before `col`'s own check. Each case of the
  table was therefore built with only its own fault, so each check is shown to refuse on its own.
- `Expr.__gt__(self, rhs: Self.T)` accepts a Mojo literal of the column's type (`> 10.0` on a
  `Float64` column, `> 100` on an `Int64` one), and refuses one of another type.
- Arity: the probe has one key and one aggregate (`group_by[Out](p, key, agg)`) and one key pair
  for the join; the variadic forms of §1 are slice 2's.
