# Streamed results: the engine hands out batches as it makes them

Status: design, not built. **EXISTS** names code on `main`; **PROPOSED** is new. Statements the author
deduced rather than read are marked *(inferred)*.

ABI 2.0 (2027-01-01) removed `komira_sql_stream` and `komira_sql_stream_run` (with `komira_add_sql_binding` and the
`komira_register_*` calls): `libkomira` runs plans only, and SQL runs in the SQL shell, which sends a plan
([sql_frontend.md](sql_frontend.md)). This design was written while those calls existed. What it says of
`komira_sql_stream`, `komira_sql_stream_run` (removed 2027-01-01), `komira_sql_open` (the stream call designed beside
`komira_plan_open`) and `komira_register_arrow_stream` (removed 2027-01-01) is the design as written and the record of what the
engine did then; the plan calls (`komira_plan_stream`, `komira_plan_stream_run`, `komira_plan_open`)
stand, and the SQL shell takes streams through the plan door. The same holds for what it says of the
SDKs' `sql()` and `register` calls, of `run_sql_with` and of `sdk_exec`'s `engine_sql.mojo`: they
describe the code before ABI 2.0, and the SDKs now run frames only.

Today a query's answer leaves libkomira as an Arrow C stream (`komira_sql_stream` until 2027-01-01, `komira_plan_stream`),
but the stream is a cursor over an answer that was computed whole before the call returned. The first
row reaches the caller only after the last row was computed, and the whole answer is in memory at once.
This document designs real streaming: a reader that asks for the next batch gets it while the rest of
the query is still to run, the engine reads ahead of the reader by a bounded amount, and a reader that
stops early stops the query.

It answers, in order: what the earlier engine built (§2), where komira materialises the answer today
(§3), what the reference libraries promise (§4), the execution model (§5), the C interface (§6), the SDKs
(§7), writes (§8), the tests (§9), the pull requests (§10), the chunk of `read_csv(chunksize=n)` (§11)
and the decisions taken (§12). "Streaming" here means streaming the result of a bounded query. Plans over
unbounded input, run in epochs, are a different subject ([plan_models.md](plan_models.md) §4.3), and
nothing here changes them.

Some words of the engine, in plain terms. The engine cuts a query into **pipelines**: a pipeline reads a
source, runs operators over it, and ends in a sink. An operator that must see all its input before it
gives any output (a sort, an aggregate, a window, a `DISTINCT`, a join's build side) is a **breaker**: it
ends one pipeline, and its output is the source of the next. The **last pipeline** is the one that makes
the answer. A **morsel** is a batch of rows, the unit an operator works on. A **claim** is the unit of
input a worker takes from a source at a time: for Parquet, one row group or one row range of a split row
group; for a table in memory, one morsel. A **dispatch** is one parallel run of a pipeline on the
engine's worker threads, each worker taking claims until none is left or none is allowed. The **shared
engine** is the engine state a context and its open streams share: the worker threads and their
dispatcher, the lock on that dispatcher, and the memory pool (§5.10). The work lands as five pull
requests and then later ones, all listed in §10.

## 1. Summary

| item | design |
|---|---|
| the model | **dispatches pulled by the reader** (§5). The breakers below the last pipeline run as today. The last pipeline is built once and runs as several ordinary parallel dispatches, in which workers take claims while the limits on reading ahead allow. A dispatch of the last pipeline therefore stops by itself, and the reader's `get_next` asks for the next dispatch when nothing is left to hand out. Each open stream has a thread of its own, whose frame holds the run, and which runs a dispatch only when asked. No worker and no lock ever waits on a reader |
| the bound | what is held for the reader: no more claims than the limit on claims, taken and not yet handed out, counting the claims still being worked on. That is one claim per worker for the first dispatch and two per worker after, so a Parquet stream holds up to twice the workers' row groups. The limit on bytes (at most half the memory budget, 35% of available memory by default) is checked against footer estimates, which a row group's decoded size can exceed: the claim count is a hard bound, the bytes a best-effort one, no worse than today's decode. Joins, aggregates, and file sets whose files disagree get today's memory in the first five pull requests, since they run whole or hold their breaker's output. Besides that, a stream holds what its source holds today (a table in memory is copied and cut into morsels; a breaker's output is held whole). §5.3 gives the peak for each kind of source. A stream's held batches are not charged to the context's pool, as today's answer is not, so an unread `Result` never makes another query fail. When the run is over, the stream holds only its queue (§5.2). At most eight streams per context are running, each with one thread of its own and mapping only the files its outstanding claims are in, and their held bytes share one limit on bytes; a ninth `stream()` is refused by name, and `sql()` still runs the query whole (§5.10) |
| what streams | the last pipeline over a Parquet file set, a table in memory, a breaker's output, a `UNION ALL` or a whole-decoded CSV, JSONL or Iceberg file, through filters, projections and limits. A join probe in the last pipeline, and a Parquet file set whose files disagree on a column, run as today inside the first `get_next`, their limits kept, and are handed out from memory; they work the same and merely do not stream yet. A statement with effects (`COPY ... TO`, a write) runs to completion inside the open call, so it never depends on the stream being read (§5.11) |
| order | a streamed result comes out in the order the materialised result has today: file order for a scan, the sort's order for `ORDER BY`. A final `LIMIT` without `ORDER BY` is applied as rows are handed out, so it returns the first rows in that order (§5.4, §5.5) |
| what cannot stream | a sort, an aggregate, a window, a distinct and a join's build side finish before their output exists. The first `get_next` waits for them; progress and cancel work meanwhile (§5.6) |
| a late error | an error while producing a claim is returned by the `get_next` that would have returned that claim's batch, after every batch before it, when each claim yields one batch. The code and step are read from the run handle, not from the text (§5.7, §6.3) |
| cancel | `komira_run_cancel(run)` from any thread, as today; a waiting `get_next` returns `ECANCELED`. Releasing the stream before its end ends the run and frees everything it holds (§5.8) |
| the C interface | the Arrow C stream stays the one result shape. `komira_sql_open` and `komira_plan_open` return it before the run, with the run handle that cancels it; `komira_run_error_code` and `komira_run_error_step` give a late error's code and step. The stream's schema is the first batch's, as today, with every field nullable (§6) |
| the existing calls | `komira_sql_stream` and `komira_sql_stream_run` (removed in ABI 2.0, 2027-01-01) and `komira_plan_stream` keep their contract: the answer computed before the call returns, every engine error a status (§6.5) |
| ABI version | the next minor for each call, as it lands (§6.6) |
| SDKs | `sql()` keeps today's behaviour and returns the whole answer. A caller who wants batches asks for them: `Session.stream(query)` in Python, `session.stream(query)` in Node, `collect_batches` in `komira.pl`. A stream pulls the first batch so an error before it still raises there; every terminal reads on the helper thread, so Ctrl-C cancels (§12, decisions 5 and 29). `read_csv(chunksize=n)` waits for a CSV source that streams, and its chunk is a `pyarrow.Table` of up to `n` rows (§11). The Mojo SDK is left to its own design (§7.3) |
| writes | `COPY ... TO` and the SDK writers do not stream today. They move onto the same streamed run, with a writer appending to a temporary file renamed at the end (§8) |
| first five pull requests | the third itself split into several, they together stream one SQL query over Parquet end to end through `komira_sql_open`, proven by the engine tests and the C driver; only C callers can stream until the Python and Node pull request (§10) |

## 2. What the earlier engine did

This design started from the earlier engine's streaming, and it draws on the whole of that engine's
history: its Rust engine, its first Mojo engine and its later Mojo engine, its C interface, its Python
SDK and its design records.

**It never handed a query's result to its caller batch by batch.** Every result path ran the query to
completion first. It did stream in other places: inside the engine, into files, and between brokers.
Each is described below, with what this design takes from it.

### 2.1 What streamed, and where

- **The Rust Parquet scan.** Two decode threads claimed row groups from an atomic counter, cut each
  decoded row group into morsel-sized batches and sent them down a bounded channel of eight batches to
  the compute workers. A send blocked while the channel was full, which is real back-pressure. When the
  receiver was dropped, the next send failed and the decode thread stopped, which is real stop-on-drop.
  The channel was between the scan and the operators, inside the engine, and it lasted until the Rust
  engine was deleted.
- **An earlier Rust executor's writer path.** Reader threads sent decoded row groups to one Parquet
  writer thread through a channel bounded at twice the reader count, with a reorder buffer on the
  writer's side keyed by row-group index. That was file to file, and it was removed with that executor,
  before the scan above.
- **The Mojo streaming scan.** The later Mojo engine made a streaming pull-decode the default scan for
  integer-typed `SELECT`, filter and project queries over Parquet. Each worker claimed row groups,
  decoded them in cache-sized chunks into a fixed per-worker buffer, and freed each chunk once the
  operators had folded it. A later change split the three grains of that path apart: the row group is
  claimed, the page decompressed, the grain decoded. Each chunk was stamped with its row group and chunk
  index, and the drain sorted the chunks stably into file order, the same position order komira's collect
  sink keeps. The scan streamed inside the engine; the result was still concatenated once at the API
  boundary. komira's Parquet source claims and decodes the same way today, and this design builds on it.
- **The Mojo streaming Parquet writer.** A writer that keeps the file open and writes each row group to
  disk as it is encoded, so its peak memory is one row group's working set and not the table's. It
  coalesces incoming batches up to a row-group size, so that one morsel does not become one tiny row
  group. It writes the footer at the end, and removes the partial file on an error if it created the
  file. The engine's other Parquet writers buffered the whole table and wrote it at close.
- **Micro-batch jobs between brokers.** A design and its code for exactly-once jobs over
  unbounded input: a broker, a write-ahead log, shuffle through a broker, and a streaming sink with
  `pre_commit`, `commit` and `abort` per step. It had no C or Python surface for a query's result.

### 2.2 How a result left the engine

- **The Rust engine.** `collect()` returned a `Vec<RecordBatch>` after the morsel scheduler had run every
  segment.
- **The first Mojo SDK.** A "streaming materialize" result type ran the whole query, then sliced the one
  result batch into pages of `rows_per_batch` rows and handed the pages out one by one. Its own header
  called this "eager-materialize-then-chunk", and named the real primitive, a worker pool that pauses and
  resumes, as a later follow-up. The type was later renamed to a "paginated" result, because the name
  claimed streaming that the code did not do, and could never return on an unbounded input.
- **The later Mojo engine.** Its result sink said in its header: the Arrow C stream is a pull interface,
  a sink is push, so the sink buffers every batch and exports them after the run; "true incremental
  streaming-export ... is the ... streaming follow-up". Its C entry points (`komira_plan_stream`,
  `komira_sql_stream`, removed 2027-01-01) ran the plan to one batch or one chunked table, then built the stream over it. Its
  Python `Session` documented that `komira_sql_stream` (removed 2027-01-01) "executes the query — it does not merely open a
  stream". Its `to_reader()` docstring said "a real stream: nothing is materialised". That was true of
  the pyarrow reader and not of the engine.

### 2.3 Cancel, errors, memory and tests on the result path

- **Cancel.** A cancellation token (a chain of atomic flags, cancelled downward to children, never up)
  was polled between morsels and between dispatched tasks, and dropping a join handle cancelled its task.
  Neither was tied to a result: releasing a result stream only freed the buffered batches, since nothing
  was running by then.
- **Late errors.** Impossible by construction: every execution error came back as the status of the run
  call. `get_next` could fail only while building an Arrow array from a stored batch (`EIO`, with the
  text in `get_last_error`).
- **Memory.** The whole result was resident until the stream was released.
- **Order.** The collect sink kept "collected order". A sink capability meant to make the planner disable
  parallel scheduling for sinks that need source order was declared and never read.
- **Tests.** Lifetime tests only, and they were good ones: every buffer of every array read through the
  raw C struct after the stream was released, in all three release orders; a chunk outliving its stream;
  a stream read after its engine context was destroyed; ten thousand export cycles without a leak; a
  chunkless table keeping its schema. No test measured anything read at the first batch, a peak memory, a
  cancel through the stream or a late error, because none of those could happen.

### 2.4 What this design carries from it

- **The Arrow C stream as the result shape**, and its lifetime rules: each exported array owns its share
  of the buffers and outlives the stream, release is idempotent and leaves stubs behind, and the stream
  holds no reference to the session. komira already carries all of this
  (`src/arrow_ipc/c_data_stream.mojo`).
- **The scan channel's two properties**, a bounded read-ahead and a stop when the reader goes away, now
  as a property of the last pipeline rather than of one source (§5.3, §5.8).
- **Drop means cancel**, from its join handles, applied to a result stream (§5.8).
- **The streaming writer's shape** for §8: row groups written as they are encoded, small batches
  coalesced, the footer at the end, nothing left behind on an error.
- **The lifetime tests**, rerun against a stream that is still producing (§9).
- **Not carried:** the two-phase commit of the micro-batch sink (a result has no durable step to
  commit), threads that block inside the engine on a full channel (§5.1 says why), and pagination of a
  materialised answer.

## 3. Where komira materialises the answer today

**EXISTED until ABI 2.0 (2027-01-01).** The call chain of `komira_sql_stream`. Every step is done before the call returns and before
`*out` is written:

| step | where | what it does |
|---|---|---|
| 1 | `src/so/_c_abi.mojo:693` | `_sql_stream` calls `sql_result(session[], text, control)` |
| 2 | `src/sdk_exec/engine_sql.mojo:127`, `:149` | `run_sql_with` calls `ctx.begin_query()` (which replaces the context's footer cache), parses and binds, then `run_plan_batch` |
| 3 | `src/sdk_exec/engine_execute.mojo:159-171` | `ctx.runtime.dispatcher()`, then `run_plan(...)` runs every segment, then `out.take(lowered.result_seg_id)` takes the root's output: **one `RecordBatch`** |
| 4 | `src/pipeline_exec/run_plan.mojo:66-85` | a serial ready-set loop: one segment at a time, a cancel check before each, `finish_segment` after each |
| 5 | `src/pipeline_exec/run_segment.mojo:115`, `:153-155` | one `run_with_state` dispatch per segment; the calling thread waits in the dispatch barrier until every worker has finished, then `combine`, `finalize`, `take_output` |
| 6 | `src/pipeline_exec/sink_collect.mojo`: `consume` at `:90` (append at `:104`), `combine` at `:106` (`position_order` at `:118`), `take_output` at `:129` (concatenation at `:144`) | **the sink that materialises**: `consume` appends each morsel's batch to the worker's slot; `combine` orders all chunks by source position (`position_order`); `take_output` concatenates them into one batch (`concat_record_batches_nway`) |
| 7 | `src/sdk_exec/engine_sql.mojo:157` | `outcome.batches.append(batch^)`: the list of the answer, which holds exactly one batch |
| 8 | `src/sdk_exec/arrow_result.mojo:69-75` | the one batch moves into a `Slab`, with its selection mask materialised, and `check_record_batch_stream` refuses a type the exporter cannot export |
| 9 | `src/so/_c_abi.mojo:696` | `build_record_batch_stream(result.take_batches(), result.take_schema(), out_stream)` fills the caller's struct |
| 10 | `src/arrow_ipc/c_data_stream.mojo:2925-2944` | `get_next` builds an Arrow array over the next stored batch (no copy, shared buffers) and ends at the end of the `Slab` |

So the answer is materialised by `CollectSink.take_output` at the end of the root segment, called from
`run_segment` after the dispatch barrier. The reason is structural, not incidental:

- **The dispatch returns only when every worker has finished.** `run_with_state` holds the caller in its
  barrier until every shard is done, and only one dispatch can be live per dispatcher
  ([async_runtime.md](async_runtime.md), "What must always hold?"). Nothing can leave a segment before
  its dispatch returns.
- **The sink learns that every morsel has arrived only at `combine`**, so it can order by position only
  then. The order the result has today (file order, whatever the schedule) is bought by holding
  everything.
- **The run call is synchronous and its errors are statuses.** "The answer is computed before the call
  returns" was the documented contract of `komira_sql_stream` (removed 2027-01-01; `_c_abi.mojo:714-715`), which
  `komira_sql_stream_run` (also removed 2027-01-01) and `komira_plan_stream` take over by reference. The rule "a query is never
  answered from a part of its input" ([lowering_and_pipeline.md](lowering_and_pipeline.md), failure
  table) holds because nothing is handed out before the end.

The memory cost: the collect sink holds every chunk until `take_output`, and the concatenation copies
them, "so a segment's peak memory is about twice its output" (`src/pipeline_exec/README.md`, Known
limits). The collect sink's chunks are not charged to the memory budget, and neither are a segment's
published outputs.

Above the C interface the same holds. Python's `Result.to_reader()` is a pyarrow reader over that stream
(`python/komira/_session.py:653`), lazy only over batches that already exist. Node's addon drains the
stream on the session's thread before `sql` resolves (`node/src/result.ts:5-7`). pandas'
`read_csv(chunksize=n)` was left unbuilt for this reason: chunks taken from the engine would read the
whole file before the first chunk.

Sources matter as much as the sink. The Parquet source claims row groups lazily, per worker. Tables in
memory (a registered table, a breaker's published output, the branches of a `UNION ALL`) are served by
the in-memory batch source, which cuts morsels from a resident batch. The CSV and Iceberg sources decode
their whole input before the first morsel (`source_csv.mojo:21-22`, `source_iceberg.mojo:15-16`), and the
JSONL source builds every batch up front. A streamed result over those sources would still read the
whole input before its first batch.

## 4. What the reference libraries promise

**The Arrow C stream interface.** It has four callbacks: `get_schema`, `get_next`, `get_last_error` and
`release`.

- `get_next` returns 0 and an array, or an errno-like code. A released (NULL `release`) array is the end
  of the stream.
- `get_last_error` may be called only after a failed call, and is valid until the next callback.
- The source "is not assumed to be thread-safe": a consumer serialises its calls.
- The spec says nothing about releasing before the end, and nothing about any call from a second thread.
  So a cancel from another thread needs its own entry point outside the stream.
- An async device stream with a thread-safe `cancel` and `request(n)` back-pressure exists, but is marked
  experimental.

pyarrow's reader calls `get_next` with the GIL released (`read_next_batch` and `read_all` are
`with nogil` in `ipc.pxi`), and releases the stream when the reader is closed or collected. It turns a
non-zero `get_next` into an exception whose message is exactly `get_last_error`'s text: `EINVAL` becomes
`ArrowInvalid`, `ENOMEM` becomes `ArrowMemoryError`, and anything else becomes `OSError`.

**ADBC**, the database API over that stream, fills both gaps.

- "Releasing the returned ArrowArrayStream without consuming it fully is equivalent to calling
  AdbcStatementCancel."
- `AdbcStatementCancel` "must always be thread-safe (other operations are not)", and may be called "while
  consuming an ArrowArrayStream".
- It makes the stream's methods return `ECANCELED`.
- It is best effort, since "the result set may be buffered in memory already".

**DuckDB.** `con.sql(q).to_arrow_reader()` (also `fetch_record_batch(rows_per_batch)`) streams.

- The result collector is a buffered collector. Its sink returns `BLOCKED` when its buffer is full, and
  is rescheduled as the reader drains it.
- The query's tasks run on the fetching thread until the buffer is no longer empty.
- The buffer is a byte bound: `streaming_buffer_size`, about 1 MB in 1.5, and a 10 MiB
  `max_streaming_buffer_size` on its main branch. It admits one unit even when that would overshoot.
- `rows_per_batch` sizes the Arrow chunks only.
- A late error makes the `get_next` that reaches it return -1 with the message, so pyarrow raises it
  there, after the earlier batches.
- Destroying a streaming result whose statement has not completed aborts the statement, and another query
  on the same connection ends an open stream.
- Order: with `preserve_insertion_order` (the default), a plan without `ORDER BY` keeps insertion order,
  through a batch-indexed collector or a single-threaded one. With it off, the collector is parallel and
  the order is not defined.
- Its newer Python binding releases the stream without the GIL, because releasing "ends the query and
  joins its tasks, one of which may be inside a Python UDF waiting for the GIL".

**polars.**

- `collect(engine="streaming")` runs the batch-at-a-time engine, but returns one whole `DataFrame`.
- `LazyFrame.collect_batches(chunk_size, maintain_order=True, lazy=False)` (unstable) yields `DataFrame`
  chunks from a channel of capacity 1. The engine waits on the channel. An error is sent down it and
  raised by the `next()` that reaches it. Dropping the iterator closes the channel, which stops the sink.
- `sink_parquet`, `sink_csv`, `sink_ndjson` and `sink_ipc` run the query in the streaming engine, write
  the file (larger than memory), and return once it is written.
- Inside the engine, ordered output from many workers goes through a linearizer over bounded per-worker
  channels (4 by default), keyed by morsel sequence numbers.

**pandas.** `read_csv(path, chunksize=n)` or `iterator=True` returns a `TextFileReader`.

- It is iterable, has `get_chunk(size)` and `close()`, and is a context manager.
- Each chunk is a `DataFrame` of up to `n` rows, whose `RangeIndex` continues from the previous chunk.
- Parsing is lazy: the C parser tokenises only the rows the chunk needs. A malformed line raises
  `ParserError` while its chunk is read, after the earlier chunks were returned, and the reader then
  closes itself.
- `engine="pyarrow"` refuses both options.

**Spark.** `toLocalIterator(prefetchPartitions=False)` yields `Row`s one partition at a time.

- There is one job per partition, run when the partition is asked for (or one ahead with prefetch).
- It uses "as much memory as the largest partition", or two partitions with prefetch.
- An error in a later partition's job is raised when that partition is reached.
- An iterator dropped early first drains the rest of its current partition, then tells the JVM to stop.

**Arrow Flight.** `do_get` returns a `FlightStreamReader`, "a reader that can also be canceled"
(`cancel()`). Its server-side errors arrive on the read that reaches them.

What they agree on, and what this design takes:

- The stream is pulled.
- The producer runs ahead by a bounded buffer, counted in bytes.
- A late error arrives at the read that reaches it, after the rows before it.
- Releasing early ends the query.
- A cancel from another thread is a separate, thread-safe call.
- Ordered output from parallel workers is bought with sequence numbers and a bounded window.
## 5. The model: dispatches pulled by the reader

### 5.1 The options

1. **Pull, one batch per `get_next`.** `get_next` runs the pipeline until one batch comes out. With a
   morsel-driven parallel executor this means either a dispatch per batch or one worker per stream, so
   either the dispatch cost or the parallelism is lost.
2. **Push into a bounded queue that blocks the producer.** The stream's own thread runs the plan as
   today, and the last sink's `consume` waits while the queue is full. This is DuckDB's shape, and the
   Rust scan's. In komira it holds the context's one dispatch for as long as the reader takes, so a
   reader that pauses stops every other query on the context. A worker waiting inside `consume` waits on
   something outside the engine. If that reader is itself the engine, the engine waits on itself. That
   happened, until ABI 2.0 (2027-01-01), when `komira_register_arrow_stream` was fed a komira stream, or, until 2026-12-29, Python's `register` was given a
   `Result` of the same session. The runtime forbids exactly this for its own primitives ("a worker
   thread must not block on its own runtime").
3. **Dispatches pulled by the reader** (chosen).
   - The last pipeline is built once and runs as a series of ordinary dispatches.
   - In each dispatch, a worker takes a new claim only while the limits on reading ahead allow, so the
     dispatch stops by itself once the claims outstanding reach the bound.
   - The reader's `get_next` hands out a held batch, and asks for the next dispatch when nothing is held.
   - The dispatches run on a thread that belongs to the stream (§5.10), and only when the reader asks.
   - Between dispatches no worker is busy, the dispatcher is free, and the stream's own thread waits for
     the next request, holding no lock.

**Chosen: 3**, and the reasons are in §12 (decision 1). It keeps every guarantee the executor gives
today:

- `run_with_state` still returns only after every shard.
- A worker never blocks.
- Order is still bought by sorting positions.
- It is parallel.

It bounds what the last pipeline holds for the reader by construction: the limit is what lets work in,
so nothing has to watch memory and react. What the bound does not cover is listed in §5.3. It is pull in
the Arrow sense: nothing runs unless a reader asks.

Its cost is that the engine is idle while the reader works through the batches of a dispatch. The
stream's own thread could start the next dispatch by itself when half the bound is free, which would
close that gap. The cost of that read-ahead is a dispatch that may be running when release comes, so
release would wait for it. It is left until a measurement shows the idle time matters (§5.3, §12,
decision 2).

### 5.2 How a streamed run works

**PROPOSED.** The engine-level object is a `StreamedRun` in `sdk_exec`. It is built by
`open_sql(ctx, text, control)` and `open_plan(ctx, plan, control)`, beside today's `run_sql_with` and
`run_plan_with`.

1. **Open (the caller's thread).**
   - Parse, bind, optimise and lower, exactly as today. Every refusal of those steps is still a status,
     and `*out` is untouched.
   - A statement with effects runs to completion here, and the call ends with its one-row stream
     (§5.11).
   - For any other statement, the run decides here, from the lowered plan alone, whether it can stream
     (§5.11). Every reason to run materialised that the plan shows is decided now, before anything runs.
     The lowered plan is never changed or copied: its parts (`MorselOp`, `SegmentDescPod`, `LoweredPlan`)
     can be moved but not copied (`physical_plan.mojo:284`, `:772`; `lowered_plan.mojo`). A run decided
     to stream that ends in a trailing limit instead records two numbers beside the plan: the number of
     the root segment's operators to build, one less than the plan's, and the limit's count, which the
     result sink takes (§5.5). A run that falls back later builds the plan's full operator list (§5.11).
   - The run takes a **child** of the control's cancel token (`CancellationToken.child()`,
     `src/async_api/src/async_api/token.mojo:195`). A cancel of the run handle reaches the child, and an
     early release cancels the child only. So the caller's handle, and every other run given it, stay
     usable (§5.8). A limit's end cancels nothing: it finishes the run (§5.5).
   - The run starts the stream's own thread (§5.10), unless it was decided at open to run materialised
     (§5.11). Such a stream starts no thread of its own: its first `get_next` runs the plan on the
     reader's thread, under the dispatch lock, in that call's own frame, which goes when the call
     returns. Only a stream with a thread of its own counts toward the cap (§5.10), and a stream past the
     cap is refused at open. The run hands the stream's own thread, or that first call, by value,
     everything `run_lowered_plan_with` reads from the context or the plan today
     (`engine_execute.mojo:119-158`):
     - the lowered plan with its parameters (the resident batches and the aggregate, sort, top-N and
       window sink data);
     - the opener and the credentials it resolved;
     - the worker count (`ctx.host_profile.thread_count`), the memory budget and the spill directory.

     After open, the run reads no mutable context state.
   - Nothing is claimed from any source yet, and no file is opened.
   - The C stream it fills is backed by a new exporter state in `arrow_ipc`, whose `get_next` asks a feed
     for batches instead of walking a finished list (today's state ends at `len(state.batches)`,
     `src/arrow_ipc/c_data_stream.mojo:2925-2948`). The feed is the stream's channel in `sdk_exec` (§10,
     the fourth and fifth pull requests), which carries the request to the stream's own thread and the
     error and cancel returns below.
2. **The frame of the stream's thread.** The stream's own thread makes, in its own frame, what
   `run_lowered_plan_with` makes in its frame today (`src/sdk_exec/engine_execute.mojo:116-121`): a fresh
   Parquet metadata cache for the run, an expression pool, and a `RealBuilder` that borrows both. It then
   waits for a request.
3. **The breakers (at the first request).** Every segment below the root runs as today, through
   `run_segment`, one dispatch each, in `run_plan`'s order. Their outputs are published as today. Today
   `run_plan` runs every segment, the root included, in one loop with its own plan check, ready set and
   progress (`src/pipeline_exec/run_plan.mojo:49-86`). The second pull request splits it so the stream's
   own thread can run everything below the root with the same check, order and progress, and then hold
   the root.
4. **The last pipeline, built once.** The stream's own thread builds the root segment once, through the
   same builder calls a segment run makes today:
   - `build_source`, which builds the source over a Parquet file set, a resident table, a breaker's
     published output, or the branches of a `UNION ALL`;
   - the operators' shared parts, so a limit's row budget is made once;
   - the **result sink**: `CollectSink` without its concatenation (§5.12).

   Today `run_segment` builds, runs and drops a segment in one call. The operators are built per worker
   and the sink sized once, before the dispatch (`run_segment.mojo:86-104`), and nothing is consumed by
   `run_with_state`, so the same `SegmentRun` can be dispatched again. The second pull request splits
   `run_segment` into three calls, which keep today's order: building the segment, running one dispatch
   over it, and finishing it. That needs four changes in `pipeline_exec`:
   - `CollectSink.combine` runs exactly once today, and leaves emptied chunks in the worker slots. The
     result sink gets a separate per-dispatch drain;
   - `PipelineSink`, a fixed variant of four sinks (`real_builder.mojo`, `comptime Sink`), gets a
     forwarder for that drain;
   - the source trait `MorselSourceImpl` gets `is_exhausted()`, with its forwarders in `SourceVariant`,
     `BatchSource` and `SinkOutputSource`;
   - `SegmentRun.fail` and `SegmentTask.execute` get the streamed variant of §5.7, which records the
     lowest position and does not cancel the pipeline. For that, a failure must know its claim's
     position: the worker keeps the position of the morsel it hands to `_push`
     (`segment_task.mojo:144-150`, where the morsel is moved), and a source exposes the position of the
     claim each worker is decoding, for an error raised inside `next_morsel`.
5. **One dispatch at a time.** Each request that needs batches makes the stream's own thread run one
   dispatch:
   - one `run_with_state` over the segment built in step 4;
   - a worker first drains the sub-morsels of the claim it holds (the source parks them on the worker's
     pending slab and hands them out on its next calls), and asks for a new claim only when it holds
     none;
   - a new claim is taken only if the limits on reading ahead allow it (§5.3);
   - when the limit refuses a claim, `next_morsel` returns `None`. The source records whether it was
     refused or is exhausted, and is asked again in the next dispatch. Today `None` means "never ask this
     worker again" (`src/pipeline_exec/README.md`), so each source that the third pull request gates
     changes that contract (§5.4);
   - the dispatch ends when every worker has returned, and at that point no worker holds part of a claim;
   - the result sink then hands the dispatch's batches to the queue through the step before a batch is
     queued (§5.12).
6. **The end.** When a dispatch ends with the source exhausted, the stream's own thread pushes the
   operator tails (the unmatched rows of a RIGHT or FULL join, `run_segment`'s `_push_tails`). Then
   `finalize` runs, and the run checks that its share of the pool is returned
   (`EXECUTE_POOL_NOT_RELEASED`, as today). A dispatch that ended at a trailing limit (§5.5) pushes no
   tails. A dispatch that ended because a non-trailing limit's budget is spent pushes the tails of the
   operators above that limit, then runs `finalize`.
7. **When the run is over, the frame goes.** The run is over when the source is exhausted and the end is
   queued, when a limit is reached, when it fails, when it is cancelled, or when a run materialised
   inside the stream has queued its whole answer. At that moment the frame goes: the stream's own thread
   returns from its frame and ends, or, for a run decided at open to run materialised, the first
   `get_next` drops its own frame. That frees:
   - the builder and the operators' shared parts, a join's build rows and index included
     (`HashProbeShared` in the builder's parts, `real_builder.mojo:438-441`);
   - the source with its copies and morsels, its open files and mappings, and its prefetch buffers;
   - the published outputs, the footer cache and the expression pool;
   - the lowered plan.

   What is left is the queue of batches not yet handed out, and the error or the end. None of those
   batches refers to a mapping (§5.12, step 5). They do keep alive the buffers they are views of: a
   decoded row group's columns, or the source's copy of a resident table. For a Parquet stream that is
   within the stream's own bound (§5.3). For a stream over a table in memory it is the table copy, which
   is outside that bound, and no more than today's answer. So a finished stream left unread, such as a
   Python `Result` kept in a notebook, holds the batches of its answer the reader has not taken and the
   buffers they keep alive: no run state, no thread and no file. Today's `Result` holds its whole answer.
   Release then frees the queue.
   - **One held batch pins its whole buffer.** A morsel's columns are slices that share their whole
     buffer (`Column.slice`, `arrow/column.mojo:662-716`; strings share their whole payload,
     `morsel.mojo:838-870`). So a reader that keeps one batch of a row group, or every tenth batch of a
     stream over a table in memory, keeps the whole row group, or the whole table copy, alive. Today the
     concatenation makes fresh buffers (`sink_collect.mojo:144`), so a reader holding part of today's
     answer holds only that part. The step before a batch is queued does not copy such views in the first
     five pull requests: copying them would cost every stream the concatenation streaming saves. The
     amplification is at most one row group per held Parquet batch, or one table copy for an in-memory
     stream.

**`get_next`**, on the reader's thread, written out:

```text
loop:
    if the end has been returned once:     return 0 and a released array (the end, every time)
    if an error has been returned once:    return its errno (every time)
    if the stream's token is cancelled:    mark the run cancelled; if its thread is parked, tell it to
                                           stop and wait for it to end (it is parked, so this does not
                                           wait on work); free the queue; return ECANCELED (every time)
    if the run was decided materialised at open and has not run:
                                           on this thread, under the dispatch lock: run the plan's own
                                           lowered plan, its limits included, as run_lowered_plan_with
                                           does today; send its batches through the step before
                                           queueing; mark finished; drop this call's frame and the
                                           shared engine's share
    if the queue holds a batch:            pop it, return 0 and the batch
    if the run has failed:                 free the queue, return its errno, and remember that it was
                                           returned
    if the run is finished:                return 0 and a released array, and remember that the end was
                                           returned
    ask the stream's own thread for more, and wait for its answer
```

- **The end stays the end, and an error stays the error.** Once either has been returned, it is returned
  every time, even if a cancel arrives afterwards.
- **A cancel hands out nothing more.** A cancel that arrives before the reader has seen the end returns
  `ECANCELED`, even with batches still queued, as §5.7 says. That includes a cancel after the last batch
  was queued.
- **An error comes after the batches before it.** They were queued before it, so they are popped first.
- **The wait.** The wait for the answer of the stream's thread does not return early on a cancel. The
  stream's own thread sees the cancel at its next check (the next morsel inside a dispatch or a breaker),
  stops, and answers `ECANCELED`. A cancel that lands in a sort's or an aggregate's `combine`, which
  checks no token today, waits for it to finish, as a cancel of a materialised run does today. So when
  `get_next` returns, the stream's own thread is parked again, and a release that follows never waits for
  running work.

**The stream's own thread:**

```text
wait for a request
if a breaker has not run:              run the breakers, build the last pipeline (steps 3 and 4)
if the pipeline is a fall-back case:   drop it, and run the root segment whole with the plan's full
                                       operator list, through the same builder; send its batches
                                       through the step before queueing; mark finished (§5.11)
else:
    run one dispatch (and, when the source is exhausted or a non-trailing limit's budget is spent: the
    tails and finalize; when a trailing limit's count is reached: finalize only, no tails; then mark
    finished)
answer the request
if the run is over (the end queued, a limit reached, failed, cancelled, or a materialised answer queued):
    return from the frame, freeing it, and end the thread (step 7)
else:
    wait for the next request, or for release
```

So one `get_next` may cause several dispatches: a dispatch whose filter rejects every row it read yields
no batch, and the loop asks again. A cancel is seen between dispatches and, inside a dispatch, at every
claim and morsel the workers check (§5.8).

**What the first batch costs.** The first `get_next` costs the breakers below, if any, then the build of
the last pipeline, then one whole dispatch. A dispatch cannot hand out a batch before it ends, because
the result sink orders the dispatch's chunks only then.
- **The first dispatch of the last pipeline takes one claim per worker.** The limit on claims is the
  worker count for the first dispatch and twice it after (§5.3). Today a `LIMIT` query's workers each
  stop at about their first claim, when their limit operator reports `FINISHED` (`op_limit.mojo:97-118`,
  `segment_task.mojo:124-125`), and Python's `stream()` pulls the first batch (§7.1). A first dispatch of
  two claims per worker would make every `stream()` decode and hold about twice the row groups today's
  `LIMIT` does before its first batch. With one claim per worker it costs what today's run costs up to
  its first morsel.
- So the first-batch bound of §9.1 holds for a scan that yields output per claim. A filter that rejects a
  whole dispatch makes the first `get_next` run another dispatch.

No worker and no lock ever waits on a reader. The reader waits only on engine work (a breaker segment,
the build of the last pipeline, or one dispatch), and the stream's own thread waits for the reader
holding nothing that another run needs. That property is what lets a reader pause, read from another
thread, or feed the stream back into the same engine.

### 5.3 The limits on reading ahead and the bound

**The two limits.** The limits on reading ahead have two parts, both fixed by the engine (§12, decision
3):

- **the limit on claims**, a number of claims: the number of workers for the first dispatch of the last
  pipeline, and twice the number of workers after it (§5.2, "What the first batch costs");
- **the limit on bytes**, a number of bytes: the larger of 64 MiB and twice the number of workers times
  the scan's largest claim estimate, and at most half the context's memory budget. Every context has a
  budget: when none is given it is 70% of the available memory (`detect_host_profile`,
  `engine_runtime/host_detect.mojo:36-41`; `default_memory_budget`,
  `host_profile/hardware.mojo:259-261`), and every run is given it (`engine_execute.mojo:122`). So by
  default the limit on bytes is at most 35% of the available memory. The second term keeps every worker
  busy when row groups are large. The budget cap is shared: the bytes outstanding across all of a
  context's running streams together stay within half the budget (below), so eight streams hold no more
  than one may.

**The rule, stated once.** A claim is *outstanding* from the moment a worker takes it until every batch
it produced has been handed out to the reader, or discarded. That covers claims being worked on, claims
whose chunks sit in the result sink during the dispatch, and claims whose batches sit in the queue. A
worker may take one more claim only if, with that claim counted,

```text
outstanding claims ≤ the limit on claims   and   outstanding bytes ≤ the limit on bytes
```

and, across the context's running streams together, outstanding bytes ≤ half the memory budget. When
nothing of this stream is outstanding, one claim is always allowed, so a claim larger than the limit on
bytes still makes progress, as DuckDB's buffer admits one unit when empty, and a stream is never held up
by the others for ever. So eight running streams together hold at most half the budget, plus one claim
each, plus the claims' excess over their estimates (below).

**What a claim counts.** The outstanding counts are the stream's own: one 64-bit atomic counter per
stream (claims in the low 16 bits, bytes in KiB above them), which the limit reads. The shared engine
keeps a second counter, the bytes outstanding across the context's running streams, which each stream
adds its bytes to and takes them from as its own counter changes. It is not the context's memory pool
(below).

**Where the counters live and who changes them.** The stream's counter is in an accounting cell, a small
struct in `morsel`, the package below every source, the result sink and `sdk_exec`; the cell also holds
the shared engine's counter, the trailing limit's row count, and the limit's count. The shared engine
(the first pull request) holds the context's counter and the count of running streams. Today
`SegmentBuilder.build_source(desc, published, num_workers)` and `build_sink(desc, source_schema)` carry
no shared state (`run_segment.mojo:88`, `:104`), so the second pull request adds a builder method that
gives the source and the result sink the same cell, by `ArcPointer`, before the segment is built; a
materialised run gives none. A source reserves in the cell when it takes a claim. The result sink, which
learns a morsel's claim from its position through `claim_of`, replaces the claim's estimate with its
measured bytes. Each queued batch carries its claim, and the claim's last queued batch carries the
claim's count and its measured bytes, so a claim's bytes and its count go back together, with its last
batch: a row group's buffers stay counted while any batch of it is still queued and pins them. The
channel (the fourth pull request, in `sdk_exec`, which can name the cell) gives them back to both
counters when the reader pops that batch, and gives back the whole queue's at once when it frees the
queue after an error, a cancel or release.

**At a run's end, what was thrown away goes back.** The result sink throws away chunks of claims whose
mark is set in three cases: the rows past a trailing limit's cut (§5.5), the failing claim and the claims
after it (§5.7), and the chunks still in the sink at a cancel inside a dispatch. (A release finds the
stream's thread parked between dispatches, so the sink holds nothing then and a release has nothing of
its own to give back beyond the queue.) None of them reaches the queue, so no pop gives them back. So
when the run is over, before its frame goes, the stream's thread applies one rule. The queue keeps its
own tally of the claims and bytes its batches carry, changed only under the queue's lock by push, pop and
free. The thread takes that lock, reads the tally and the stream's counter, subtracts their difference
from both the stream's counter and the context's counter, and drops the lock. A pop or a free that
follows subtracts its batches from both, so each claim goes back once. From then on both counters hold
only what the queue holds, and they reach 0 when it is empty.

A claim's bytes in the stream's counter are:

- before its output exists, its estimate: the source's own size for it, known before it is taken.
  - For Parquet it is the sum of `total_uncompressed_size` over the column chunks the scan projects, in
    that row group, from the footer. A row group's `total_byte_size`
    (`parquet_api/src/parquet_api/metadata.mojo:448-454`) counts every column, so a narrow projection
    over a wide file would be counted many times its real size. The reader has no accessor for the
    per-chunk sizes of a projection today, so the third pull request adds one.
  - For a source over a table in memory it is the morsel's size, from a per-slot size array the source
    fills when it cuts the table. A slot's morsel cannot be read at the claim, because the winning worker
    swaps it out at the same time.
- once its output reaches the result sink, the bytes of every buffer that output keeps alive, which
  replace the estimate in the counter. For a Parquet claim that includes the whole decoded row group,
  because a morsel's columns are views of the decoded row group's buffers: non-nullable fixed-width
  columns by a zero-copy slice, and strings by a window on their payload
  (`src/morsel/morsel.mojo:838-863`). So one held morsel keeps the whole buffer alive. It also includes
  any buffer the operators made, such as a cast of an integer column to text or a computed column, which
  can be larger than the column it came from. For a source over a table in memory, a morsel's buffers
  belong to the source (below), so a claim counts only what the operators and the step before queueing
  made.
  - The bytes are measured by a new function, which the second pull request adds to `arrow`: the bytes a
    set of batches
  keeps alive, with every shared buffer counted once. Today a column holds its buffers as
  `SharedAlignedBuffer`s, and nothing sums what a column keeps alive or tells two views of one buffer
  apart (`src/arrow/src/arrow/column.mojo`). The function counts each underlying buffer once by its identity: the
  whole region behind a `SharedAlignedBuffer`, not the view's length, identified by the region's shared
  pointer. So the many morsels of one decoded row group are counted once, at the first that reaches the
  sink. A column whose buffers borrow a file mapping counts its window (its rows, not the whole column
  chunk the buffer covers), which is what the copy made before it is queued will hold (§5.12, step 5).
  The copies made before a batch is queued (§5.12, §6.3) are buffers like any other, so they are counted
  the same way.
- released when the claim's last batch is handed out.

**A claim that yields no rows gives back its reservation.** The result sink drops a batch of no rows
(`CollectSink.consume` returns early for one, `sink_collect.mojo:101-102`), so a claim whose rows the
operators filter away never reaches the sink, and the sink cannot release what it never sees. So the
release is made in three places, and between them every claim is released exactly once:

- **A claim the source itself drops.** A row group pruned by its statistics (the `continue` after
  `_skip_by_prune`, `parquet_source.mojo:797-798`), a claim the reader answers with `OUTCOME_SKIP`
  (`:818-819`), and a claim whose row window is empty are all skipped inside `next_morsel` before any
  morsel exists. The source releases the claim's reservation there, before it reserves the next.
- **A claim filtered to no rows.** The accounting cell keeps, for each worker, a record of the claim it
  is working on and a mark that the sink sets, through `claim_of`, when a batch of that claim with at
  least one row arrives. A worker's `_push` of a morsel finishes before the worker calls `next_morsel`
  again, so at the top of that call, before the limit check, the source looks at the record. If the claim
  still has a sub-morsel parked, the call hands it out and the record stays. If it has none, the source
  clears the record and, when the mark is not set, releases the claim's reservation, since no batch of it
  will reach the sink. So a worker whose next claim is refused has already settled its last one in that
  same call.
- **A worker that stops without another call.** A worker returns from `_work` without calling
  `next_morsel` again when an operator reports `FINISHED` (a limit) or `should_stop()` is true (a cancel,
  or another worker's error), `segment_task.mojo:124-125` and `:144-150`. So when the dispatch has ended,
  and before the result sink drains it, the stream's own thread looks at every worker whose cell still
  records a claim, releases the claim's reservation when its mark is not set, and clears the record. In
  each of those cases the run is ending, so a sub-morsel still parked is dropped with its claim.

Each release clears the record it settles, so no claim is released twice, and every taken claim is
settled by one of the three places or, when its mark is set, by the sink and the reader, as above. The
test is `a_filter_that_keeps_no_rows_of_most_claims_gives_back_their_reservations` (§9.2).

The sink learns which claim a chunk belongs to from the chunk's position. For Parquet a position is the
claimed flat row group times `SUB_SLOT_STRIDE` plus the sub-slot (`parquet_source_emit.mojo:116`, `:139`,
`:159`), so the position divided by the stride is the flat row group. That is not the claim index when a
pushed predicate prunes: the cursor counts claims, and `_rg_flat_index` maps a claim to its flat row
group through the surviving units (built at `parquet_source.mojo:398-420`, read by `_rg_flat_index` at
`:499-510`). So the outstanding claims are keyed by flat row group, which the reservation records when
the claim is taken, and the estimate is read for that flat row group. For the in-memory source the
position is the claimed slot itself (`batch_morsel_source.mojo:792`, `partition_id = c`). Each source
states that mapping (`claim_of(position)`) in the second pull request's source trait change, and the
generated source follows the Parquet encoding, so the second pull request's tests exercise the real one.

**Taking a claim is one step.** The claim index is known only once the cursor has moved, so the check
and the cursor's move are done together, in a compare-and-swap loop:

```text
loop:
    next_claim = cursor.load();  if next_claim >= end: return EXHAUSTED
    claim_bytes = estimate(next_claim)
    if a trailing limit's row count is reached: return STOPPED       # §5.5; no new claim
    if not limit.try_reserve(1 claim, claim_bytes): return REFUSED   # the stream's one atomic counter
    if not context.try_reserve(claim_bytes, alone):                  # the context's counter, fetch_add; given
        limit.release(1 claim, claim_bytes); return REFUSED          # back if over half the budget, unless
                                                                     # the stream had nothing outstanding
    if cursor.compare_exchange(next_claim, next_claim + 1): return next_claim
    context.release(claim_bytes); limit.release(1 claim, claim_bytes)   # another worker took it; again
```

**What that bounds.** Unless the budget cap is lower, the limit on bytes is never smaller than twice the
workers times the largest claim estimate. So on estimates alone every claim the limit on claims allows
also fits under the limit on bytes, and the limit on claims is the bound that binds. Where the cap is
lower, as in a small container whose budget is 70% of little memory, the limit on bytes binds instead and
fewer claims run at once; one claim is still always allowed when nothing is outstanding. A Parquet stream
holds at most:

- **as many decoded row groups as the limit on claims allows:** the workers for the first dispatch, twice
  the workers after. For example, 16 workers over 128 MiB row groups hold up to 2 GiB for the first
  dispatch, and up to 4 GiB after it;
- **within the limit on bytes, which the outstanding bytes reach only through excess:** what the claims
  being worked on hold beyond their estimates. Only a claim a worker is working on can exceed its
  estimate, so that excess is at most one claim's excess per worker. A claim's excess has two sources: a
  decoded row group larger than the footer's uncompressed sizes (dictionary or run-length encoded
  columns), and operators whose output is larger than their input (a cast to text, a computed column).
  Nothing caps a morsel's output today (`op_project`, `sink_collect`), so the excess is bounded per
  claim, not by a constant. Once the excess has pushed the outstanding bytes over the limit on bytes, no
  claim is taken until the reader drains them below it.

**What the engine really holds, by the kind of source the last pipeline reads.** The limit bounds what is
held for the reader. Each kind of last pipeline also holds what its source and the breakers below hold.
None of that is new with streaming, and most of it is not charged to the pool today:

| last pipeline reads | what it holds besides the outstanding claims | charged to the pool today |
|---|---|---|
| a Parquet file set | per worker, the claim it is decoding, which is inside the bound above | no |
| a resident table (`SOURCE_BATCH`) | two copies of the table and a cut. `run_lowered_plan_with` first concatenates the plan's batches into the builder's resident batch, which copies even a single batch (`_resident_batch`, `engine_execute.mojo:65-71`, `:125-128`; `concat_record_batches_nway_ref`, `arrow/concat.mojo:1301`). The builder keeps that for the whole run. `build_source` then copies it again (`real_builder.mojo:520`, `copy_batch` "copies all column data"), and the source cuts the copy at once into morsels (`batch_morsel_source.mojo:440`, `split_record_batch`). The cut shares the non-nullable fixed-width columns and the string payloads, rebuilds string offsets and validity, and copies nullable fixed-width and boolean columns (`morsel.mojo:838-870`, `:975`). It refuses list, map, struct, union, large string and large binary columns (they fall to `check_fixed_width_dispatch`, `arrow/varlen_width_guard.mojo:377-398`, which raises), so a table with such a column fails in a materialised run today, and the same in a stream. So the table's size twice, plus up to the table's size again for nullable columns | no |
| a breaker's published output (`SOURCE_SINK_OUTPUT`) | the output, moved into the source when this is its last reader (`published.take`, `real_builder.mojo:541`; earlier readers get a copy, `published_outputs.mojo:89-100`), and its cut into morsels, as above | no |
| a `UNION ALL` (`SOURCE_CONCAT`) | one concatenation of every branch's output (`real_builder.mojo:561`), and its cut into morsels; the branches' own outputs are freed once concatenated | no |
| a CSV, JSONL or Iceberg file | the whole decoded input (§3), and its cut into morsels | no |

Batches a reader has taken from a source over a table in memory are views of the source's buffers. After
release they keep those buffers alive for as long as the reader holds them. A view keeps the whole copy
alive, so one held batch pins the whole table copy (§5.2, step 7), where today a held part of the answer
is only that part. When the run is over the frame goes (§5.2, step 7), so the copies a reader does not
hold are freed then, not at release.

The third pull request removes one of the two copies of a resident table: a resident batch read by
exactly one segment is moved into its source instead of copied. The builder does not see the plan when
the resident batches are added today (`add_resident` runs before `run_plan` builds its published outputs,
`engine_execute.mojo:125-128`, `run_plan.mojo:65`), so the third pull request adds a call the stream's
own thread makes before any segment runs, which counts each handle's readers over the plan's segments, as
`PublishedOutputs` counts its readers. The copy exists today because a plan may read a resident batch
twice (`source_batch.mojo` header). A builder that is not given the reader-count call keeps copying, so a
plan run twice on one builder (`pipeline_exec/tests/test_join_plan.mojo:221`) works as today. The change
applies to materialised runs too.

Below the last pipeline, a breaker holds its own state while it runs: a sort holds its input chunks,
their concatenation, the sorted copy and scratch, all charged to the pool until `take_output`
(`sink_sort.mojo` header, "Memory"). A join's build rows and index are not charged
(`src/pipeline_exec/README.md`, Known limits).

So the peak of a streamed query is:

- **over a Parquet scan:** the bound above;
- **over a table in memory, a breaker's output, a `UNION ALL` or a whole-decoded file:** what the table
  above holds (the copy, or the moved output, and its cut), plus the bound;
- **with breakers below:** the largest of each breaker's own peak while it runs, and the above once it
  has finished. A join below the last pipeline would hold its build rows and index for the whole read,
  since today `HashProbeShared` stays in the builder's parts until the frame goes
  (`real_builder.mojo`, `_drop_parts_of` is called only from `build_source` of the same segment). So in a
  streamed run the stream's thread drops a finished segment's parts once it has published its output (a
  builder call the second pull request adds), and the build side is freed when its segment finishes.

Streaming lowers today's peak by the collect sink's copies (its chunks and their concatenation, "about
twice its output", §3). It does not lower what the sources and breakers hold. The tests that check these
peaks measure the process's anonymous resident memory, so they see what no counter does (§9.2).

**The context's pool, and what it does not hold.**

- **Operators draw from one pool per context.** Today each run builds its own segment pool
  (`set_memory_budget` "replaces the pool", `real_builder.mojo:351-355`), sized by the context's budget.
  With one run at a time per context, that was one budget per context. With open streams, two runs can be
  open at once, so the shared engine (§5.10) holds one pool for the context, and every run's builder
  draws its operators' reservations from it.
- **Each run keeps its own tally.** A pool's handles share one counter today (`SegmentPool.share()`,
  `segment_pool.mojo:52-58`), so the end-of-run check that the run returned what it took
  (`EXECUTE_POOL_NOT_RELEASED`, which reads `builder.pool_granted()`, `engine_execute.mojo:172-178`)
  would see the other runs' grants. The first pull request adds a per-run tally layered over the shared
  counter: every grant and return of a run's handles updates both, and the end-of-run check reads the
  run's tally. When the check finds a residual, it fails the run with `EXECUTE_POOL_NOT_RELEASED` as
  today and gives the residual back to the shared counter, so one defect cannot shrink the budget of
  every later query on the context.
- **Operators of two runs never hold the pool at once in a way today's engine could not.** Every segment
  and every dispatch runs under the context's dispatch lock (§5.9), so the operators of two runs are
  never running together. A breaker returns its reservations when it finishes, and its published output
  is not charged, as today. So a sort that runs under the budget today still runs, whatever streams are
  open.
- **What a stream holds for its reader is not charged to the pool,** and neither is its own state, as
  today's answer and today's `Result` are not (the collect sink's chunks and concatenation are not
  charged, §3). So an unread `Result`, or several, can never make another query's sort or window fail
  with `MEMORY_BUDGET_EXCEEDED`. A stream's held bytes are bounded by its own two limits instead, and
  when its run is over it holds only its queue (§5.2, step 7).
- **What that means for a caller holding several streams.** Each open stream that is still running holds
  at most its own bound, plus what its source holds (the table above). A finished stream holds the
  batches the reader has not taken, no more than today's `Result` holds. As today, the number of open
  results is not bounded, and each holds memory outside the pool. But a context allows at most eight
  streams whose run is still going (§5.10): each holds a thread, and only the files its outstanding
  claims are in, open and mapped (below), so threads, open files and mappings are bounded by
  construction. Unlike
  today, an unfinished stream holds a part of its answer and not all of it.

An open stream whose run is not over holds its outstanding bytes, what its last pipeline holds (the table
above), its open files and mappings, and its parked thread. Today building a Parquet source opens
every file of the set, reads its footer, and clones one reader per worker of each file
(`parquet_source.mojo:245-267`), and a materialised run keeps them all for the one call. A stream would
keep them while it is parked, for as long as its reader takes. So in a streamed run the source reads
every footer when it is built (through the metadata cache, which keeps the footers' bytes and, in a
streamed run, pins no mapping), but opens and maps a file, and clones its workers' readers, only when the
first claim in it is taken, and closes it once the last claim in it has been decoded and its batches
copied out of the mapping (§5.12). Claims are taken in file order, so the files open at once are the ones
the outstanding claims are in: at most the limit on claims plus one, whatever the size of the glob.

How that works under `next_morsel(self, ...)`, which takes the source immutably and changes it only
through atomics and slot swaps (`morsel_source.mojo:48-61`): each file has a slot with an atomic state,
closed, opening, open, failed or done, and a count of its claims not yet settled. The worker whose claim
is the first in a closed file moves it to opening by compare-and-swap, opens and maps the file and clones
the workers' readers into the slot, then sets it to open and wakes the waiters. If the open fails, it
sets the slot to failed with the error and wakes them, and every waiter and later claim in that file
returns that error as its claim's error. A waiter waits in steps of 1 ms that re-read the stream's token,
so a cancel ends it. A worker whose first claim falls in a file that is opening waits on the slot's state
with `async_rt`'s `wait_on_address`, which `parquet_scan` already depends on; that wait is on engine
work, never on a reader. The worker that settles a file's last claim (§5.3) sets it to done and drops the
slot's readers. A batch that still holds part of the mapping keeps it alive by its count of references
(`file_reader.mojo:538-546`), and none is queued with one (§5.12). Today's row-window path builds full
readers only for overlapping files, and `open_footer_only` builds a reader with no file body
(`parquet_reader_factory.mojo:83`); the streamed source uses the latter at build. Every footer of the
glob stays in memory for the stream's whole life, so that part grows with the number of files: one footer
each.

**The kernel's read-ahead.** A mapping asks the kernel, by default, to read the whole file ahead
(`madvise(MADV_WILLNEED)` over the whole mapping, `byte_buffer/src/byte_buffer/mmap_region.mojo:235`,
`:341`). The Parquet scan already maps its files without that hint (`advise_whole_file=False`,
`parquet/file_reader.mojo:386`, and `parquet/runtime_footer_cache.mojo:328` for the pinned mapping). So
what remains outside the limits is the scan's own per-claim range hint (§5.8). It is page cache, not the
process's memory, but it counts in a container's memory limit, and release does not undo it.

**The throughput check.** The fifth pull request measures a streamed full scan against the materialised
run of the same Parquet file, at 1 and at 16 workers, and reports both in its pull request. It is a
measurement, not a test (tests never assert time), and no build fails on it. It is the fifth pull
request's gate: the streamed scan must reach at least 90% of the materialised run's rows per second at
each worker count.
- If it does not, the default limit on bytes is doubled and the measurement repeated, up to the budget
  cap.
- If it still does not reach 90%, the fifth pull request does not land until the cause is fixed within
  it: the stride-1 claims, or the idle time between dispatches. If the cause is the idle time, the
  read-ahead of §5.1 is built inside the fifth pull request, and the read-ahead pull request is folded
  into it.

The same measurement is made over a 64-file glob, a resident table, a breaker's output, a `UNION ALL` and
a whole-decoded CSV file, and reported, but only the Parquet scans are held to 90%. The others are
expected to fall below it: their claim is one morsel (`batch_morsel_source.mojo:769-793`), so a dispatch
of the last pipeline covers twice the workers' morsels, and each dispatch adds a sink drain and the work
of the stream's thread between dispatches. That is acceptable for a stream, because it is asked for:
`sql()` over the same sources is unchanged, and a caller who wants their speed reads them whole. If the
measurement shows the cost matters, the second pull request's place for the copies in the workers'
`consume` is the first lever, and a claim of several morsels the second. It is also made for `SELECT *
FROM big LIMIT 5` against today's run of it, counting the row groups decoded and the peak anonymous
memory: with one claim per worker in the first dispatch of the last pipeline, both should be today's.

For the shapes that stream, no queue in this design is unbounded, and nothing watches memory at run time:
the limit is the bound. A run materialised inside the stream (§5.11) queues its whole answer, a root
breaker hands out its whole output, and one morsel's operator output is uncapped; each is bounded only as
today's run is.

### 5.4 Order, and what each source must change

**The rule.** A streamed result comes out in the order the same query's materialised result has today:

- **A scan, filter or project pipeline** comes out in source position order, the order
  `CollectSink.combine` sorts by. For Parquet that is file order, then row group order, then the order
  within a row group. That is the order DuckDB gives with `preserve_insertion_order` on (its default), so
  the rule that results equal DuckDB's holds for the order too.
- **`ORDER BY`** comes out in the sort's order. The sort is a breaker (§5.6), so its output is complete
  before the first batch is handed out.
- **A grouped aggregate** has no specified group order today (`sink_group_agg.mojo`), and keeps none.

**How dispatches keep it.** Within a dispatch, the result sink sorts by position, as `combine` does.
Across dispatches, order holds if two things are true:

1. **Claims are monotone in position.** Every claim a later dispatch takes has a higher position than
   every claim of an earlier dispatch. That holds when each claim is the next unit, in position order,
   from one atomic cursor.
2. **No dispatch ends with a claim half done.** A worker is stopped only between claims, after it has
   drained the sub-morsels of the claim it holds (§5.2).

**Each kind of source the real builder serves** (`real_builder.mojo`, `build_source`), and what the third
pull request changes in it. The last pipeline is built once (§5.2), so no source is rebuilt or reseeded
between dispatches: each keeps its own cursor, as it does within one run today.

- **Parquet, local or remote** (`ParquetSource`). It can run in dispatches.
  - Its cursor is `rg_cursor`, advanced in `_claim` (`src/parquet_scan/parquet_source.mojo:551-572`,
    the `fetch_add` at `:565`). The limit goes there, as the compare-and-swap loop of §5.3.
  - The cursor-grain route hands out grains of a claim this cursor took (`_plain_claim` opens it after
    `_claim`), so it would need no limit of its own. A streamed run turns it off all the same (the third
    pull request), so that a claim stays the one unit the accounting counts.
  - The row-range split of a large row group has its own counter
    (`src/parquet_scan/parquet_source_subrg.mojo:297`), which `_next_morsel_claim` reaches before
    `_claim`. It is off by default (`subrg_mode = 0`, `parquet_source_options.mojo`), and a streamed run
    keeps it off until a later pull request puts the limit on that counter.
  - A streamed run builds the source with stride 1 (`forced_cursor_stride`, one claim per cursor move).
    When that option is set the claim order is ignored and the per-worker range cache stays empty
    (`parquet_source.mojo:423-425`). The real builder gives the source no options today, so the third
    pull request adds a parameter to both `build_parquet_source` (local) and `build_parquet_source_on`
    for it. The claim order (`claim_order`) and parked-morsel sharing (`share_parked`) are not used by
    the real builder today.
  - `next_morsel` returns `None` on a refusal without ending the worker, and the source answers
    `is_exhausted()`.
- **A table in memory, a breaker's output, a `UNION ALL`, and the whole-decoded CSV, JSONL and Iceberg
  files.** All of these are served by `BatchMorselSource` (through `BatchSource` and `SinkOutputSource`),
  which cuts its batch into morsels when it is built. They can run in dispatches.
  - Its cursor is the atomic slot index of its morsel array, with a per-worker range cache over it and an
    optional stealing mode (`batch_morsel_source.mojo:678-720`). The limit goes at the slot claim.
  - A streamed run uses stride 1, through a new option on `BatchMorselOptions` (the stride is the
    constant `_CURSOR_STRIDE` of 32, shrunk near the end). Its stealing mode is not used by the real
    builder.
  - Its contract today is single-use: after `None` "the scheduler must not call again". A streamed run
    changes that: `None` on a refusal means "ask again next dispatch", and `is_exhausted()` tells the two
    apart.
  - Its morsels are swapped out of the array as they are claimed, so a morsel handed out once is never
    handed out again. That is what the dispatches need, and it is why the source must live for the whole
    stream (§5.10): a published output is taken from `PublishedOutputs` once
    (`published_outputs.mojo:89-100`, a second take raises "was taken"), and a resident table is copied
    at each build.
- **A source whose cut refuses a column type.** The in-memory cut refuses list, map, struct, union, large
  string and large binary columns (§5.3). A last pipeline that would cut such a column fails today in a
  materialised run too. A root breaker's output is not cut today, because it is the answer, and so a
  stream hands it out uncut (§5.6).

Queueing in order then needs no window beyond the dispatch. The cost is one cursor move per claim instead
of the adaptive stride of up to 32 claims per move (`parquet_source_options.mojo`, `adaptive_stride`).
The throughput check (§5.3) measures that cost.

**An unordered stream**, handing out each claim as it finishes, is not offered (§12, decision 4).

### 5.5 LIMIT

Today a `LIMIT` without `ORDER BY` is exact in count, but not in which rows survive. With several
workers, whichever worker reached the shared budget first keeps its rows (`op_limit.mojo`), and the other
workers' scans keep running after the budget is spent (`src/pipeline_exec/README.md`, Known limits). A
limit that is not over a sort is lowered into the pipeline as an `OP_LIMIT` (`cut_limit.mojo`). Its row
budget is a `LimitBudget` made in `LimitShared` when the operator's shared parts are made, and
`build_source` drops the parts of an earlier run of the segment, so that "a plan run twice on one builder
spends a fresh limit each time" (`real_builder.mojo` header).

In a streamed run:

- **A limit that is the last operator of the root pipeline, in a run decided to stream,** is left out of
  the root segment's operators when the last pipeline is built: `open_sql` records an operator count one
  less than the plan's, and the limit's count, which the result sink takes (§5.2). The lowered plan
  itself is not changed. The lowering, the lowered plan's rendering and its goldens, and the plan wire do
  not change.
  - The result sink counts the rows it hands out in position order, and cuts the batch that crosses the
    count with the same function the limit operator cuts with today (`_slice_batch_first_n`,
    `src/column_kernels/batch_slice.mojo:28`, called at `op_limit.mojo:115`). That function copies the
    first rows of string, binary, large string, large binary, dictionary, boolean and fixed-width
    columns, and writes each at offset 0. It raises for list, struct, map, union and fixed-size binary
    columns (its last arm calls `element_size`, `compiler_helpers.mojo:3242-3265`). Today's limit
    operator meets the same raise whenever a limit crosses a morsel of such a column, so a stream fails
    exactly where today's run does.
  - **It stops the workers inside the dispatch, as today's limit does.** Today the limit operator reports
    `FINISHED` once its budget is spent, and each worker stops claiming (`op_limit.mojo:97-118`;
    `segment_task.mojo:124-125` and `:149-150`). So a `WHERE` with a `LIMIT` whose matches sit early in
    the file stops early. The result sink keeps the same stop: it counts, in one atomic counter shared
    with the source, the selected rows every worker has pushed into it since the run began, earlier
    dispatches included, in whatever order they arrive. Once that count reaches the limit, the source's
    claim step takes no new claim, so each worker's `next_morsel` returns `None` once it has drained the
    claim it holds, and `_work` returns, as it does today at the end of the input. The claims already
    taken are finished. Claims are taken in position order (§5.4), so every claim before the last one
    taken has been taken, and the first rows in position order are among the rows of the claims taken.
    The cut when it is queued then keeps exactly those. An error at a claim position after the one where
    the count is reached is discarded with that claim's rows, and the stream returns the rows up to the
    count and the end. An error at or before that position is returned after the batches before it
    (§5.7).
  - It then finishes the run: no further dispatch runs, and the stream's own thread runs `finalize`,
    returns from its frame and ends (§5.2, step 7). It cancels no token, so the batches already queued
    stay readable, and the reader then gets the end. So that `LIMIT` returns the first rows in file
    order, which DuckDB returns too, and reads no more than the claims that were already taken when the
    count was reached: at most one claim per worker beyond what today's run reads.
  - `LIMIT 0` builds the last pipeline, takes the empty answer's schema (§6.3), takes no claim, and ends.
- **A run that runs materialised keeps every limit of the plan.** It runs the plan's own lowered plan,
  whose limits are operators as today (§5.2). So `SELECT ... FROM a JOIN b ... LIMIT 10`, which runs
  materialised because its last pipeline has a probe, stops its workers early as it does today: the limit
  reports `FINISHED` and each worker stops claiming (`op_limit.mojo:97-118`,
  `segment_task.mojo:124-125`).
- **A limit with an operator above it in the same pipeline** stays an operator. The last pipeline is
  built once (§5.2), so its row budget is made once and is shared by every dispatch: the limit counts the
  rows of every dispatch, and stays exact in count, as today. The rows that survive depend on the
  schedule, as today. Today a worker that sees the limit report `FINISHED` stops claiming
  (`segment_task.mojo`, `_push` and `_work`), but in dispatches every dispatch starts every worker again.
  Each would take a claim, see the spent limit and return, until the source was exhausted, decoding the
  rest of the file for nothing. So after each dispatch the stream's own thread asks each limit's shared
  budget whether it is spent (`LimitBudget.taken() >= limit`, `op_limit.mojo`). Once one is, the stream's
  own thread runs no further dispatch: it pushes the tails of the operators above, runs `finalize` and
  ends the stream. That check is part of the second pull request.
- **A `LIMIT` over a sort** is the top-N breaker, as today.

The lowering cuts no limit offset outside a sort (`cut_limit.mojo`), so the result sink carries a count
only.

### 5.6 What does not stream by nature

A breaker finishes before its output exists: a sort, a top-N, a grouped or ungrouped aggregate, a
`DISTINCT`, a window, and a join's build side. When the last pipeline's input comes from one of them,
the stream waits for it:

- **The first `get_next` returns only after the breakers below have finished.** For
  `SELECT region, sum(x) FROM t GROUP BY region`, the whole scan and aggregation happen inside the first
  `get_next`. The aggregate is the root, so its output is handed out as the one batch it is (below).
  With a filter or projection above it, as in `SELECT * FROM (... GROUP BY region) WHERE ...`, the
  pipeline above reads the published output through the in-memory source and hands it out in dispatches.
- **Meanwhile** `komira_run_progress(run, &done, &total)` counts segments as today, and
  `komira_run_cancel(run)` stops the run at its next check, which is the next morsel inside a breaker's
  pipeline. A breaker's `combine`, sort or merge does not check the token today, so a cancel that lands
  there waits for it to finish.
- **Memory** for these queries is what §5.3's table lists for a breaker's output: the breaker's own peak
  while it runs, then its output and the output's cut into morsels, plus the bound for the batches handed
  out. The breaker's output stays uncharged, as today.
- **A root segment that is itself a breaker** (a final `ORDER BY` or aggregate, with no pipeline above
  it) has its output as the result today: "the root of the plan is a `SINK_COLLECT` unless its top node
  is itself a breaker whose output is the result" ([lowering_and_pipeline.md](lowering_and_pipeline.md)).
  In a streamed run the stream's own thread runs it as today, and sends its output, one batch, through
  the step before a batch is queued (§5.12) uncut. It is not put through the in-memory source, whose cut
  refuses some column types the breaker's output can hold (§5.4), and it is already in memory whole. The
  lowering does not change.

The Python and Node bindings pull the first batch inside `stream()` (§7.1), so for these queries
`stream()` waits for the breakers, as it waits today.

### 5.7 Errors after the first batch

**The rule.** An error while producing a claim is handed out after every batch from the claims before
it in position order, and before any batch from that claim or a later one. Where each claim yields one
batch, the error raised while producing, say, the 37th batch is returned by the 37th `get_next`, and not
before. Where a claim yields several batches, the count is of claims, not batches.

**How.** Today a worker's error cancels the segment. `SegmentRun.fail` records the first error in time
(`set_error_cas`) and calls `pipeline.cancel()`, which `should_stop()` reads, so the other workers drop
their morsels mid-way (`segment_task.mojo:74-82`). A streamed dispatch changes that:

- A worker's error records the failing claim's position and the error in a slot that keeps the **lowest
  position**, not the first in time, and refuses every further claim. It does not cancel the pipeline:
  `should_stop()` stays true only for the stream's token.
- The other workers finish the claims they hold, sub-morsels included, and take no more.
- An error in `next_morsel` itself (a decode error) is recorded at the claim the source was producing.
- Every claim before the failing one in position order was taken before it, because claims are monotone
  (§5.4). So when the dispatch ends, every one of them has finished. The result sink queues their
  batches, then the error. It discards every chunk from the failing claim and later ones, including any
  the failing claim pushed before it failed.
- When two workers fail in one dispatch, the error at the lower position wins. That is deterministic,
  where today's first error in time is not. The error costs at most one claim per worker of extra work.
- An error in the tails or in `finalize` comes after every claim.

A cancel is not an error at a position. It stops every worker at its next check, and the stream hands out
nothing more (§5.8).

**What the reader sees.**

- `get_next` returns an errno: `ENOMEM` for `MEMORY_BUDGET_EXCEEDED`, and `EIO` for every other engine
  error.
- `get_last_error` returns the text today's run calls put in the context's last error,
  `<CODE>: execute: <reason>`.
- The code and step are on the run handle (`komira_run_error_code`, `komira_run_error_step`, §6.3), so no
  binding parses the text.
- Every later `get_next` returns the same errno and text: a failed stream stays failed. The reader must
  still call `release`.

This replaces, for streamed runs only, the rule "no partial result" with a narrower one: **a stream never
hands out a batch after an error, and never ends normally after an error.** A reader that reads to the
end without an error has the whole answer. A reader that wants all or nothing reads everything before
using any of it, which is what `to_arrow()` does (§7.1).

### 5.8 Cancel and release

- **`komira_run_cancel(run)`** works from any thread, at any time, as today.
  - A `get_next` that is waiting for a dispatch or a breaker returns `ECANCELED` once the workers reach
    their next check (the next morsel, or the next chunk of an emitting operator).
  - `get_last_error` then returns
    `QUERY_CANCELLED: execute: pipeline_exec: the query was cancelled: the caller cancelled the run`,
    today's cancel text (`src/so/tests/c/abi_driver.c`).
  - A `get_next` after the cancel returns the same, without running anything.
  - A cancel after the end has been returned does nothing (§5.2).
  - A cancel of a stream nobody is reading ends its run within one of the 1 ms waits of its thread,
    freeing the run state, the thread, the files and the stream's place under the cap; only the queue
    waits for the next `get_next` or release (§5.10).
- **`release` before the end** ends the run. Release is called by the reader, never concurrently with
  `get_next` (the Arrow rule). Dispatches run only while a `get_next` waits for them, so when release is
  called the stream's own thread is parked between requests, and release never waits for a dispatch.
  (With the read-ahead of §5.1 a dispatch could be running, and release would then wait for the slowest
  claim in flight.) Release:
  - cancels the stream's child token (§5.2), so a breaker's spill files and the like see a cancel. It
    never cancels the run handle's own token: a cancel of the control is one-way and reaches "every run
    given this control, now or later" (`src/sdk_exec/run_control.mojo:11-12`, `:54-62`). So an early
    release, or a limit's end, leaves the caller's handle, every other stream opened with it, and every
    later call given it, as they were;
  - if the run is not yet over, tells the stream's own thread to stop. The stream's own thread returns
    from its frame, which frees what the frame holds (§5.2, step 7): the last pipeline (the source with
    its cursor, its copies and morsels, its open files and mappings, its prefetch buffers, and the
    operators' shared parts), the published outputs not yet consumed, the builder, the footer cache, the
    expression pool and the lowered plan. Release waits on the wake flag the stream's own thread sets as
    it ends (the thread is detached, §5.10), so when it returns the thread has ended and every one of
    those is freed. If the run is already over, the frame went and the thread ended then, and there is
    nothing to stop;
  - frees the queue of batches the reader did not take, and the error or the end. After a cancel or an
    error the queue was already freed, when the cancel or the error was returned (§5.2), because no batch
    in it can be handed out any more;
  - drops the stream's share of the run handle's control and of the shared engine (§5.10).
- **After release the source is read no more.** No dispatch can start, and the stream's own thread has
  ended. The Parquet source gives the operating system an advisory read-ahead hint for the next row group
  at the start of each claim, before decoding it (`_prefetch_next` at `parquet_source.mojo:800`, before
  `decode_claim` at `:801`; defined at `:749-763`). The hint is for the row group after the one just
  claimed, so the last allowed claim of each worker hints one row group beyond the limit. A hint asks the
  page cache to read ahead; the engine itself reads no byte of it.
- **Arrays already handed out** stay valid after release, as today: each owns its share of the buffers.
- **The run handle** may be freed while the stream is open, because the stream holds its own share of the
  handle's control. `komira_run_free`'s rule "only once no call given it is running" is unchanged:
  `komira_sql_open` has returned.

### 5.9 Many runs on one context

Today Python holds its session lock for the run call only, and reading a `Result` takes no lock
([python_package.md](python_package.md), "a `Result`'s batch reads take no lock"). So
`r1 = s.sql(a); r2 = s.sql(b); r1.to_arrow()` works, and so does reading `r1` on one thread while
`s.sql(b)` runs on another. Streamed results keep both.

**PROPOSED: a dispatch lock in the shared engine.** One dispatch at a time per dispatcher stays the
runtime's rule. Today nothing in libkomira needs a lock for it, because Python's session lock and Node's
session thread serialise every run. With streams, the threads of two streams, and a caller running
a materialised query, may each want the dispatcher, so a lock serialises them.

- **Where it is taken.** Every dispatch on a context's dispatcher comes from one place: `run_segment`'s
  `run_with_state` (`src/pipeline_exec/run_segment.mojo:115`), reached through
  `run_lowered_plan_with`'s `ctx.runtime.dispatcher()` (`src/sdk_exec/engine_execute.mojo:159`). No
  other code in `sdk_exec` or `so` takes the dispatcher. No sink is given a dispatcher: `combine` takes
  none (`morsel/morsel_sink.mojo`), and the sort sorts on the calling thread. The CSV reader and the
  column kernels take an optional dispatcher the real builder never gives. So the lock is taken in
  exactly three places, and any later code that dispatches inside a segment runs under the same lock:
  - around each `run_segment` call of a materialised run, covering its dispatch, tails, `combine`,
    `finalize`, `take_output` and the pool check. `run_segment` is called inside `pipeline_exec`'s
    `run_plan` (`run_plan.mojo:79`), generic over its dispatcher and its `SegmentBuilder`, while the lock
    belongs to the shared engine in `sdk_exec`. So `SegmentBuilder` gains two defaulted methods,
    `before_segment()` (which can raise `ECANCELED` while it waits) and `after_segment()`, which
    `run_plan` calls around each `run_segment`, `after_segment()` also when `run_segment` raises. Their
    defaults do nothing, so `FakeBuilder` and every test call of `run_plan` stay as they are. The lock's
    type lives in `pipeline_exec` (which already depends on `async_rt`, for its wait), the shared engine
    holds it by `ArcPointer`, and `RealBuilder` is given it and takes and drops it in the two methods;
  - around each breaker segment and the build of the last pipeline of a streamed run, on its thread;
  - around each dispatch of a streamed run, and around its tails and `finalize`, on its thread.
- **Who takes it.** Only streams' threads and callers' threads take it, never a worker. A worker blocking
  on its own runtime is the hazard [async_runtime.md](async_runtime.md) rules out.
- **Waiting for it.** Today's locks block on a futex word and no cancel wakes them (`async_rt/sync`,
  `async_mutex.mojo`: "`lock()` blocks the calling thread on `wait_on_address`"), and a cancellation
  token is an atomic flag with no waker (`token.mojo:134-170`). So the dispatch lock is waited on with
  `wait_on_address`'s timeout (`async_rt/runtime/wake_primitives.mojo:170-173`, `timeout_ns`) in steps of
  1 ms, re-reading the stream's token between slices. That is how the dispatch barrier already waits (1
  ms waits, [async_runtime.md](async_runtime.md)). A run waiting for the lock ends with `ECANCELED`
  within one step of a cancel. The wait watches a cancel flag, not memory, so it is no watchdog.
- **The lock is fair.** A stream read without pause asks for a dispatch as soon as its last one ends, so
  a lock that any waiter could take on release would let it take the lock again and again ahead of a
  `sql()` waiting on the same context. So the lock is a queue: a waiter takes a ticket, and the holder's
  unlock hands the lock to the waiter with the next ticket, never to whoever asks first. Each waiter has
  its own state, which moves by compare-and-swap between three values: waiting, granted and given up. An
  unlock moves the next waiter's state from waiting to granted; if it finds given up, it moves on to the
  waiter after. A waiter waits on its state in the steps of 1 ms above. A waiter that is cancelled moves
  its state from waiting to given up; if it finds granted, because the unlock got there first, it holds
  the lock, so it releases it at once, which hands it on. So a waiting `sql()` runs after the dispatch in
  progress and the waiters that took a ticket before it, and never behind a request made later.
- **The runtime goes inside the lock.** `dispatcher()` takes `mut self`
  (`async_rt/runtime/runtime.mojo:887`), so the worker runtime moves into the shared engine behind the
  dispatch lock, and a run reaches the dispatcher only by taking the lock. Its one call site in the
  engine, `run_lowered_plan_with`'s `ctx.runtime.dispatcher()` (`engine_execute.mojo:159`), no longer
  hands out a bare reference: it gives `run_plan` the lock's handle, and the dispatcher is borrowed only
  inside `before_segment`/`after_segment`, so it changes to take the lock. So do the tests that reach
  `EngineContext.runtime` directly; the first pull request lists each one it changes.
- **What a waiter waits for.** A run that wants the dispatcher waits for the dispatch or segment in
  progress. That is engine work, never a reader.

Consequences:

- **Two open streams on one context** interleave by dispatches. A third query, materialised, runs between
  their dispatches.
- **A run reads no mutable context state after open** (§5.2). So registering a table, adding a binding or
  starting another query while a stream is open does not change what the open stream reads. It reads the
  catalog as it was when it opened.
- **A file changed while a stream is open.** Today a run reads its files while it runs, and its answer
  usually no longer refers to them: the collect sink concatenates its chunks into new buffers. But an
  answer of one chunk is moved, not copied (`concat_record_batches_nway` returns a lone batch untouched,
  `arrow/concat.mojo:1239-1243`), so a one-chunk answer whose decoded columns borrow the mapping may
  still refer to the file today. A stream reads its files across many dispatches, while the caller reads,
  so the window in which a file can change under it is the run's whole life. What a reader would see
  without a rule:
  - **A local file truncated or rewritten in place.** Local scans read a private, read-only mapping of
    the file (`parquet/file_reader.mojo:375-392`, `:525-545`; `borrow_mmap_erased` hands out buffers that
    borrow it). Reading a page of a mapping past the file's new end raises `SIGBUS`, which ends the
    process: not an error, a crash. pandas' and pyarrow's `to_parquet` rewrite a file in place.
  - **A local file replaced by a rename,** as writers that write a temporary file and rename it do. The
    source still reads the old file through the mapping it holds, so the stream answers from the old
    file. That is safe and consistent, and today's run of the same query would finish too.
  - **A remote object replaced.** Later row groups are read at the offsets of the old footer from the new
    object: wrong rows, or a decode error.

  The rule makes each case safe, in three parts:
  - **Handed-out batches never refer to a mapping.** The step before a batch is queued copies the window
    of any column whose buffers still borrow a file mapping into heap memory before the batch is queued
    (§5.12, step 5). A buffer can tell whether it borrows a mapping
    (`SharedAlignedBuffer.is_mmap_backed()`,
    `byte_buffer/src/byte_buffer/shared_aligned_buffer.mojo:1029`). So once a batch is in the reader's
    hands, nothing the file does can reach it. That is stricter than today, where a one-chunk answer may
    still refer to the mapping, and for such answers the copy is a new cost.
  - **Each claim checks its local file first, by inode.** When the last pipeline is built, the source
    records each local file's device, inode, size and modification time. The local file system's verbs
    offer only `file_size` (`fs/local_fs.mojo:1019`), and the mapping closes its descriptor once mapped
    (`mmap_region.mojo:327-331`), but `byte_buffer` already has a stat by path, `FileIdentity.stat_path`
    (`byte_buffer/src/byte_buffer/file_identity.mojo:128`), which the footer cache uses. So the third
    pull request uses it, and adds no C call. Before it decodes a claim, the source stats the path:
    - the same inode with a different size or modification time means the file was rewritten in place,
      and the stream fails by name, as an error at that claim's position
      (`STREAM_SOURCE_CHANGED: <path>`);
    - a different inode, or no file at the path, means the file was replaced or removed. The old inode is
      intact under the held mapping, so the stream keeps reading it, as above;
    - a file that is not open yet, because no claim in it has been taken (§5.3), has no mapping holding
      its old version. So when it is opened, a different inode or size or modification time from the
      build's, or no file at the path, fails the stream by name, `STREAM_SOURCE_CHANGED: <path>`. The
      source stats the path again after it has mapped the file, so a file replaced between that stat and
      the open fails by name too, never read as the new file.

    The check is made only in a streamed run. A materialised run does not make it, so nothing changes for
    the old calls.
  - **Each claim reads a remote object only if it is still the object whose footer was read.** A session
    serves S3 and Azure only: its file system is `StoreFs`, which holds an `S3Fs` or an `AzureFs`
    (`src/so/store_fs.mojo:208-224`). S3 already pins one version per handle: an `S3FileHandle` keeps the
    ETag its first read answered, and every later read on it sends `If-Match` with it, so an object
    overwritten while a handle reads it raises "changed after this handle first read it" from the store's
    precondition error (`src/objectstore_s3/s3_fs.mojo`, header "ONE VERSION PER HANDLE", `_etag`,
    `_changed`). The design reuses that mechanism. Four gaps keep it from covering a stream today:
    - **The footer pins nothing.** The source reads each footer through the metadata cache by path
      (`get_or_parse_shared_via_fs`, `parquet/runtime_footer_cache.mojo:284`), whose read is
      `read_parquet_preamble`'s `fs.read_footer(path, window)` (`parquet/file_reader.mojo:157`, `:216`).
      `read_footer` takes a path, not a handle, so it pins nothing (the S3 header says so). S3's own
      footer answer carries the ETag (`_Footer.etag`), and `read_footer_of` reads a footer on a handle
      and pins it. So the third pull request makes the footer read return the tag its answer carried,
      beside the region, and the cache keeps the tag with the footer.
    - **A footer can take two requests.** On S3 the footer is one ranged request when it fits the
      speculative window, but a footer larger than the window takes a second, exact read
      (`read_parquet_preamble`, `parquet/file_reader.mojo:157` and `:214-216`; the S3 header says such a
      footer "may be two versions", `s3_fs.mojo:605`). On Azure every footer takes two:
      `AzureFs.read_footer` asks the blob's size with a HEAD, then reads the tail with a ranged GET
      (`azure_fs.mojo:487-520`, through `file_size`, `:694`, which keeps only the size and drops the
      HEAD's ETag), because Azure's range has no suffix form. So in a streamed run the second request
      carries the first answer's tag as `If-Match`, through one named route: a defaulted `FileSystem`
      method that reads a footer given a tag, `read_footer_matching(path, window, tag)`, which returns
      the region and the tag its answer carried. Its default ignores the tag and calls `read_footer`. S3
      implements it with its footer request's `If-Match` (`_footer`'s `if_match`, `s3_fs.mojo`); Azure
      implements it, and its `read_footer`, by keeping the HEAD's ETag from `AzureStore.head` instead of
      calling `file_size`, and sending it on the ranged GET; `StoreFs` forwards it.
      `read_parquet_preamble`'s second call (`file_reader.mojo:214-216`) passes the first answer's tag
      through it. A blob or object replaced between the two requests fails the precondition, and the
      stream fails by name before any claim. The footer's tag is the first answer's.
    - **Each worker pins its own version.** Each worker's reader is a clone with its own handle
      (`clone_reader_for_worker`, `parquet_scan/parquet_reader_factory.mojo:78`), so each pins whatever
      version its first read sees. In a streamed run the source gives every worker's handle the footer's
      tag before its first read, through a defaulted `FileSystem` method that pins a handle to a given
      tag (S3's handle already has the private `_pin`). So every column read of every worker sends
      `If-Match` with the footer's tag.
    - **Azure has no such code.** `AzureFs` gains the same: a handle that keeps a tag, `If-Match` on its
      ranged reads, and the same error. `AzureStore.head` already answers the ETag
      (`azure.mojo:398-427`), but `AzureFs` reads through `AzureStore.get_range` (`azure.mojo:429`,
      called from `azure_fs.mojo:409` for column reads and `:536` for the footer), which sends only a
      `Range` header. So the third pull request gives `AzureStore.get_range` an optional `If-Match` value
      and makes a precondition answer (412) its own error.

    A read whose precondition fails is mapped by the Parquet source, in a streamed run, to the stream's
    error at that claim's position: `STREAM_SOURCE_CHANGED: <url>`. `StoreFs` forwards the new methods. A
    file system that implements neither, such as a plain HTTP reader, keeps the defaults: the footer
    comes with no tag and pinning does nothing, so the stream reads that file unchecked, as today's run
    does. The test scheme's file system implements both, so the test of a replaced object can run. A
    materialised run keeps today's pinning, one version per handle.
  - **What is left.** A truncation in place that lands after a claim's check, before the dispatch's
    batches are copied when it is queued, can still fault, exactly as it can today while a materialised
    run reads the file. The mapping-backed buffers are read by the operators and held in the result sink
    until the dispatch ends, so that window is one dispatch. Today it is the whole run, and without the
    rule it would be the stream's whole life.

  Today the scan already reads footers again after lowering (komira-ai/komira#2024). A stream reads them
  once, when the last pipeline is built, and the check above compares each claim with what that read saw.
  - **Between open and the build.** The query is bound at open against each file's schema, and the last
    pipeline is built only at the first request, so a file can change in between. When the last pipeline
    is built, the source compares each file's footer, as read then, with the schema the query was bound
    against, by the same properties as the file-set comparison (§6.3). A file whose projected columns
    differ fails the stream by name, `STREAM_SOURCE_CHANGED: <path>`, at the first `get_next`, before any
    batch. A file that changed but kept its columns is read as it is at the build, and the checks above
    hold from then on.
- **A stream fed back into the engine** (`komira_register_arrow_stream`, removed 2027-01-01, given a komira stream, or
  Python's `register(name, result)`, removed 2026-12-29) is drained whole by the registering call into the registered table,
  as any registered stream is (`src/so/sources.mojo`). Its `get_next` calls ask its thread for
  dispatches, and the stream's own thread takes the dispatch lock per dispatch. The registering call
  holds the session (Python takes its session lock), but not the dispatch lock while it reads, so the two
  do not wait on each other.

The cost: a long breaker in one run holds back every other run on the context for its duration. That is
already the case today, since runs on one context are serialised.

### 5.10 What the stream owns, and why it has a thread

**The shared engine.** The stream must outlive the context. `komira_ctx_free` may come first today, and
§5 of [libkomira_run_abi.md](libkomira_run_abi.md) requires the stream to hold an `ArcPointer` on any
state it needs that `komira_ctx_free` tears down. A streamed run needs the worker runtime with its
dispatcher, the dispatch lock and the context's pool. These move into a shared engine held by
`ArcPointer`:

- The context holds one share, and each stream whose run is not yet over holds one, with or without a
  thread of its own (a stream that runs materialised needs the runtime and the dispatch lock for its
  first request). The stream drops its share when the run is over (§5.2, step 7), because a finished
  stream's queue needs no engine.
- `komira_ctx_free` drops the context's share.
- The shared engine, and with it the worker threads, stops when the last share is dropped: by the
  context, by the end of the last running stream's run, or by its release. So closing a session
  (`komira_ctx_free`, Python's `Session.close`) no longer stops the worker threads at once while a
  stream's run is still going: they stop when that run is over or released. A finished `Result` keeps no
  worker alive.
- The thread that drops the last share joins the worker threads, which are idle between dispatches. That
  thread is never a worker. It may be a garbage collector's: pyarrow releases an imported stream when the
  reader is collected, with the GIL held. No worker and no stream's thread ever needs the GIL, so that
  join cannot wait on it:
  - SQL does not call Python functions;
  - the plan door refuses a plan that carries a Python function today (`PLAN_WIRE_UDFS_DROPPED`, at
    decode, `src/so/sources.mojo:537-545`);
  - the UDF designs in this repository run a plan's Python functions in separate worker processes
    ([udf_python_worker.md](udf_python_worker.md)), so that stays true when plans carry them.
- The Node addon's finalizer hands the release to the session's native thread, rather than running it on
  the event loop.
- **Credentials.** The session's store reads with credentials fixed when the session was given them, and
  never refreshes them (`StaticCredsSource`, `src/so/store_fs.mojo:220`). A stream whose credentials
  expire mid-read fails at the claim that meets the expiry, with the store's error, at that claim's
  position. Today's finished answer cannot fail this way, which is one of the named cases of §6.3, and
  one reason results read whole by default (§12, decision 29).

**The stream's own thread.** The last pipeline must live for the whole stream, for two reasons the code
gives:

- **Some sources cannot be built twice.** A breaker's published output and a `UNION ALL`'s branches are
  taken from `PublishedOutputs` once (`real_builder.mojo:541`, `:552-566`; a second take raises). A
  resident table is deep-copied and cut into morsels at every build (`real_builder.mojo:520`), and a
  Parquet file set reads every file's schema when the source is built. A limit's row budget is made when
  the parts are made, and `build_source` drops the parts of an earlier run (`real_builder.mojo:451-452`),
  so a rebuild would give each dispatch a fresh budget.
- **The builder borrows.** `RealBuilder` holds the Parquet metadata cache and the expression pool as
  pointers with the origins of the frame that made them (`Pointer[ParquetMetadataCache, cache_o]`,
  `real_builder.mojo`, field `_cache`; made in `run_lowered_plan_with`'s frame,
  `engine_execute.mojo:116-121`). The Parquet source borrows them the same way (`build_parquet_source_on`
  takes `ref [cache_o] cache` and `ref [pool_o] pool`, `src/pipeline_exec/source_parquet.mojo`).

So the stream keeps one frame alive for its run's life: the frame of its thread. That frame holds
the cache, the pool, the builder, the published outputs and the last pipeline, exactly as
`run_lowered_plan_with`'s frame holds them for one call today. Nothing is rebuilt, nothing refers to
itself, and no pointer type appears in any public signature.

- **How it is made.** The stream's own thread is a plain operating-system thread, outside the worker
  runtime, started through `async_rt`'s own thread boundary, the one that starts its worker threads
  (`async_rt/runtime/pthread_worker.mojo`), with a second entry for a thread that is not a worker. Two
  other `pthread_create` boundaries exist: `async_api/spawn_drop.mojo`, which binds `pthread_create` and
  `pthread_detach` to drop a value on a thread of its own, and `fork_join/_pthread.mojo`, which is
  private to `fork_join`. `fork_join`'s header warns that two bindings of the call with different
  argument types can fail to compile, so the stream's own thread reuses `async_rt`'s binding shape rather
  than adding a fourth. The entry carries the boundary comment that says who owns and frees each pointer.
- **Its stack.** The entry sets the thread's stack size to 8 MiB. `pthread_worker.mojo` sets no stack
  attribute today, and its workers run only tasks, but the stream's own thread runs the segment driver, a
  source's build (a CSV file decoded whole) and a sort's combine, which today run on the caller's thread.
  The Node addon sets the same 8 MiB for the thread that runs the same calls, "the size of a main
  thread's under the usual 8 MiB stack limit, where the calls ran before they moved to this thread"
  (`SESSION_STACK_BYTES` in `node/komira_addon.h`, set in `ensure_thread` in `node/session_thread.c`). A platform whose default for a
  second thread is smaller then gives the stream's own thread what the caller's thread had.
- **What it does between dispatches.** It parks on a wake flag, holding no lock and no dispatch. A
  request from `get_next` or `get_schema`, a stop from release, or a cancel wakes it.
- **How it wakes.** The channel between the reader and the stream's own thread (§10, the fourth pull
  request) holds two 32-bit counters: a request count, which the reader increments, and an answer count,
  which the stream's own thread increments. Each side stores its counter, then calls
  `wake_one_by_address` on it (`async_rt/runtime/wake_primitives.mojo:131`). Each side waits with
  `wait_on_address` (`:170`) given the value it last saw, so the kernel puts it to sleep only if the
  counter still holds that value: a store made before the wait is never lost, and a wait never hangs on a
  wake that came first. The channel is held by `ArcPointer` by both the stream and the stream's own
  thread, so the last store of the stream's thread, its end flag, goes to memory that outlives the
  thread, and the stream frees the channel when it drops its share.
- **A cancel of an idle stream.** A cancellation token has no waker (`token.mojo:134-170`), so the parked
  thread of the stream waits in steps of 1 ms that re-read the stream's token, as the dispatch lock's
  wait does (§5.9). When it sees a cancel, it marks the run cancelled, returns from its frame, gives back
  its place under the cap and ends: the run state, the thread and the files are freed within one step of
  the cancel, with no `get_next` or release. The queue stays until the next `get_next` (which returns
  `ECANCELED` and frees it) or release. The cost is one wake per millisecond per parked running stream,
  at most eight per context.
- **After `fork`.** A child process inherits the stream's memory but not its threads, so the thread it
  would wait for does not exist there. The stream records its process id at open. A `get_next` or
  `get_schema` in another process returns `EIO` with `STREAM_USED_AFTER_FORK` without asking its thread,
  and a release there frees the child's copy of the queue only, never waiting on a thread.
- **When it ends.** When the run is over (the end queued, a limit reached, an error, a cancel, or a run
  materialised inside the stream done), it returns from its frame and ends, without waiting for release
  (§5.2, step 7). So only a stream that streams and whose run is still going has a thread; a stream
  that was decided at open to run materialised has none (§5.2, step 1).
- **Detached, so an ended thread holds nothing.** The thread is created detached, so its stack is freed
  when it ends and no one joins it. A thread that has ended but was not joined would otherwise keep its
  stack until joined. Release of a stream whose run is still going tells the stream's own thread to stop
  and waits on a wake flag the stream's own thread sets as the last thing it does before it ends; it does
  not join.
- **What it costs.** One parked thread per stream whose run is still going, its stack, every file's
  footer, and the files its outstanding claims are in, open and mapped, each with one reader per worker
  (§5.3, opened when its first claim is taken; today `factory.open` per file in `ParquetSource`'s
  constructor opens them all, `parquet/file_reader.mojo:379-392`). None of it is charged to the pool
  (§5.3).

**The cap on running streams.** Threads and mappings must be bounded by construction, as every queue is,
so a context allows at most **eight running streams** at once. A running stream is one with a thread of
its own: it was decided at open to stream, and its run is still going. A stream whose run is over (§5.2,
step 7), or that runs materialised without a thread of its own, holds no thread and no file, and does not
count.

- **How it is counted.** The shared engine keeps the number of running streams in one atomic counter.
  Open takes a place with a compare-and-swap that succeeds only while the count is below eight, before
  the stream's own thread is started; the stream's own thread gives the place back as the last thing
  before it sets its end flag (§5.10, "How it wakes"). So two opens on two threads cannot both take the
  eighth place. If the thread cannot be started, open gives the place back before it returns the error,
  and if open fails after the thread has started, it stops the thread and waits for its end flag; the
  thread's own give-back is then the only one, and open does not give the place back again.
- **What is not counted.** A stream decided at open to run materialised starts no thread and takes no
  place, so their number is not capped. Each holds a share of the shared engine and the plan's data
  shared by `ArcPointer` until its first `get_next` has run it, and then only its queue, as today's
  `Result` holds its answer.
- **What a ninth open does.** It is refused by name: `komira_sql_open` and `komira_plan_open` return -3,
  with `STREAM_LIMIT_REACHED: eight streams on this context are still running` in the context's last
  error, and `*out` untouched. Python's and Node's `stream()` raise it as a `KomiraError`. Waiting for a
  place could deadlock a caller that holds the other eight unread. Refusing fails no query that works
  today: a stream is asked for, `sql()` takes no place, and the caller who gets the refusal can run the
  same query whole with `sql()` and get today's answer at today's memory. `stream()`'s docstring says so.
  A shape that runs materialised inside the stream (§5.11) takes no place when it is decided at open, and
  is then never refused by the cap; one found when the last pipeline is built already holds its place.
- **What that bounds.** Per context, at most eight parked streams' threads, and at most eight times the
  limit on claims plus one files open and mapped, each with one reader per worker, whatever the globs.
  Every context also has its worker threads, as today. Several contexts each have their own cap.
- **Why eight.** A context runs one query at a time and reads its results on few threads. Eight lets a
  caller interleave several streams, while keeping a program that holds many unread results far from the
  thread, process and memory-mapping limits (`vm.max_map_count`). It is fixed by the engine, as the
  limits on reading ahead are (§12, decision 3).
- **Results read whole by default** (§12, decision 29), so only the streams a caller asks for count, and
  the cap is reached only by a caller who holds eight unfinished streams at once.
- **What eight streams hold together.** Each holds at most as many claims as the limit on claims allows.
  Their bytes share one limit on bytes, at most half the memory budget for the context (§5.3), so eight
  streams together hold no more than one stream may, beyond one claim each and the claims' excess.
- **What it is not.** It is not a read-ahead thread: it runs a dispatch only when a reader asks (§5.1).

Not chosen: owning the built last pipeline in the `StreamedRun` value itself, rebuilt or not. A struct
that owned the cache and pool and also a builder borrowing them would refer to itself. That is not
expressible with the origins the Mojo rules allow (no pointer type in a public signature, no wildcard
origins). Changing the builder and the Parquet source to hold the cache and pool by shared ownership
(`ArcPointer`) instead of a borrow would avoid the thread. That change is larger, across
`pipeline_exec`'s and `parquet_scan`'s generic parameters and their tests. It stays open as later work if
a thread per open stream proves costly.

### 5.11 What streams, what runs materialised inside the stream, and what runs inside open

`komira_sql_open` and `komira_plan_open` accept every statement the materialised calls accept. Each
statement is one of three kinds.

**A statement with effects runs to completion inside open.** That is `COPY ... TO`, and through the plan
door a plan with a write target (the pandas `to_*` and polars `sink_*` writers). For these, open does
exactly what `komira_sql_stream_run` did until 2027-01-01, on the caller's thread:

- It runs the statement, writing the file all or nothing, before the call returns.
- Its errors are the call's status, with the code and step in the context's last error and on the run
  handle.
- A cancel through the run handle stops it, as today.
- Only then does it fill `*out`, with a stream of its one `Count` row.

So whether the file is written never depends on the caller reading the stream. A caller that opens a
`COPY` and releases the stream unread has the file, and a failure is reported by the open call itself.
When streamed writes land (§8, the writes pull request), the write streams inside the engine, still
within open. Writes are the one kind of statement whose open call does not return before the work is
done.

**A query whose shape cannot stream yet is run materialised inside the stream.**

- A shape decided at open (a join probe) has no thread of its own. Its first `get_next`, on the reader's
  thread, runs the plan's own lowered plan, its limits included (§5.5), exactly as
  `run_lowered_plan_with` does today, under the dispatch lock (§5.2, `get_next`). A shape found when the
  last pipeline is built (a file set whose files disagree) is already on its thread, which runs the root
  segment whole. Either way the batches go through the same step before queueing as streamed batches
  (§5.12), are queued, and the stream hands them out.
- Its memory is today's, and its errors come from that first call.
- The SDK reads such a stream like any other: Python's `stream()` pulls the first batch, which runs the
  whole query, and the rest of the `Result` reads from memory. Node does the same. So the result reaches
  the SDK computed whole, as it does today.

**When the choice is made.** Every reason to run materialised that the plan shows is decided at open,
before anything runs. In the first five pull requests there are two: a join probe in the last pipeline,
and a lowered plan whose result segment is not last or does not have every other segment among its
ancestors (§10, the second pull request). One reason can show only when the last pipeline is built: a
Parquet file set whose files disagree on a column (§6.3). A Parquet last pipeline has nothing below it
but join builds: the optimizer turns subqueries into joins, an `IN` over a subquery becomes a semi-join
probe, and a shared subplan cut as a breaker is read through `SOURCE_SINK_OUTPUT`, not Parquet. A probe
is decided at open, so a last pipeline that reaches its build has no join builds below it, and nothing
has run before the build. The stream's own thread drops it, and runs the root segment whole through the
same builder, with the plan's full operator list, as `run_segment` runs it today. The progress counter is
started once, at the first request (`RunProgress.start`, `run_plan.mojo:64`, which adds to the total),
and the fall-back does not start it again; it counts the root segment when it finishes (`:85`). The cost
is the footers read twice, never the answer.

**A result whose columns depend on its data** has no schema before it runs: a pivot, whose column names
are values in the data, is one. Such a query is run in two parts. The first part's result, the values
that become columns, returns to the SDK. The SDK then builds the second part, whose columns are now
known, and runs it, and the second part streams like any other query. The plan has no node for such a
query: `get_dummies`, `stack`, `unstack`, `explode` and `transpose` are refused with "the plan has no
node for it" ([dataframe_surface_verbs.md](dataframe_surface_verbs.md)), and the pivot verbs that are
built (`pivot`, `pivot_table`, `crosstab` and `LazyFrame.pivot`) learn their columns before they build the
plan ([schema_deciding_breaker.md](schema_deciding_breaker.md)). So no plan has such a shape. A result with a nested column is not one of them: it streams like any other, and its child
types come from the first batch (§6.3).

**Every other query streams.** After the first five pull requests, that is the last pipeline over a
Parquet file set, a table in memory, a breaker's output, a `UNION ALL`, or a whole-decoded CSV, JSONL or
Iceberg file, through filters, projections and limits.

So no binding needs a fallback of its own, and no statement is left undone through the open call. No
statement that works today fails through it either, except in the named cases §6.3 lists ("What the
promise covers"). The shapes below are the ones that do not stream fully in the first five pull requests:

| shape | what happens | streams fully from |
|---|---|---|
| a CSV source in the last pipeline | the file is decoded whole when the last pipeline is built (§3), then handed out in dispatches | the CSV pull request, which claims byte ranges |
| a JSONL or Iceberg source in the last pipeline | the same | a later pull request |
| `UNION ALL` | each branch is its own segment, run whole and published, then concatenated into one batch when the last pipeline is built (`cut_union.mojo`, `real_builder.mojo:552-566`); the concatenated batch is then read in dispatches | a later pull request, when branches stream into the union |
| a join probe in the last pipeline | runs materialised inside the stream, its limits kept: one claim's output is not bounded (§5.3) | a later pull request |
| a Parquet file set whose files disagree on a projected column's decimal precision or scale, timestamp unit or zone, width hint, presence, list item name, struct field order, or nested child type | runs materialised inside the stream, decided when the last pipeline is built (§6.3) | not planned: the files themselves disagree |

The test of each materialised row asserts that the answer equals the materialised one, and that the
source's claims before the first batch are all of them, which is what "materialised" means. The test of
each row that streams after a whole decode asserts that the answer equals the materialised one, and that
the source takes no more claims than the limit on claims before the first batch.

### 5.12 Before a batch is queued

Every batch a stream hands out goes through one step in the result sink, in this order:

1. **Order.** The dispatch's chunks are sorted by position (§5.4).
2. **Selection.** A selection mask is materialised where one is present. For a streamed dispatch this is
   already done: `CollectSink.consume` materialises a morsel's mask before it keeps the chunk
   (`sink_collect.mojo:100`). So the step does it only for the batches of a root breaker and of a run
   materialised inside the stream, as `arrow_result` does today.
3. **Limit.** A trailing `LIMIT` (§5.5) cuts the batch that crosses its count, with
   `_slice_batch_first_n`, the function the limit operator uses today. The cut batch has every column at
   offset 0.
4. **Schema.** The batch is checked against the stream's schema, and conformed where it can be (§6.3).
5. **Offsets.** Which columns of a handed-out batch can start at a non-zero offset:
   - The morsel split leaves only non-nullable fixed-width and dictionary columns at a non-zero offset,
     as zero-copy views (`morsel.mojo:838-841`, `Column.supports_zero_copy_slice`,
     `src/arrow/src/arrow/column.mojo:634-660`). It gives strings, binaries, booleans and nullable fixed-width
     columns offset 0: strings get rebased offsets (`morsel.mojo:863`), and the rest are copied (`:975`).
   - It refuses nested, large string and large binary columns outright (§5.3), so a cut morsel never
     holds one. Such a column reaches the step before queueing only uncut:
     - in a root breaker's output (§5.6);
     - in a run materialised (§5.11);
     - in a decoded Parquet row group of at most one morsel's rows, which the source hands out whole. For
       Parquet that size is the segment's own `morsel_rows`, which the morsel sizing policy sets per host
       and row width (`morsel_sizing_policy.mojo`; 0 means one row group per morsel). It is not
       `DEFAULT_MORSEL_ROWS`, which applies to the other sources (`real_builder.mojo:455-507`).

     A larger row group is cut by `split_and_stash_first` (`parquet_source_emit.mojo:99`), which uses
     the same split and so refuses those columns today, in a materialised run as in a stream.
   - The exporter exports fixed-width and dictionary-index columns at their offset
     (`src/arrow_ipc/c_data_stream.mojo:1448`). So a column at a non-zero offset of any other type, at
     any depth, is not expected. Should one appear, the step copies it to offset 0 and counts the copy
     before it is made, so the bound covers it.
   - **A column whose buffers borrow a file mapping has its window copied.** A local Parquet read hands
     out buffers that borrow the file's mapping (`borrow_mmap_erased`,
     `parquet/file_reader.mojo:538-542`). Whether a decoded column can still alias such a buffer cannot
     be read from the decoder's code alone. So the step does not depend on the answer:
     - for each column whose data, offsets, validity or dictionary buffer borrows a mapping
       (`is_mmap_backed()`), the step copies the column's window, its `offset` to `offset + length`, into
       fresh buffers at offset 0, rebasing string offsets and validity, and recursing into children;
     - a buffer shared whole, such as a dictionary's values, is copied once per distinct buffer, not once
       per morsel.

     A morsel's column is a slice that shares the whole buffer (`Column.slice`,
     `src/arrow/src/arrow/column.mojo:662-716`), so copying the buffer instead of the window would copy the whole
     column chunk once per morsel. The copy is counted (§5.3). The file-change rule (§5.9) depends on
     this, and `a_mapping_backed_column_has_its_window_copied_at_hand_out` (§9.2) shows the copy is made.
6. **Export check.** The batch is checked as `check_record_batch_stream` checks every batch of a
   materialised answer today (`src/arrow_ipc/c_data_stream_check.mojo:47-103`):
   - Every array is built and released, and every dictionary column is checked against its field
     (`_check_dictionary_export`).
   - That check builds each array from its column alone and compares no other type property with the
     field (`c_data_stream.mojo:1615-1700`). So it is step 4, not this step, that guards against a batch
     whose types differ from the stream's schema.
   - The function also builds the stream's schema on every call (`:102-103`), so the second pull request
     splits out a per-batch check that does only the per-batch part, and the stream's schema is built
     once.
   - A batch that fails is not queued, and its error becomes the stream's error at that batch (§6.3). So
     a queued batch always exports, and `get_next` never fails while building an array.
7. **Queue.** A batch of no rows is dropped here, never queued. The old calls never go through this
   step, and keep their one batch of no rows for an empty answer (§6.5).

The step runs for every path of a stream: the batches of a streamed dispatch, a root breaker's output,
and the batches of a run materialised inside the stream (§5.11). The one `Count` row a statement with
effects answers is built by the open call itself and is not sent through it.

**Small batches.** A selective filter leaves small batches, one per morsel, and the step does not
coalesce them in the first five pull requests. The fifth pull request measures batches handed out per
second, and the cost of pyarrow's `to_arrow` over them, on a filter that keeps 1% of a 64-row-group file.
Coalescing is added if that measurement shows the per-batch cost matters.

**The importer.** The Arrow importer refuses every array with a non-zero offset (`_import_column`,
`c_data_stream.mojo:1821-1825`), and the batch import calls it for every top-level column (`:2860`). A
komira stream registered back into komira (`komira_register_arrow_stream`, removed 2027-01-01, or Python's
`register(name, result)`, removed 2026-12-29) would meet that refusal for every zero-copy fixed-width morsel, and so would a
foreign stream such as a pyarrow slice.

The importer copies by design: it "copies all buffer bytes" (`c_data_stream.mojo:1794-1795`), taking
`length` elements from the start of each buffer (`:2450-2470`). So the third pull request changes the
copy, not the copying:

- it takes an array at any offset, of every type, and copies only its window;
- for a fixed-width or dictionary-index buffer, the window is `length` elements from
  `base + offset * width`;
- for a variable-length array, it is the offsets from `offset` to `offset + length`, rebased to start at
  0, and the payload bytes they cover;
- the validity bitmap is rebased to offset 0 in the same copy, so nulls stay at their rows;
- children of a nested array take their own offsets the same way.

The copy is no larger than today's for an array at offset 0, and it copies the window rather than `offset
+ length` elements. Keeping the offset instead would copy each morsel's whole prefix, quadratic over the
morsels of one column. Copying when it is queued instead would copy the zero-copy slices of every query,
a cost on the common path that the throughput check would carry.
## 6. The C interface

### 6.1 One shape, new calls

The result stays an Arrow C stream (`struct ArrowArrayStream`), allocated by the caller and filled by
libkomira. That is the one shape every Arrow consumer imports: pyarrow, Arrow C++, arrow-rs, DuckDB,
polars, ADBC. Only when it is produced changes. Four rows are added, in the golden's form
(`symbol<TAB>return<TAB>arguments<TAB>since`, `src/so/abi/komira.tsv`):

```text
version	1.13
komira_run_error_code	Int32	Handle,Pointer[UInt8],UInt64,Pointer[UInt64]	1.12
komira_run_error_step	Int32	Handle	1.12
komira_sql_open	Int32	Handle,CStr,Handle,ArrowStream	1.12
komira_plan_open	Int32	Handle,ConstBytes,UInt64,Handle,ArrowStream	1.13
```

`main`'s golden is at 2.0 (a new major is a new baseline, with `komira_udf_runtime_set` among its calls), so the next free minor is 2.1. The minors shown
are examples: each change takes the next minor at the time it lands (§6.6).

```c
int32_t komira_sql_open(komira_handle ctx, const char *sql, komira_handle run,
                        struct ArrowArrayStream *out);
int32_t komira_plan_open(komira_handle ctx, const uint8_t *plan, uint64_t plan_len,
                         komira_handle run, struct ArrowArrayStream *out);
int32_t komira_run_error_code(komira_handle run, uint8_t *buf, uint64_t cap, uint64_t *needed);
int32_t komira_run_error_step(komira_handle run);
```

No existing row changes, and no constant or status code is added. The errno values the stream returns
come from a C shim, as today (platform constants come from a C shim, never from literals).

**Why new calls, and not new behaviour behind the old ones.** Each of these reasons alone would break a
binding that is already shipped:

1. **The status contract.** A binding of `komira_sql_stream` (removed 2027-01-01) learned of an execution error from the
   call's status, with the code and step in `komira_last_error_code` and `komira_last_error_step`. A
   stream that returns `KOMIRA_OK` and fails later would turn every such error into an errno from
   `get_next`, which the shipped Python and Node packages do not expect. Python would raise a pyarrow
   `OSError` from a read instead of a `KomiraError` from `sql()`, and both would lose the code and step.
   That is a silent re-meaning of a shipped call, which the rule that a shipped call or format changes
   only by addition rules out.
2. **The plan door's run handle ends with the call.** `komira_plan_stream` cannot be cancelled, and
   `komira_plan_stream_run` (ABI 1.12) is cancelled only while the call runs; a stream that runs after
   the call returns needs a cancel that does not depend on reading it.
3. **Lifetime.** A materialised stream holds batches and nothing else. A streamed one holds a share of
   the shared engine and of a run. A caller that relied on the old calls finishing their work before they
   returned (for example, timing a query by the call) keeps that.

Not chosen: **a handle of our own** with `next`, `cancel` and `progress` calls. The run handle already is
the cancel and progress half, and the Arrow stream already is the `next` half. A third type would be a
second way to read a result, and no consumer could import it.

### 6.2 What `komira_*_open` does

The order of checks is that of `komira_sql_stream_run` (removed 2027-01-01):

1. A NULL `ctx` returns -1.
2. The context's last error is cleared.
3. A NULL `sql`, `plan` or `out` returns -2. A NULL `run` is allowed: the stream then has no out-of-band
   cancel and no structured late error, and release is still a cancel.
4. The length checks of today's calls (-5).
5. Parse, bind, optimise and lower. A refusal returns -3 (or -6 if `run` was already cancelled), with the
   code, step and text in the context's last error, exactly as today. `*out` is untouched.
6. A statement with effects (`COPY ... TO`, a plan with a write target) runs to completion here, as
   `komira_sql_stream_run` ran it until 2027-01-01 (§5.11). Its refusal or failure is the call's status, and `*out`
   is untouched. On success `*out` is a stream of its one `Count` row.
7. Any other statement is marked streamed or materialised (§5.11). A streamed one takes a place under the
   cap of §5.10 and has its thread started; with eight streams already running, the call returns
   -3 with `STREAM_LIMIT_REACHED`, and `*out` is untouched. A materialised one takes no place and starts
   no thread.
8. `*out` is filled, and the call returns `KOMIRA_OK`. **For a query, no file has been opened.**

Today's calls refuse, before `*out` is written, a result column whose type the exporter cannot carry,
because they check the finished answer (`check_record_batch_stream`). An open call has no schema yet: the
schema exists once the first batch exists, or, for an empty answer, once the last pipeline is built
(§6.3). So that refusal moves to the first `get_schema` or `get_next` (§6.3).

### 6.3 The stream's callbacks, its schema, and the run's error

| callback | before the first batch | while reading | after the end, an error or a cancel |
|---|---|---|---|
| `get_schema` | asks the stream's own thread for the first batch, as `get_next` would, and keeps that batch for the first `get_next`; returns the stream's schema (below). For a result run materialised, that runs the query (§5.11) | the same schema | the schema, if one was settled; if the first batch failed or was cancelled before a schema was settled, the same errno as `get_next` |
| `get_next` | asks the stream's own thread for dispatches of the last pipeline until a batch, the end or an error (§5.2) | the next held batch, or more dispatches | at the end: 0 and a released array, every time. After an error: `ENOMEM` or `EIO`, every time. After a cancel: `ECANCELED`, every time |
| `get_last_error` | NULL | NULL | the text of the error or cancel, valid until the next callback or `release` |
| `release` | ends the run and waits for its thread to end, freeing everything (§5.8) | the same | frees what is left; idempotent |

For a statement with effects, the work is done by the open call, so the stream holds only its one `Count`
row, already computed: `get_next` returns that row, then the end, and `release` frees it (§5.11).

**The stream's schema.** Today the stream's schema is the first batch's
(`src/sdk_exec/arrow_result.mojo:73`, `schema = batches[0].schema.copy()`), which is also the
concatenation's (`concat_record_batches_nway` takes `batches[0].schema`, `arrow/concat.mojo`). The
lowered plan carries no schema (`src/lowering/lowered_plan.mojo`: segments, parameters, the result
segment's id). A streamed run keeps today's rule, with one change:

- **It is the first batch's schema, with every field nullable.** The first `get_schema` or `get_next`
  runs the breakers, builds the last pipeline, and runs dispatches of the last pipeline until the first
  batch exists or the end
  (§5.2). The stream's schema is then that batch's schema, with every field marked nullable.
  - A schema taken from the first batch cannot disagree with it. Nothing has been handed out before it is
    settled, the schema included.
  - It costs `get_schema` the first dispatch of the last pipeline. Python and Node pull the first batch
    inside `stream()` anyway
    (§7), so for them nothing changes.
  - A nested column's child types come from that batch, as today's export builds them
    (`_build_record_batch_schema(schema, batches[0])`, `c_data_stream.mojo:2880-2903`). So a result with
    a nested column streams like any other.
- **Nullability.** Every field nullable is the one way a streamed schema differs from today's. Today a
  field's nullability is the first batch's. A later batch of a stream can carry a null where the first
  batch had none: the union merges validity, and outer joins and aggregates can make nulls. A schema that
  said otherwise would make such a query fail when its first null arrived. Every field nullable is always
  true of the batches, and every Arrow reader accepts it. The old calls keep today's rule (§6.5).
- **An empty answer.** With no batch, the stream's schema is the one the engine derives for an empty
  answer today, with every field nullable:
  - for a last pipeline whose sink is a collect, a sort or a top-N, `RealBuilder._result_schema`
    (`real_builder.mojo:637`, `:698`, `:718`; it is what `CollectSink` answers an empty result with);
  - for a root aggregate or window, the output schema the plan declares in the sink's data
    (`sink_agg.mojo:273`, `sink_window.mojo:88-99`).

  It is turned into the Arrow schema exactly as today's: today an empty answer is one batch of no rows
  (`so/sources.mojo`, `sql_result`), which the sink builds with `empty_batch_like_schema`
  (`CollectSink.take_output`, `sink_collect.mojo:136-141`; `sink_window.mojo:252`;
  `column_kernels/compiler_helpers.mojo:1227`), and the export builds the schema from that batch as its
  sample (`c_data_stream.mojo:2885-2903`). The stream builds the same batch of no rows and gives it to
  the same schema builder, without handing it out. So an empty answer with a nested column gets whatever
  schema today's gives it, or the refusal today's gives it, and never a different one. A test runs an
  empty nested result through the old and the new path and asserts the two agree. Where today's engine
  cannot build the derived schema at all (`_result_schema` returns none through a bare `except`, and
  `CollectSink` raises when there are no rows and no schema), the stream fails the same way.
- **A root breaker** (a final sort or aggregate, handed out as one batch, §5.6) follows the same rule:
  its schema is its one batch's, with every field nullable, or its sink's schema when it is empty.
- **Every later batch must agree with it.** The type, the string and binary width, the decimal precision
  and scale, the timestamp unit and zone, dictionary or not, and list item names and struct field order
  must be the same in the schema and in every later batch. The step before a batch is queued (§5.12,
  step 4):
  - converts a string or binary column whose width differs from the schema's, in either direction. A
    later batch the engine promoted to the large form, where the schema says the plain form, is narrowed
    back, and split into batches that each fit a 32-bit offset when its data does not. A plain later
    batch under a schema the first batch made large is widened. `RecordBatchBuilder.build` widens a
    schema to match a wide column and refuses the reverse (`arrow/record_batch.mojo:261-320`). So both
    conversions, and the split, are new code, listed in the second pull request. The copies they make
    are counted
    as the batch's bytes (§5.3);
  - needs nothing for nullability, since every field is nullable;
  - refuses any other difference by name at that batch
    (`STREAM_BATCH_TYPE_DIVERGED: <column>: <what differs>`, as `EIO` from that batch's `get_next`),
    rather than export a batch its schema misdescribes. The export check does not compare types (§5.12,
    step 6), so this is the only guard.
- **A file set whose files disagree.** The one known way a later batch can disagree is a Parquet file set
  whose files differ on a column. The source takes each field from the first file that holds the column
  (`parquet_source.mojo:596-628`). It checks only the Arrow type's tag across files
  (`parquet/parquet_source_helpers.mojo:279-322`), while the decimal precision and scale and the
  timestamp zone are properties of the field (`arrow/schema.mojo:1010-1022`). It builds a missing
  column's nulls from the tag alone (`parquet_source_helpers.mojo:388-389`,
  `_build_typed_all_null_column`). A nested column's list item name, its struct field order and its child
  types are properties of the field too, and files written by different writers differ on exactly these
  (a list's item called `item` in one and `element` in another). So a batch from a later file could
  disagree with the schema from the first after earlier batches were handed out. The source has every
  file's footer when the last pipeline is built (§5.3). So the build compares each projected column's
  properties across all files (a column the query does not read cannot reach a batch, so a difference
  there does not matter): decimal precision and scale, timestamp unit and zone, width hint, presence, and
  for a nested column its item names, its field order and its child types, at every depth. Any difference
  makes the run fall back to materialised before any claim (§5.11). Today's run concatenates such files
  under the first file's schema, and the fall-back is that run.
- **What the promise covers.** This is the one place the promise is stated; §5.11, §10 and §12 refer to
  it. A query that works today and is run as a stream fails only in these named cases, and in no other:
  - **A stream outlives its run.** A stream read after its local file was rewritten in place, or only had
    its modification time changed, or after its remote object was replaced, fails with
    `STREAM_SOURCE_CHANGED` (§5.9). A stream read after its S3 or Azure credentials expired fails with
    the store's refusal (the session's store never refreshes them, `src/so/store_fs.mojo:220`). Today's
    finished answer cannot fail this way. This is why results read whole by default (§12, decision 29):
    only a caller who asked for a stream meets these cases, and `sql()` meets none.
  - **A later batch disagrees with the first for a reason nothing above can see.** The first batch
    defines the schema, the files are compared before any claim, and width differences are converted in
    both directions. What is left would be an engine defect, and it fails by name at that batch.

  A `stream()` that the cap on running streams (§5.10) refuses is not a query that works today: it is
  refused by name at open, and `sql()` answers the same query as today.

  A pull request of its own, after the fourth and before the fifth, looks for the later-batch case on
  real queries: a Mojo runner in `src/sdk_exec/tests` reads every case of the SQL conformance corpus
  (`src/tests/conformance/komira_sql_conformance/cases/`). It registers each case's tables twice: from
  Parquet files, as the corpus's existing runner does, and as resident tables in memory, so that both
  kinds of source are swept. The corpus's tables are written as one Parquet file per table, by DuckDB's
  `COPY` (`src/tests/conformance/komira_sql_conformance/README.md`, "The tables as Parquet"), and are
  small, so each is one row group and one claim. Small morsels alone would give several batches from one
  claim in one dispatch, which never reaches a row group, or a file, decoded after another. So the runner
  writes each case's tables again for the sweep, with row groups of 1,024 rows split across several
  files, and forces the smallest morsel size the sizing policy allows (1,024 rows) and, through a test
  hook, a limit on claims of one. Every case with more than 1,024 rows then yields several batches from
  several row groups and files over several dispatches. It runs every query streamed and materialised,
  and asserts that every streamed batch agrees with the stream's schema and that the two answers are
  equal: in order for an `-- order: query` case, and as multisets of rows for an `-- order: rows` case.
  The existing runner belongs to the TypeScript package and cannot stream before the Python and Node pull
  request. The corpus has 6,481 cases (`git ls-tree` of its `cases/` at `main`), so the sweep is about
  26,000 runs: streamed and materialised, from Parquet and from resident tables. It is split into 32 test
  targets by the case's path, each a few hundred cases, so the farm runs them side by side. A case the
  sweep finds disagreeing is fixed in the engine when the fix is small; otherwise it goes on a list in
  the runner of cases that run materialised by a named reason, with an issue for each, so it lands with
  every known disagreement either fixed or run whole, and the fifth pull request, which lets C callers
  stream, waits for it. The fourth lands without it, since nothing outside the engine's tests can stream
  before the fifth.
- **What the sweep cannot cover.** It cannot cover data the corpus does not have: file sets from several
  writers (which the build's comparison covers instead), answers of fewer than 1,024 rows (which are one
  batch, so cannot disagree with themselves), and engine paths no corpus case reaches. A later batch that
  disagrees on such a path is the residual of the promise: it fails by name at that batch, after the
  batches before it were handed out.

**Export refusals.** Today `check_record_batch_stream` builds every array of every batch before the call
returns, so `get_next` never fails while building one (`c_data_stream_check.mojo:47-103`). A streamed run
cannot check batches that do not exist yet. Where each refusal goes now:

| refusal | today | streamed |
|---|---|---|
| a column type the exporter cannot carry (for example run-end encoded) | the call, -3 | the first `get_schema` or `get_next`, `EIO` |
| a dictionary column with numeric values, a dictionary-encoded child of a nested column | the call, -3 | the `get_next` of the first batch that has it, `EIO`, from the export check made before it is queued (§5.12, step 6) |
| a dictionary column under a string field, or an index width that disagrees with the field | cannot happen: the field is the batch's own | cannot happen for the first batch, for the same reason; a later batch whose column differs from the first batch's is refused by the schema step as a divergence |
| a column at a non-zero offset the exporter refuses | cannot happen (one concatenated batch) | cannot happen: the step before a batch is queued copies it first (§5.12, step 5) |

Every refusal in the first two rows is one today's call also makes, so none of them fails a query that
works today. A query that fails today now fails at a read instead of at the call. Python and Node pull
the first batch inside `stream()` (§7), so for them it still fails at `stream()`, unless the first such
batch comes later. A queued batch has met the export check, so `get_next` never fails while building an
array.

**The run's error.**

- **`komira_run_error_code(run, buf, cap, &needed)`** writes the failed run's code (for example
  `MEMORY_BUDGET_EXCEEDED`, `QUERY_CANCELLED`) in the two-call form of `komira_last_error_code`.
- **`komira_run_error_step(run)`** returns its `KOMIRA_STEP_*`.
- Both read the run handle, which outlives the context. The caller keeps the handle for as long as it
  wants the code and step. The stream holds only its own share of the handle's control, so a freed handle
  is not read.
- They return an empty code and `KOMIRA_STEP_NONE` while the run has not failed, and may be called from
  any thread, like `komira_run_progress`.
- Today `RunControl` holds a cancel token, a progress counter and a claim cell, and no error
  (`src/sdk_exec/run_control.mojo:28-34`). The handle itself is an `OwnedPointer` freed by
  `komira_run_free` (`src/so/_c_abi.mojo`). The fourth pull request adds a shared cell (an `ArcPointer`,
  like the claim cell) that holds the failed run's error text and the engine's step string. The code and
  the `KOMIRA_STEP_*` number are derived from them in `so` when `komira_run_error_code` and
  `komira_run_error_step` are called, by `error_code` (`src/sdk_exec/error_code.mojo`) and `step_number`
  (`src/so/session.mojo`), the second in `so` because `sdk_exec` cannot import `so`. The cell is shared so the stream's share of the control
  can set them after the caller has freed the handle, and the fifth pull request's two calls read it.
  From then on today's run calls given a handle set them as well, so one way of reading a run's error
  serves both kinds of call.

**Also:**

- **`EINVAL`** for a NULL argument or a call on a released stream, as today.
- **A batch with no rows** is never handed out by a stream: an empty answer is its schema, then the end.
  The old calls keep their one batch of no rows (§6.5).
- **A batch's size** is one morsel's output. Batches are not coalesced in the first five pull requests.

### 6.4 Threads

- **One reader at a time.** `get_schema`, `get_next` and `release` are serialised by the reader (the
  Arrow rule). They may be called from any thread, one after another.
- **`komira_run_cancel`, `komira_run_progress` and the two error calls** may be called from any thread,
  at any time, also while a `get_next` is running. That was already true of the run call.
- **`get_next` blocks** while the stream's own thread runs a dispatch of the last pipeline or a breaker
  for it. While it waits it holds
  no lock of the context.
- **Each running stream has one thread of its own** (§5.10), parked between requests. It
  ends when the run is over; if the run is not, release tells it to stop and waits for it to end.
- **The context.** `komira_ctx_free` may run before the stream is read or released (§5.10).
- **The library stays loaded** while a stream is live, as today: the callbacks are its code.

### 6.5 The existing calls

`komira_sql_stream` and `komira_sql_stream_run` (removed 2027-01-01) and `komira_plan_stream` keep their contract:

- the answer is computed before the call returns;
- every execution error, an export refusal included, is a status;
- `*out` is written only on `KOMIRA_OK`;
- an answer of no rows is one batch of no rows with the answer's schema (`src/so/sources.mojo`,
  `sql_result`);
- the schema is today's: the first batch's, in position order (`concat_record_batches_nway` takes
  `batches[0].schema`; `arrow_result.mojo:73`).

They stay as they are, and no pull request rebuilds them. `sql()` ran `komira_sql_stream_run` (until 2026-12-29 in Python)
(§7.1), so `sql()`'s answer, its batches, their order and its schema stay byte for byte today's. That
holds because no pull request changes what these calls compute: `run_sql_with`, `run_lowered_plan_with`,
`run_plan` with the root run by `run_segment` as one dispatch, `CollectSink`'s concatenation, and
`build_record_batch_stream` over the one batch. Four changes reach a materialised run, and none of them
changes a row, a batch or a schema:

- the first pull request draws a run's reservations from the context's one pool with a per-run tally, and
  takes the dispatch lock around each `run_segment` call (§5.9). Today Python's session lock and Node's
  session thread already serialise every run, so the lock changes no order;
- the second pull request splits `run_plan` and `run_segment` into calls that today's `run_segment`
  makes in a
  row, in today's order (§5.2, steps 3 and 4);
- the third pull request moves a resident batch read once into its source instead of copying it (§5.3).
  The source then reads the same buffers in the same order;
- the fourth pull request stores a failed run's code and step in the run's control, for the old calls
  too (§6.3). It
  changes only what `komira_run_error_code` and `komira_run_error_step` can read, not the answer.

The limit on claims, the stride-1 cursor, the trailing-limit cut, the file checks and the step before a
batch is queued are made only in a streamed run. The test that holds this is
`the_old_calls_answer_as_before` (§9.2): the SQL conformance corpus's runner, which reads through the old
calls, still succeeds unchanged after every pull request, with its batch count and schema compared as
well as its rows.

### 6.6 Versions and bindings

- **The version.** Each change that adds rows takes the next minor when it lands on `main`. A row's
  `since` is that minor. The change raises `ABI_MINOR`, the `gate_version` pin and the export list
  (`gate_no_extra_exports.mojo`), adds the `abi_driver.c` cases, and regenerates `komira.h`.
- **Older library, newer binding.** A binding that finds no `komira_sql_open` falls back to
  `komira_sql_stream_run` (removed 2027-01-01), so the user gets the answer, materialised, as before. The binding checks each
  symbol at its first use ([libkomira_run_abi.md](libkomira_run_abi.md) §11).
- **Newer library, older binding.** An older binding never calls the new symbols, and the old calls keep
  their contract (§6.5).
- **The cross-version tests** run a binding of each version against the existing stand-in library of the
  previous minor (`node/tests/fake_libkomira.c`, `python/tests/fake_libkomira.c`). The test is
  `binding_falls_back_when_the_library_has_no_open_call` (§9).

## 7. The SDKs

`sql()` keeps today's behaviour and returns the whole answer, and a caller who wants batches asks for
them (§12, decision 29).

### 7.1 Python

- **`Session.sql(query)` (removed 2026-12-29) was unchanged.** It ran the query whole before it returned, through
  `komira_sql_stream_run` (removed 2027-01-01), and its `Result` held the whole answer, as today. Its schema is today's.
- **`Session.stream(query)`** asks for a stream. It is a new public method, and the Python and Node pull
  request marks it as an interface change. It calls `komira_sql_open` when the library has it, and then
  **pulls the first batch before it returns** (§12, decision 5).
  - An error before the first batch (every parse, bind, optimise and lower refusal, every execution error
    of a breaker below, and every error of a query run materialised, §5.11) raises `KomiraError` from
    `stream()` with its code and step, as `sql()` raises it.
  - Only an error after the first batch is raised later, by whichever read reaches it.
  - A query that finds nothing returns at once.
  - With eight streams of the session still running, `stream()` raises `KomiraError` with
    `STREAM_LIMIT_REACHED` (§5.10). Its docstring says so, and that `sql()` answers the same query whole.
  - The batch pulled is kept and handed out first.
  - On a library without `komira_sql_open`, `stream()` runs the query whole, as `sql()` does.
  - It returns a `Result`, with the reads below.
- **Every read happens on the helper thread.** The pull, and every later read by every terminal, runs on
  the helper thread that ran `komira_sql_stream_run` until 2026-12-29 (`python/komira/_run.py`). The calling
  thread waits as it does today, so Ctrl-C cancels through the run handle. The terminals are
  `to_reader()`'s batches, `to_arrow()`, `to_pandas()`, `to_polars()` and `_repr_html_`.
- **The run handle lives as long as the streamed `Result`.** Today `_Call.finish` frees it before the
  `Result` exists (`_run.py:110-120`). A streamed `Result` keeps it, for Ctrl-C and for the late error's
  code and step.
- **A streamed result's schema marks every field nullable** (§6.3). A Parquet file with required columns
  answers `int64 not null` through `sql()`, and `int64` through `stream()`. The Python and Node pull
  request says so in its changelog entry and in `stream()`'s docstring.
- **`Result.to_reader()`** on a streamed result returns a `pyarrow.RecordBatchReader` that streams. To
  keep komira's error type, it is `pa.RecordBatchReader.from_batches(schema, gen)`, whose generator reads
  the next batch on the helper thread. It turns pyarrow's exception into `KomiraError`, with the code and
  step read from the run handle (`komira_run_error_code`, `komira_run_error_step`), never from the text.
  `ECANCELED` becomes the cancelled status.
- **`to_arrow()`, `to_pandas()`, `to_polars()`** read everything and are all or nothing. A late error
  raises and returns nothing.
- **`__arrow_c_stream__`** hands the raw stream to DuckDB, polars or pyarrow, which read it lazily on
  their own threads. Errors are then theirs to raise. A consumer that stops early releases the
  stream, which ends the run.
- **Ending a stream early** is done the Python way, with no method of komira's own:
  - `to_reader()`'s reader is pyarrow's `RecordBatchReader`, whose `close()` and context manager
    (`with result.to_reader() as reader:`) release the stream;
  - a generator over the reader that is abandoned is closed by Python (`generator.close()`), which closes
    the reader;
  - a `Result` dropped, such as one held in a notebook and then deleted or replaced, is released when it
    is collected.

  Release ends the run (§5.8): its thread, files and place under the cap are freed when release returns.
  Ctrl-C during a read cancels through the run handle, as above.
- **`_repr_html_`** reads only the first rows it shows (`_read_head`), so for a streamed result it reads
  one or two dispatches, not the whole answer.
- **The pandas DataFrame path** (`DataFrame.materialize()`) and `komira.pl`'s `collect()` stay whole. The
  plan door's stream (`komira_plan_open`, the plan pull request) is reached through `komira.pl`'s
  `collect_batches` below.
- **GIL.** pyarrow calls `get_next` with the GIL released. Neither SQL nor the plan door runs a Python
  function in the engine's threads (§5.10). So a dispatch never waits on the reader's interpreter, and a
  release under the GIL waits for a thread of the stream that needs nothing from Python.

**`read_csv(path, chunksize=n)` and `iterator=True`** are left out until streaming is done. They need a
CSV source that streams, a later pull request (§10). Each chunk is then a `pyarrow.Table` of up to `n`
rows, an Arrow type and not one of komira's own (§11, §12 decision 31).

**polars (`komira.pl`).**

- `LazyFrame.collect()` (`python/komira/pl/_frame.py:660`) is unchanged and returns a whole `Result`.
- **PROPOSED (the plan pull request).** `LazyFrame.collect_batches(chunk_size=None, maintain_order=True)`
  returns an iterator over a streamed run through `komira_plan_open`, and each chunk is a `Result` over
  up to `chunk_size` rows, the type `collect()` returns. The engine's batches are one morsel each and are
  not coalesced (§12, decision 22), so the binding makes the chunks: it gathers batches until it has
  `chunk_size` rows, slices the batch that crosses the count, and concatenates the gathered rows into the
  chunk with pyarrow. That costs one copy of each chunk's rows in Python's memory. With `chunk_size=None`
  each chunk is one engine batch, and nothing is copied. `maintain_order=False` is refused by name (§12,
  decision 4). It lands with the plan pull request, and does not wait for the CSV source.
- `sink_parquet`, `sink_csv` and `sink_ndjson` already write through the engine, with no row returned to
  Python. They stream their writes when §8 lands, with no change to their signatures.

### 7.2 Node

This section was written while the package ran SQL text. It runs frames only now
([sql_frontend.md](sql_frontend.md)), so the stream below is a frame's answer, opened through the plan
door rather than `komira_sql_open`; the reads it describes do not change.

`Result` keeps its two reads (`node/src/result.ts`). The stream opens and pulls the first batch on the session's native thread
before the promise settles, for the reason given for Python. Its `Result` keeps the stream, instead of
draining it.

- **`for await (const batch of result)`** runs each `get_next` on the session's native thread, and
  settles one promise per batch.
- **`return()`** (a `break` out of the loop) releases the stream, which ends the run. That is how a Node
  caller ends a stream early; there is no method of komira's own for it.
- **`toArrow()`** reads everything.
- **`session.stream(query, { signal })`** binds the run handle; it is the cancel the TypeScript design
  already plans ([typescript_package.md](typescript_package.md), "Cancellation"). An abort while reading
  rejects the pending `next()` with the cancelled `KomiraError`. `sql(query, { signal })` cancels the run
  call, as that design says.
- **A collected `Result`** is released on the session's native thread (§5.10).
- **A streamed `Result` holds the session's native thread.** Today a `Result` reads after the session is
  closed because its answer is already drained (`node/src/result.ts`), and `freeSession` refuses new
  calls and queues the context's destruction, while a pending call keeps a strong reference to the
  session's external so the thread is stopped and joined only when no call is pending
  (the Sessions paragraph of `node/komira_addon.c`). A streamed `Result` takes the same strong reference for as long as it
  holds its stream. So after `session.close()`, or after the session object is collected, the session
  refuses new queries, but its native thread runs until every streamed `Result` is read to its end or
  released: `next()`, `return()` and the finalizer still run there. The context's own share of the shared
  engine is dropped at close; each stream's share keeps what its run needs (§5.10).
- **A late error.** The Node `Result` keeps the run handle the addon made for the query, beside the
  stream. When a `get_next` on the session's native thread returns `EIO`, `ENOMEM` or `ECANCELED`, the
  addon reads `komira_run_error_code` and `komira_run_error_step` from that handle on the same thread,
  and rejects the pending `next()` with a `KomiraError` carrying the code, the step and
  `get_last_error`'s text.
- **The schema** of a streamed `Result` marks every field nullable, as in Python. A `sql()` result's
  schema is today's, so the TypeScript package's goldens do not change (they would, if results streamed
  by default).

### 7.3 Mojo

This document leaves the Mojo SDK out. Its design is pull request komira-ai/komira#2496, which is open:
there the `komira` package goes over the C interface (its `session.sql`, removed 2026-12-08, ran `komira_sql_stream` and read
the stream into a table; ABI 2.0, 2027-01-01, removed the call), and the in-process engine is a separate package, `komira_direct`, which links
`sdk_exec`. A streamed form there would call `komira_sql_open` and need a reader that takes one batch at
a
time, which its whole-stream drain (`c_stream_table`) is not. That is for its own design, once the fifth
pull request has landed.

## 8. Writes

**EXISTS.** `COPY ... TO` and the SDK writers (`to_csv`, `to_parquet`, `sink_*`) do not stream today.

- They run the query to one batch.
- They encode the whole file in memory: Parquet with `parquet_writer`, CSV and JSON with
  `engine_write_text`, and gzip or zstd compressed whole.
- They write it with `write_file_atomic`: a temporary file in the destination's directory, synced and
  renamed (`src/sdk_exec/engine_write.mojo:5-12`).
- A failure leaves the destination as it was.

**PROPOSED (the writes pull request).** A write is a streamed run whose reader is a writer inside the
engine: the same `StreamedRun`, the same dispatches and the same bound, without the C stream. The writer
takes the earlier engine's streaming writer's shape (§2.1):

1. It opens the temporary file first.
2. It appends batches as they arrive, coalescing them up to a row group: Parquet row groups of
   `DEFAULT_MAX_ROWS_PER_RG` rows, and CSV or NDJSON lines through a streaming gzip or zstd encoder.
3. At the end it writes the footer, syncs and renames, then answers its one `Count` row.
4. On an error or a cancel it removes the temporary file, and the destination stays as it was.

The guarantee "all or nothing" is unchanged. The memory is the stream's bound plus one row group, instead
of the answer plus its encoded file. The rows are written in the stream's order (§5.4).

So writes share the mechanism (the streamed run), not the interface (the C stream). The write's reader is
in the engine, so the loop of dispatches runs on the thread of the call that runs the statement. For
`komira_sql_open` and `komira_plan_open` that is the open call itself (§5.11). The call returns when the
file is renamed.
## 9. Tests

Every test is hermetic (no network, no fixed paths, no shared state) and asserts no time: "first",
"before" and "after" are counted in bytes, claims, batches and events. Where they live:

- the engine tests in `src/pipeline_exec/tests`, `src/parquet_scan/tests`, `src/op_sources/tests`,
  `src/arrow_ipc/tests` and `src/sdk_exec/tests`;
- the C tests in the C driver (`src/so/tests/c/abi_driver.c`);
- the binding tests in `python/tests` and `node/tests`.

Four test-only parts make the counts possible. Where each lives, and the pull request that adds it: the
generated source and the counting builder in `pipeline_exec`'s library sources, as `fake_members`,
`fake_builder` and `fake_dispatch` are, since a file in `test_srcs` is built alone and cannot be shared
(`tools/build/mojo/README.md`) (the second pull request); the counting file system, with entity tags and
the test scheme, in `fs`'s library sources, as `fs/counting_fs.mojo`, which `parquet_scan` and `sdk_exec`
already depend on (the third); the reader of anonymous resident memory in `engine_runtime` (the fourth).
Tests that drive real sources through the builder live in `src/pipeline_exec/tests`. A test reaches
`StreamedRun` through a generic entry in `sdk_exec`, `open_lowered[B: SegmentBuilder]`, which takes a
lowered plan and a builder, beside `open_sql`; `open_sql` calls it with the `RealBuilder` it makes (whose
`build_source` serves only the plan's source kinds, so a generated source cannot be named from SQL). The
resident-memory tests read `/proc/self/status`, a fixed system path, so they form a named integration
target, `//src/sdk_exec:resident_memory_integration`, which runs on the build farm; every other test is a
unit test.


- **A generated source.** A `pipeline_exec` source that makes each claim from its index and stores
  nothing. A claim is a counter column of 131,072 rows of 8 bytes, 1 MiB, and one morsel unless a test
  asks for more. Its estimate of a claim is exact. It counts its claims and the bytes it has made. It can
  fail at a chosen claim, and it can signal an event and then wait on another at a chosen claim. "A 10 GB
  scan" is 10 GiB / 1 MiB = 10,240 claims of 1 MiB from it, generated and never held.
- **A counting file system.** The run takes an opener for remote stores (`run_sql_with`'s
  `ScanFsOpener`), but a local path never reaches it: `build_source` reads a local spec through the local
  file system directly (`real_builder.mojo`, `spec.parquet_fs.is_local()`). So the engine tests that
  count bytes name their files under a test scheme. The test's opener serves that scheme with a file
  system over the scratch directory that counts every byte read, every footer read and every file opened
  and closed, and that does not map files. The C-level tests cannot inject an opener (the session's
  opener is `store_opener(session)`), so they count claims, not bytes.
- **A counting builder.** A test wrapper over `RealBuilder` counts each `build_source` and each
  `build_op`, by segment. An operator's shared parts are made privately (`_parts_index`), and dropped
  only by `build_source`, so "`build_source` once" is what proves "parts made once".
- **Anonymous resident memory.** The process's peak resident memory (`Counters.now()`, `getrusage`'s
  `ru_maxrss`, `src/engine_runtime/counters.mojo`) is no use here. It counts the pages of mapped files,
  and the local file system maps a whole file with `MADV_WILLNEED` and keeps its touched pages
  (`byte_buffer/src/byte_buffer/mmap_region.mojo`, `fs/local_fs.mojo`). So a streamed scan of a local
  file would show the file's size whether it streamed or not. The tests instead sample the process's
  anonymous resident memory after each `get_next` and take the largest sample. On Linux that is `RssAnon`
  from `/proc/self/status`; on macOS it is the task's physical footprint *(inferred: that it counts
  anonymous pages and not clean file pages)*. `engine_runtime` gains a small helper that reads it. Each
  test also reads its files through the counting file system, which does not map them. Its fixture files
  are written by a separate build step, not by the test process. Each test pairs its streamed case with a
  control case that shows the measurement can see the memory in question.

### 9.1 The four tests that prove the promise

- `first_batch_arrives_before_the_scan_ends`. A streamed run over the 10 GiB generated source, with four
  workers. When `get_next` returns batch 1, the source has taken at most 4 claims, one per worker in the
  first dispatch, of the 10,240 claims there are. Its estimates are exact and its columns need no copy,
  so there is no excess. The same over a Parquet file of 64 row groups written by a build step: at the
  first batch the counting file system has read the footer and at most 4 row groups. Later dispatches
  take at most 8 claims each.
- `a_streamed_scans_resident_memory_is_its_bound_not_its_file`. A Parquet file of 128 MiB in 64 row
  groups, written by a build step, read to its end through a stream with a limit on bytes of 4 MiB (set
  through a test hook), one batch per `get_next`, through the counting file system. The largest sample of
  anonymous resident memory rises by under 32 MiB over the read: the bound, one decoded row group per
  worker, and a margin. The control, reading the same file through the materialised run, rises by over
  128 MiB. The stream's own counter's high-water mark of outstanding bytes is checked too, and is at most
  4 MiB plus one row group per worker.
- `early_release_stops_reading_the_source`. Read 3 batches, record the claims and the bytes read, then
  release. When release returns, the stream's own thread has ended. There is no further claim and no
  further byte read, every file the opener opened is closed, the pool's granted bytes are 0, and an array
  taken before the release still reads its values.
- `an_error_in_the_37th_batch_arrives_on_the_37th_get_next`. The generated source (one batch per claim,
  claims numbered from 1, four workers, the real dispatcher) fails at claim 37. Calls 1 to 36 return
  batches whose first values are `0, 131072, 2 × 131072, ..., 35 × 131072`, in order. Call 37 returns
  `EIO`, with `get_last_error` exactly `GENERATED_SOURCE_FAILED: execute: claim 37`, and the run handle's
  code `GENERATED_SOURCE_FAILED` and step `KOMIRA_STEP_EXECUTE`. Call 38 returns the same. The error is
  not seen before call 37.

### 9.2 The rest of the contract

**Dispatches** (the second pull request, with the fake dispatcher, the generated source and the counting
builder). The tests of this group and the next that read through `get_next`, the queue, the stream's
thread or a handle's cancel (`a_first_dispatch_that_yields_nothing_runs_another`,
`cancel_from_another_thread_ends_a_waiting_get_next`, `the_end_stays_the_end_after_a_cancel`,
`a_returned_error_stays_after_a_cancel`, `a_finished_stream_holds_only_its_queue` and
`an_export_refusal_is_the_error_of_its_batch`) land with the fourth pull request, which brings those; the
second drives a test-only drain loop over its three builder calls, which takes each batch from the
sink's output and gives back its claim's count and bytes as the channel's pop does; where a test below
says `get_next`, the second reads that loop, and the fourth repeats it through `get_next`:

- `the_last_pipeline_is_built_once_for_every_dispatch`: a stream read over 20 dispatches calls
  `build_source` and
  makes each operator's shared parts once.
- `a_claim_is_taken_only_within_the_limit`: with a limit on claims of 3 and four workers, no more than
  three claims are ever outstanding, read from the limit's counter after each dispatch.
- `one_claim_is_allowed_when_nothing_is_outstanding`: a limit on bytes below one claim's size. Every
  `get_next` still returns a batch, and the high-water mark is one claim.
- `a_claim_and_its_reservation_are_one_step`: workers race on the last claim under a limit with room for
  one. Exactly one takes it, and the limit's counter returns to its start once every batch is handed out.
- `a_first_dispatch_that_yields_nothing_runs_another`: a filter rejects every row of the first dispatch's
  claims. The first `get_next` causes a second dispatch and returns its first batch.
- `batches_come_out_in_position_order_whatever_the_schedule`: workers finish in reverse order (fake
  dispatcher). Every batch's positions increase, across dispatches.
- `a_lower_position_error_wins`: the source fails at claims 40 and 38 in one dispatch, the failure at 40
  first. The fake dispatcher (`fake_dispatch.mojo`) runs each task to the end in turn, so with one shared
  cursor the first task would take consecutive claims and meet 38 first. In this test the generated
  source therefore hands each worker its claims by worker id: each worker takes every claim whose number,
  counted from its own, steps by the number of workers, and so on, as a per-worker source does. Every
  claim of a dispatch is still below every claim of the next. The dispatcher runs the worker that holds
  40 first. The stream hands out 37 batches, then claim 38's error.
- `an_error_discards_the_failing_claims_own_chunks`: a claim that yields three batches fails after its
  second. Neither of its batches is handed out, and the error follows the batches of the claims below it.
- `cancel_from_another_thread_ends_a_waiting_get_next`: the source signals an event when a worker reaches
  claim 5, then waits there on a second event. The reading thread's `get_next` is waiting for the
  dispatch. The cancelling thread waits for the first event, calls `komira_run_cancel`, then sets the
  second. The reading thread's `get_next` returns `ECANCELED`, with exactly
  `QUERY_CANCELLED: execute: pipeline_exec: the query was cancelled: the caller cancelled the run`, and
  the next call returns the same.
- `a_trailing_limit_returns_the_first_rows_and_stops_claiming`: `LIMIT 1000` over the generated source
  returns its first 1000 rows, in position order, and ends, with no more claims taken than the limit on
  claims.
- `a_rare_predicate_under_a_limit_stops_early`: `WHERE` with a predicate that matches one row in each of
  the first ten claims, and `LIMIT 10`, over the generated source of 10,000 claims here, and in the
  sources group (the third pull request) over a
  Parquet file of 256 row groups and over a resident table cut into 256 morsels. The answer is the ten
  rows in position
  order. The claims taken, read from the source's claim counter, and the row groups decoded, read from
  the counting file system or the source's slot counter, are at most the ten claims plus one per worker,
  not the whole input.
- `a_limit_below_a_projection_counts_across_dispatches`: `LIMIT 300000` with a projection above it, over
  several dispatches of the generated source. Exactly 300,000 rows come out in total, not 300,000 per
  dispatch, and the counting builder shows `build_source` called once.
- `a_spent_limit_below_a_projection_ends_the_stream`: the same query over the 10 GiB generated source.
  The stream ends in the dispatch after the budget is spent, and the source has taken no more claims than
  the limit's rows need plus one dispatch.

**Before a batch is queued** (the second pull request):

- `every_handed_out_column_follows_the_offset_rules`: a table in memory with a column of every type the
  cut serves, nullable and not (integer, float, boolean, decimal, date, timestamp, dictionary, string,
  binary), cut into morsels. In every batch handed out, only non-nullable fixed-width and dictionary
  columns start at a non-zero offset, and every other column starts at 0. Every batch exports.
- `a_root_breaker_with_nested_and_large_columns_is_handed_out_uncut`: an aggregate whose output holds a
  list, a struct and a large string column (from a Parquet file with the large-string hint). The stream
  hands out its output as one batch, every child starts at offset 0, and the answer equals the
  materialised one.
- `a_mapping_backed_column_has_its_window_copied_at_hand_out`: a test hook makes the sink receive, from
  eight morsels of one row group, a column whose buffer borrows the file's mapping. Each batch handed out
  holds a heap copy of its own rows only (the bytes copied are its window's, not the chunk's), and no
  queued batch has a mapping-backed buffer.
- `a_column_left_at_an_offset_is_copied_before_it_is_queued`: a test hook hands the step a string column
  and a list child at a non-zero offset. Both are copied to offset 0, the copy is counted before it is
  made, and the batch exports.
- `a_trailing_limit_cuts_as_the_limit_operator_does`: a trailing `LIMIT` over a Parquet file with a large
  string and an integer column, in row groups of fewer than 1,024 rows (below the morsel sizing policy's
  floor, so they reach the sink uncut on every host), and the same over a resident table with a
  dictionary column. (A Parquet scan decodes a dictionary column to strings unless a string-keyed
  aggregate asks it not to, `real_builder.mojo:466-470`, so the dictionary case needs a table in memory.)
  The batch that crosses the count is cut by `_slice_batch_first_n`, every column of it starts at offset
  0, it exports, and the answer equals the same query's answer with one worker, whose rows are the first
  in file order. The same with a list column fails with the error today's run of the same query fails
  with.
- `an_error_past_a_limits_rows_is_not_returned`: `LIMIT 10` over the generated source, whose claim just
  after the claims that hold the first ten rows fails while it is being worked on. The stream returns the
  ten rows and the end: an error at a position after the cut is discarded with that claim's rows, as rows
  past the cut are.
- `limit_zero_ends_after_the_schema`: `LIMIT 0` returns its schema and the end, and the source has taken
  no claim.
- `a_materialised_join_with_a_limit_stops_early`: a join of two 64-row-group files with `LIMIT 10`, which
  runs materialised because its last pipeline has a probe. The probe side's claims before the end are no
  more than the workers' first claims and one more each, as in today's run of the same query, and not all
  64.
- `a_growing_projection_stays_within_the_bound`: a projection that casts an integer column to text over
  the generated source, so each claim's output is larger than its estimate. After every `get_next`, the
  stream's outstanding bytes are at most the limit on bytes plus one claim's real output per worker, and
  they equal what the retained-bytes function measures over the held batches.
- `a_join_below_the_last_pipeline_frees_its_build_side_when_its_segment_finishes`: an aggregate over a
  join, streamed. The counting builder shows the join segment's `HashProbeShared` dropped before the last
  pipeline's first dispatch, and a plan run twice on one builder still spends a fresh limit each time.
- `a_claims_bytes_and_count_go_back_with_its_last_batch`: a claim of four batches from one row group.
  After the first three are handed out, the stream's counter still holds the claim's count and its whole
  measured bytes; after the fourth it holds neither.
- `the_first_dispatch_takes_one_claim_per_worker`: with four workers, the first dispatch takes at most
  four claims and every later dispatch at most eight.
- `the_retained_bytes_function_counts_a_shared_buffer_once`: eight morsels cut from one decoded row group
  are counted with that row group's buffers once.
- `a_decode_error_is_ordered_by_its_claim`: the generated source raises inside `next_morsel` while
  decoding claim 12. The stream hands out the batches of claims 1 to 11, then that error.
- `the_end_stays_the_end_after_a_cancel` and `a_returned_error_stays_after_a_cancel`: after `get_next`
  returned the end, or an error, a cancel of the run handle changes nothing: the next `get_next` returns
  the same again.
- `a_finished_stream_holds_only_its_queue`: for each way a run can be over (the end queued, a trailing
  limit reached, an error, a cancel, a file set run materialised by the stream's own thread, and a join
  run materialised on the reader's thread), with batches still queued and the stream not released. A test
  hook reports that the run's frame is gone: no builder, no source, no published output, no footer cache,
  no expression pool, no open file or mapping (the counting file system's open count is 0), no thread of
  its own (ended, or never started for the join), and the shared engine's share is dropped. The anonymous
  resident memory, less the queued batches' bytes, is back to what it was before the query, within a
  margin.
- `an_export_refusal_is_the_error_of_its_batch`: a table in memory whose third morsel holds a dictionary
  column with numeric values. Batches 1 and 2 are handed out. The third `get_next` returns `EIO` with the
  exporter's message for it, and no batch with that column is ever handed out.

**The sources and the importer** (the third pull request). These run before `komira_sql_open` exists.
They drive the second pull request's three calls (build the segment, run a dispatch, finish) directly
from the test, over real sources, so "a stream" in them means those calls:

- `a_parquet_decode_error_is_ordered_by_its_claim`: a Parquet file whose row group 12 is corrupt. The
  source reports the claim it was decoding, and the stream hands out the batches of row groups 1 to 11,
  then the decode error.
- `claim_of_maps_positions_to_claims_for_each_source`: for the Parquet source (row group times
  `SUB_SLOT_STRIDE` plus sub-slot) and for the in-memory source (the slot), every position the source
  stamps maps back to the claim that produced it.
- `a_resident_batch_read_once_is_moved_not_copied`: a plan that reads a resident table once builds its
  source without a copy, and a plan that reads it twice still copies it for each reader.
- `a_resident_table_read_twice_is_still_copied`: a self-join of a resident table, and a `UNION ALL` of
  the same table with itself, each copy the table for every reader, through the counting builder's copy
  count, and answer as today's run does.
- `a_row_group_larger_than_a_morsel_keeps_its_order`: a Parquet file whose row groups are four morsels
  each, with a limit on claims small enough that the limit refuses claims in the middle of the file. The
  rows come out in file order, and no dispatch ends with a worker holding a parked sub-morsel.
- `the_claim_reorder_modes_are_off_in_a_streamed_run`: a streamed Parquet scan builds its source with
  stride 1, file claim order and no row-range split, and a streamed in-memory source with stride 1 and no
  stealing.
- `a_refused_source_is_asked_again_next_dispatch`: for the Parquet source and for `BatchMorselSource`, a
  claim refused by the limit returns `None` with `is_exhausted()` false. The next dispatch's claims
  continue from the next position, and every morsel is handed out once.
- `a_published_output_is_taken_once_for_the_whole_stream`: a stream over an aggregate's output read over
  10 dispatches takes the output from `PublishedOutputs` once and hands out every row once.
- `a_union_all_concatenates_its_branches_once`: a stream over `UNION ALL` of two Parquet scans
  concatenates once, takes no more claims than the limit on claims from the concatenation before the
  first batch, and answers as the materialised run does, in branch order.
- `a_glob_reads_each_footer_once_per_stream`: a stream over a 64-file glob, read over many dispatches,
  reads each file's footer once (counting opener).
- `a_sliced_fixed_width_array_imports_its_window`, `a_sliced_dictionary_array_imports_its_window`,
  `a_sliced_string_array_imports_its_window`, `a_sliced_binary_array_imports_its_window`,
  `a_sliced_boolean_array_imports_its_window` (a bit offset that is not a multiple of 8) and
  `a_sliced_list_array_imports_its_window` (a parent and a child offset): komira's importer takes an
  exported array at a non-zero offset, copies only its window, and reads the same values. A counter in
  the test shows the bytes copied are the window's, not the offset's prefix and the window.
- `a_sliced_nullable_array_imports_with_its_nulls`: a pyarrow slice of an integer column with nulls,
  registered into komira, keeps every value and every null at its row.

**The schema** (the fourth pull request, in Mojo against `StreamedRun`; each is run again through the C
stream in the fifth pull request, where `get_schema` and `get_next` exist):

- `get_schema_waits_for_the_first_batch`: a `get_schema` before any `get_next` returns the first batch's
  schema with every field nullable, after at most one dispatch of claims. The first `get_next` then
  returns that batch without another dispatch.
- `every_streamed_field_is_nullable`: a Parquet file whose columns are required gives a stream schema
  with every field nullable. The old call over the same file keeps today's schema.
- `a_large_string_hinted_file_streams_with_todays_width`: a Parquet file pyarrow wrote with large
  strings, in row groups of fewer than 1,024 rows, the sizing policy's floor. The stream's schema says
  `large_string`, as today's answer does, and no batch is converted.
- `a_nested_result_streams`: a query whose result has a list and a struct column, over a table in memory
  handed out through a root aggregate. The stream's schema has the child types of the first batch, and
  the answer equals today's.
- `an_empty_answers_schema_is_todays_empty_schema`: an empty answer from a collect root and from a root
  aggregate. The stream's schema is the one the engine derives for an empty answer today (the collect
  sink's, and the aggregate's declared output schema), with every field nullable.
- `a_file_set_that_disagrees_runs_materialised`: globs whose files disagree on a decimal's scale, on a
  timestamp's zone, on the presence of a column, on the large-string hint, on a list's item name (`item`
  in one file and `element` in the other), on a struct's field order, and on a nested child's type. Each
  runs materialised, as decided when the last pipeline is built, before any claim, and each answer equals
  today's.
- `an_empty_nested_result_agrees_with_the_old_path`: a query that answers zero rows with a list and a
  struct column, through `komira_sql_stream` (removed 2027-01-01) and through `komira_sql_open`. Both give the same schema, or
  both refuse with the same error.
- `the_conformance_corpus_streams_with_todays_answers`: the Mojo runner of §6.3 reads every case of the
  SQL conformance corpus, registers its tables from Parquet and again as resident tables, and runs every
  query streamed and materialised. Every streamed batch agrees with the stream's schema, and the answers
  are equal.
- `a_large_string_batch_is_converted_to_the_schemas_width`: a test hook makes the engine promote one
  later batch's string column to its large form. The batch is handed out at the schema's width, with the
  same values.
- `a_plain_string_batch_under_a_large_string_schema_is_widened`: the first batch's string column is large
  and a later batch's is plain. The later batch is handed out widened, with the same values.
- `a_string_batch_beyond_32_bit_offsets_is_split`: a test hook lowers the split threshold from the 32-bit
  offset limit to 1 MiB, and one batch carries 3 MiB of string data. It is handed out as several batches
  at the schema's width, each within the threshold, with the same rows in the same order. The threshold
  is the only thing the hook changes, so the test holds a few MiB and stays in the pull request's set.
- One test per property the schema step compares, each with a test hook that makes one later batch differ
  from the stream's schema in that property alone, and each asserting that batch's `get_next` returns
  `EIO` with the exact `STREAM_BATCH_TYPE_DIVERGED` message:
  - `a_diverging_column_type_is_refused_by_name` (an integer column where the schema says a float);
  - `a_diverging_decimal_precision_is_refused_by_name`;
  - `a_diverging_decimal_scale_is_refused_by_name`
    (`STREAM_BATCH_TYPE_DIVERGED: <column>: decimal(18, 2) in a decimal(18, 3) column`);
  - `a_diverging_timestamp_zone_is_refused_by_name`;
  - `a_diverging_timestamp_unit_is_refused_by_name`;
  - `a_dictionary_column_under_a_string_field_is_refused_by_name`;
  - `a_diverging_struct_field_order_is_refused_by_name`;
  - `a_diverging_list_item_name_is_refused_by_name`.
- `a_type_the_exporter_cannot_carry_fails_when_the_schema_is_built`: a table in memory with a column of a
  type the exporter refuses. The open call succeeds, and the first `get_schema` returns `EIO` naming the
  column.

**The run, memory and the C interface** (the fourth pull request in Mojo, and the fifth pull request
through the C stream; the C-interface tests are the fifth pull request's alone):

- `an_integer_keyed_sorted_stream_registered_into_its_own_context` and
  `a_string_keyed_sorted_stream_registered_into_its_own_context`: `komira_register_arrow_stream` (removed 2027-01-01) given a
  sorted stream from `komira_sql_open` on the same context, once with only fixed-width columns and once
  with a string key. Both complete, and the registered table equals the answer.
- `releasing_one_stream_leaves_the_handle_and_its_other_streams_alive`: two streams opened with one run
  handle. The first is released after one batch. The second reads to its end, and a later
  `komira_sql_stream_run` (removed 2027-01-01) given the same handle succeeds. The handle's own token is not cancelled.
- `release_waits_for_the_streams_thread_to_end` and `an_idle_open_stream_holds_one_parked_thread`: the
  process's thread count rises by one at open, stays so between dispatches, and falls back when release
  returns.
- `a_get_next_waiting_for_the_dispatch_lock_is_cancellable`: stream 1's dispatch is held at an event,
  stream 2's `get_next` waits for the lock, a cancel of stream 2's run makes it return `ECANCELED`, and
  stream 1 then reads to its end.
- `a_materialised_query_and_a_dispatch_share_one_context`: a `komira_sql_stream` (removed 2027-01-01) query on one thread
  while a stream's dispatch runs on another. Both answers equal their materialised answers.
- `two_streams_and_a_query_share_one_context`: two open streams read alternately, and a third query runs
  between their dispatches. Each answer equals its materialised answer.
- `an_unread_stream_does_not_make_a_later_sort_fail`: a context whose budget fits one sort of a test
  table, and three open streams over large files, each read once and left. The sort runs and answers as
  it does with no stream open. The pool's granted bytes, with the three streams open and between
  dispatches, are 0.
- `a_waiting_sql_runs_after_the_dispatch_in_progress` (the first pull request): a test dispatcher records
  the order in which it grants the dispatch lock. One thread asks for the lock again each time it gets
  it, as a stream read without pause does; a second thread asks once, as a `sql()` does, while the first
  holds it. The second thread's grant is the next grant after the one in progress, and a cancelled
  waiter's ticket is skipped.
- `a_waiter_cancelled_as_it_is_granted_passes_the_lock_on` (the first pull request): a test dispatcher
  stops the unlock between reading a waiter's state and writing it, by an event; the waiter is cancelled
  in that window and the unlock then completes. The cancelled waiter sees granted, releases the lock, and
  the next waiter is granted; no ticket is left holding the lock.
- `each_run_checks_its_own_pool_tally` (the first pull request): two materialised runs on one context's
  pool, one after the other under the dispatch lock, the first with a test sink that keeps a reservation.
  The first run's end-of-run check fails with `EXECUTE_POOL_NOT_RELEASED`, and the second run's succeeds.
  In the fourth pull request the same test is repeated with a stream's dispatch and a materialised query.
- `a_file_truncated_in_place_fails_by_name`: a stream over a 64-row-group local file. The test reads
  until the queue is empty, then truncates the file in place. The `get_next` that needs the next dispatch
  returns `EIO` with exactly `STREAM_SOURCE_CHANGED: <path>`, the process does not fault, and the batches
  already taken still read their values.
- `a_file_touched_without_a_change_fails_by_name`: the same, but only the file's modification time is
  changed. The `get_next` that needs the next dispatch fails with `STREAM_SOURCE_CHANGED`, as §6.3 says.
- `a_file_replaced_by_a_rename_is_read_as_it_was`: the same, but the file is replaced by writing another
  file and renaming it over the path. The stream reads to its end from the old file and answers as
  today's run did.
- `a_replaced_remote_object_fails_by_name`: the same against the test scheme's store, whose object is
  replaced with a new entity tag between dispatches.
- `a_file_changed_between_open_and_the_first_read_fails_by_name`: a stream opened over a local file, the
  file rewritten with a column of another type before the first `get_next`, which returns `EIO` with
  exactly `STREAM_SOURCE_CHANGED: <path>` and no batch.
- `a_footer_replaced_between_its_two_requests_fails_by_name`: against the test scheme's store, a footer
  larger than the speculative window, and an Azure-style store that answers a HEAD before the ranged
  read; the object is replaced between the two requests. The stream fails with
  `STREAM_SOURCE_CHANGED: <url>` before any claim, and no footer of two versions is parsed.
- `every_workers_handle_reads_the_footers_version`: against the test scheme's store, with four workers,
  the object is replaced after the footer is read and before any worker's first read. Every worker's
  first read fails its precondition, and the stream fails with `STREAM_SOURCE_CHANGED: <url>` at the
  first claim, before any batch.
- `a_ninth_running_stream_is_refused_by_name`: eight streams opened on one context and each read once, so
  none has finished. A ninth `komira_sql_open` returns -3 with exactly the `STREAM_LIMIT_REACHED` text of
  §5.10, `*out` untouched; the process's thread count rose by eight and not nine; a join probe opened
  then is not refused; `komira_sql_stream_run` (removed 2027-01-01) of the same query answers as today; and once one of the
  eight is released the next open streams.
- `a_cancelled_idle_stream_ends_its_run`: a stream read once, then cancelled through the run handle with
  no `get_next` after it. The test waits on the end flag of the stream's thread (an event, not a time);
  then the process's thread count is back where it was, the counting file system's open count is 0, a
  ninth stream can open, and the next `get_next` returns `ECANCELED` and frees the queue.
- `a_stream_read_in_a_forked_child_fails_by_name`: a C test opens a stream, reads one batch, and forks.
  In the child, `get_next` returns `EIO` with exactly `STREAM_USED_AFTER_FORK` at once, and release
  returns; in the parent the stream reads to its end.
- `a_filter_that_keeps_no_rows_of_most_claims_gives_back_their_reservations`: over the generated source
  of 1,000 claims and over a Parquet file of 256 row groups, a filter that keeps one row of every
  fiftieth claim and none of the others, with a limit on claims of four. The stream reads to its end, the
  answer is the kept rows in order, and after every `get_next` the stream's counter counts only the
  claims whose batches are queued or being worked on. A pruned row group, an `OUTCOME_SKIP` claim, an
  empty row window and each worker's last claim of a dispatch are among the cases.
- `the_accounting_counters_return_to_zero`: for a stream ended by its source's end, by a trailing limit
  whose cut throws away part of a claim and whole claims after it, by an error at a claim with claims
  after it already in the sink, by a cancel inside a dispatch while chunks are in the sink, and by a
  release before the end, the stream's counter and the shared engine's counter read 0 once the queue is
  empty or freed, a second stream on the context then takes claims as the first did, and the count of
  running streams is back where it was, so with seven other streams running, an eighth can open after
  each of these endings. Catches a run's end that leaves thrown-away claims' bytes in the context's
  counter.
- `two_streams_share_the_context_byte_limit`: two streams on one context, each over the generated source
  with claims of 3 MiB, with a memory budget that gives the context 8 MiB of outstanding bytes (a test
  hook). Each stream is read once and then held. The shared engine's counter is at most 8 MiB plus one
  claim per stream, and the second stream takes no more claims than fit beside the first's.
- `two_opens_race_for_the_eighth_place`: seven streams running, and two threads each open one more, both
  released together by an event. Exactly one gets a stream and the other `STREAM_LIMIT_REACHED`.
- `a_parked_stream_over_many_files_holds_few_open`: a stream over a glob of 1,000 small Parquet files,
  read once and then held. The counting file system's open count, and its count of mappings, are at most
  the limit on claims plus one, and every file's footer was read.
- `an_ended_stream_thread_is_detached`: after a stream's run is over and before release, the process's
  thread count is back where it was, and release returns without joining anything.
- `a_file_system_without_entity_tags_is_read_unchecked`: a test file system that keeps the defaulted
  methods streams to its end, as today's run of it would.
- `closing_the_session_waits_only_for_running_streams`: closing a session with one finished `Result` and
  one running stream stops the worker threads when the running stream is released, and a finished
  `Result` keeps no worker alive.
- `an_in_memory_roots_resident_memory_is_its_copies_plus_the_bound`: a resident table of 64 MiB with
  nullable columns, read by one segment, streamed with a limit on bytes of 4 MiB (a test hook). The
  largest sample of anonymous resident memory rises by at least the table's size, so the source's copy is
  seen. It rises by at most the copies, the cut into morsels, the bound and a margin, as §5.3's table
  states (one copy once the third pull request moves a once-read batch into its source). The control
  reads the same table
  through the materialised run, and rises by more, by the collect sink's copies.
- `a_sorted_roots_resident_memory_is_the_sorts_peak_then_its_output_plus_the_bound`: an `ORDER BY` with a
  string column over 64 MiB of Parquet, streamed with a limit on bytes of 4 MiB (a test hook). During the
  sort the largest sample is the sort's own peak (its pool high-water mark plus its uncharged input).
  Over the read after it, the samples stay at most its output plus the bound, as §5.3 and §5.6 state: the
  output is handed out uncut by the step before a batch is queued. The concatenated batches equal the
  materialised
  answer, and every batch exports.
- `a_cancel_during_a_breaker_returns_ecanceled_on_the_first_get_next`: the cancel test, with the source
  waiting below an aggregate.
- `the_stream_outlives_its_context`: `komira_ctx_free` after open and after batch 1. The stream is then
  read to its end and released, and its arrays are read after that.
- One test per row of §5.11:
  - `a_csv_source_is_decoded_whole_then_handed_out_in_dispatches`, and the same for JSONL and Iceberg:
    the answer equals the materialised one, and the stream takes no more claims
    than the limit on claims before the first batch;
  - `a_root_probe_runs_materialised_inside_the_stream`: the answer equals the materialised one, the
    claims before the first batch are all of them, and every batch went through the step before a batch
    is queued (a test hook
    counts the batches the step saw);
  - `a_union_all_concatenates_its_branches_once` (in the sources and importer group above);
  - the file-set case, `a_file_set_that_disagrees_runs_materialised` (in the schema group above).
- `a_copy_opened_and_never_read_writes_its_file`: `komira_sql_open` of a `COPY ... TO` returns
  `KOMIRA_OK`. The file is already complete when it returns. The stream is released at once, unread, and
  the file is still there with every row.
- `a_cancel_during_a_copy_inside_open_returns_cancelled`: the query of a `COPY ... TO` waits on an event
  at a chosen claim. Another thread cancels the run handle and sets the event. `komira_sql_open` returns
  -6, and no file or temporary file is left.
- `a_failing_copy_fails_the_open_call`: a `COPY ... TO` whose query fails returns -3 from
  `komira_sql_open`, with the code and step in the context's last error. No temporary file is left, and
  the destination is as it was.
- `an_empty_answer_is_its_schema_then_the_end`.
- The lifetime cases carried from the earlier engine (§2.4), run against a stream that is still
  producing: every buffer read after release in the three release orders, and a thousand open, read and
  release cycles with the pool back at 0 and the thread count back where it was.
- **C interface:** the golden rows, the `gate_version` pin, the export list, the `abi_driver.c` cases for
  each status of §6.2 and for the two error calls before and after a failure, and
  `binding_falls_back_when_the_library_has_no_open_call` (a binding of this version against the stand-in
  library of the previous minor).

**The old calls** (every pull request):

- `the_old_calls_answer_as_before`: the corpus's goldens hold column names and rows only
  (`cases/*/*.tsv`), and its runner is the TypeScript package's. So the first pull request adds a Mojo
  runner in `src/sdk_exec/tests` that runs every case through the engine call of `komira_sql_stream_run` (removed 2027-01-01) and
  records, per case, the status, the Arrow schema with its nullability, the number of batches, and a hash
  of the rows: in order for the corpus's `-- order: query` cases, and of the rows sorted for its
  `-- order: rows` cases (4,110 of the 6,393 results, the corpus README), whose row order depends on the
  schedule today, as the corpus's own runner treats them. It writes them, in its first commit and at
  `main`, as 32 golden files beside the corpus, one per shard of the cases by path. From then on the same
  runner, sharded the same way, compares each case with its golden after every pull request. One batch
  per answer, one batch of no rows for an empty answer, and every refusal at the call, as today.

**The bindings** (the Python and Node pull request):

- **Python:**
  - `sql_is_unchanged`: every Python test of `sql()` passes unchanged, with `komira_sql_open` in the
    library;
    - `stream_raises_for_an_error_before_the_first_batch`;
  - `read_csv_chunks_are_pyarrow_tables_of_up_to_n_rows` (the CSV pull request): `read_csv(path,
    chunksize=1000)` over a CSV file of 2,500 rows yields three `pyarrow.Table`s of 1,000, 1,000 and 500
    rows, in file order, whose concatenation equals `read_csv(path)`'s rows; `iterator=True` yields the
    same; a chunk that spans two engine batches holds them as two chunks of the table, with no copy;
  - `to_reader_raises_komira_error_for_a_late_error`, with the exact message, and the code and step from
    the handle;
  - one Ctrl-C test per terminal (`ctrl_c_during_to_reader_cancels_the_run`, and the same for `to_arrow`,
    `to_pandas`, `to_polars` and the repr);
  - `releasing_the_result_stops_a_capsule_consumer`, where DuckDB reads `__arrow_c_stream__` on its own
    thread, the Result is released (deleted) mid-read, and the consumer's next read returns the cancelled
    error;
  - `repr_reads_only_the_rows_it_shows`, by the run's claim count, read through a test hook;
  - `releasing_the_last_share_from_a_finalizer_joins_cleanly`: drop the session, then let the garbage
    collector release the last open reader. The stream's thread has signalled its end, the worker threads
    are joined, and the process's thread count returns to what it was before the session;
  - one test per row of §5.11 through `stream()`, whose answer arrives;
  - `a_copy_through_stream_writes_its_file_though_the_result_is_never_read`: `stream("COPY ... TO ...")`,
    the `Result` dropped unread, and the file complete.
- **Node:** `breaking_out_of_the_iterator_ends_the_run`, `abort_while_reading_rejects_next`,
  `a_collected_result_is_released_on_the_session_thread`, one test per row of §5.11 through `stream()`,
  whose answer arrives and equals the materialised one,
  `a_copy_through_stream_writes_its_file_though_the_result_is_never_read`,
  `a_streamed_result_reads_and_releases_after_session_close` (a streamed `Result` read to its end after
  `session.close()`, and another released by `return()` after it, both on the session's native thread,
  which then stops), and `sql_is_unchanged`.
- **The plan pull request:** `a_plan_with_a_write_target_opened_and_never_read_writes_its_file`, through
  `komira_plan_open` in the C driver and through `to_parquet` and `sink_parquet` in Python.

### 9.3 Why this list is complete

Each promise of §5 and §6 has a test that fails when the promise breaks:

- **The bound:**
  - the claim count, one claim per worker in the first dispatch, the always-allowed claim and the
    one-step reservation;
  - the first batch, a growing projection, and a shared buffer counted once;
  - resident memory for a scan, a table in memory and a sorted root, each with a control that shows the
    measurement sees the memory;
- **What a stream holds:** a finished stream holding only its queue, for every way a run can be over; an
  unread stream that does not make a later sort fail; each run's own pool tally; a ninth running stream
  refused by name (`a_ninth_running_stream_is_refused_by_name`); and a session closed with streams
  open.
- **The file window:** a file truncated in place, a remote object replaced, and a mapping-backed column
  copied when it is queued.
- **Dispatches:** the last pipeline built once, a refused source asked again, a published output taken
  once, a union concatenated once, footers read once, a limit counted across dispatches, and a spent
  limit ending the stream.
- **Limits:** the trailing cut over every column type, `LIMIT 0`, and a materialised join with a limit
  stopping early.
- **Early stop:** release (with its thread ended, and the handle and its other streams left
  alive), the trailing `LIMIT`, and `break`.
- **Late errors:** the 37th call, the lower position, a decode error at its claim (generated and
  Parquet), the failing claim's own chunks, an error that stays after a cancel, the code and step from
  the handle, and an export refusal at its batch.
- **Cancel:** from another thread, while waiting for the dispatch lock, during a breaker, inside a `COPY`
  in open, and through Ctrl-C on each terminal. Early release through pyarrow's `close()`, the context
  manager, a closed generator and a collected `Result`. Also the end staying the end
  after a cancel.
- **Order:** the schedule test and the split row group, with the source modes that would break order
  tested apart.
- **Export and import:**
  - the offset rules for every type the cut serves, and a root breaker's nested and large columns handed
    out uncut;
  - an array with a non-zero offset;
  - the importer's window for fixed-width, dictionary and string arrays, and with nulls;
  - sorted streams registered back with fixed-width and with string columns.
- **Schema:**
  - `get_schema` waiting for the first batch, every field nullable, a file with the large-string hint, a
    nested result, and the empty answer's schema;
  - a file set that disagrees, nested properties included; an empty nested result through both paths; the
    conformance sweep; a converted width and a split batch;
  - one disagreement per compared property, and an unexportable type.
- **Effects:** a `COPY` opened and never read (in C, Python and Node), a plan with a write target opened
  and never read, a `COPY` that fails at open, and a `COPY` cancelled inside open.
- **Also:** every shape of §5.11, lifetime (against the context, against release and against a
  finalizer), concurrency on one context, the old calls' answers unchanged over the whole corpus, the
  empty answer, both directions of version skew, and each binding's own mapping.

The boundaries are an empty answer, `LIMIT 0`, one batch, a claim larger than the limit on bytes, a first
dispatch that yields nothing, an error in the first claim, a cancel before the first dispatch, a cancel
after the
end, and a release before the first `get_next`.

## 10. Pull requests

Every dependency a pull request below relies on was checked against the `deps` lists of `src/*/BUCK` at
`main`, walked to their full closure: each edge it uses exists already, and none closes a cycle. The one
place that would have needed a new edge, the channel's wake flags in `arrow_ipc`, is placed in
`sdk_exec` instead (the fourth pull request). The version-changed error of the remote check is a
constant in `fs`, which the S3 and Azure file systems already depend on, so `parquet_scan` needs no edge
to `objectstore`.

The first five pull requests are each tested alone, and each leaves the tree working, in this
order. The third is itself split into several. Each lists every part of the mechanism it needs from the
engine, and the libraries it changes.

- **The first pull request, in `sdk_exec`, `pipeline_exec` and `async_rt`.** No streaming yet.
  - The shared engine: the worker runtime moved behind the dispatch lock, the context's one pool, the
    context's counter of outstanding bytes across its running streams, the count of running streams, and
    the shared engine held by `ArcPointer` (§5.9, §5.10).
  - The builder drawing its operators' reservations from the context's pool, with a per-run tally layered
    over the pool's shared counter, and the end-of-run check reading that tally (§5.3). Today
    `set_memory_budget` replaces the pool (`real_builder.mojo:351-355`).
  - The dispatch lock taken around each `run_segment` call through `SegmentBuilder`'s two defaulted
    methods, which `RealBuilder` implements, a queue of tickets handed on in order, waited on in steps of
    1 ms that re-read a token (§5.9).
  - The shared engine's counter of outstanding bytes across its running streams and its count of running
    streams, both 0 until streams exist (§5.3, §5.10).
  - The goldens of `the_old_calls_answer_as_before` (§9.2), generated at `main` in this pull request's
    first commit, before any engine change. The one call site of `ctx.runtime.dispatcher()` and
    the tests that reach `EngineContext.runtime` change with it.

  Tested by today's tests, unchanged, `a_waiting_sql_runs_after_the_dispatch_in_progress` and
  `each_run_checks_its_own_pool_tally`. A user sees nothing.
- **The second pull request, in `pipeline_exec`, `morsel`, `arrow`, `byte_buffer`, `column_kernels` and
  `arrow_ipc`.**
  - `run_plan` split so the stream's own thread can run everything below the root with today's plan
    check, ready set and progress, then hold the root (§5.2). The split depends on the result segment
    being last, with every other segment among its ancestors. The lowered plan puts dependencies before
    their consumers (`lowering/lowered_plan.mojo:159-164`), but nothing checks that the result segment is
    last, and an independent edge (`edge_policy.mojo`) lets a consumer not wait on a dependency. So the
    split adds that check, and it only decides whether a run can stream: a plan that fails it runs
    materialised, through today's `run_plan`, unchanged. The materialised path refuses nothing it runs
    today.
  - `run_segment` split into three calls that keep today's order: build the segment, run one dispatch,
    finish it (tails, `combine` or `finalize`, the pool check). Today's `run_segment` becomes the three
    in a row. The build call takes an operator count, so a trailing limit can be left out of the built
    operators (§5.5).
  - The result sink, with its per-dispatch drain and its forwarder in `PipelineSink`, and the step before
    a batch is queued
    (§5.12): position order, selection, the trailing-limit cut with `_slice_batch_first_n`, the schema
    check, the narrowing, widening and split of a string or binary column's width (new code, §6.3), the
    offset fallback, the copy of mapping-backed buffers, the dropping of empty batches, and a per-batch
    export check split out of `check_record_batch_stream` in `arrow_ipc`.
  - The function in `arrow` that measures the bytes a set of batches keeps alive, each shared buffer
    counted once by its region, and the stream's own counter that the limit reads (§5.3). A buffer's
    region and its mapping's keep-alive are private fields of `SharedAlignedBuffer`
    (`byte_buffer/src/byte_buffer/shared_aligned_buffer.mojo:183-210`), and for a mapped buffer the
    region is an empty placeholder, so the identity is the keep-alive. Only `is_mmap_backed()` (`:1029`)
    and `capacity()` (`:1092`) are public. So the second pull request adds to `byte_buffer` an accessor
    that returns a
    buffer's identity and its whole size.
  - The accounting cell in `morsel`, and the builder method that gives a segment's source and result sink
    the same cell (a materialised run gives none); the limits on reading ahead and their one-step
    reservation, with one claim per worker in the first dispatch, applied to the generated source, and
    the stop for a trailing limit: the result sink's atomic count of selected rows, which the claim step
    reads, so that no new claim is taken once it reaches the limit (§5.5).
  - On the source trait `MorselSourceImpl` (`src/morsel/morsel_source.mojo:41`): `is_exhausted()`,
    `claim_of(position)`, and the claim each worker is decoding, each a defaulted method, so its
    implementors keep compiling unchanged until a later pull request gives them their own: among them
    `ParquetSource` (`parquet_scan/parquet_source.mojo`) and `BatchMorselSource`
    (`op_sources/batch_morsel_source.mojo`), which the third pull request implements, and
    `VTableMorselSource` (`morsel/vtable_source.mojo`), `op_sources/cte_morsel_source.mojo`,
    `NeverMorselSource` (`operator_api/morsel_sink.mojo`), `pipeline_exec/fake_members.mojo`, `NoSource`
    in `pipeline_exec/unused_members.mojo`, and the test sources. (`morsel/streaming_source.mojo` is a
    separate trait and does not implement it.) The forwarders go in `SourceVariant`, `BatchSource` and
    `SinkOutputSource`. The generated source follows the Parquet position encoding.
  - A place for the copies made before a batch is queued to move if the throughput check needs it: the
    mapping-window copy and the schema conversion can run in the workers' `consume` instead of on the
    stream's own thread between dispatches (§5.3).
  - The position of a failing claim kept across `_push`, the lowest-position error slot, and the streamed
    variant of `SegmentRun.fail` (§5.2, §5.7); `PipelineExecution`, which that variant uses, is in
    `morsel`.
    - An accessor for a limit's spent budget, and the check after each dispatch that ends the run once a
    non-trailing limit's budget is spent (§5.5).
  - A builder call that drops a finished non-root segment's parts once it has published its output, which
    the stream's thread makes, so a join's build side below the last pipeline is freed when its segment
    finishes (§5.3).

  Tested with the fake dispatcher, the generated source and the counting builder (§9.2, the groups on
  dispatches and
  on the step before a batch is queued), with no file and no C call. A user sees nothing.
- **The third pull request, split into several, each tested alone, in this order:** the Parquet and
  in-memory limit on claims with the per-chunk sizes and the resident move (in `parquet_scan`, `parquet`,
  `parquet_api`, `op_sources` and `pipeline_exec`); the file-set comparison; the local file check and its
  stat (in `parquet_scan`); the remote version check (in `fs`, `parquet`, the S3 and Azure file
  systems and `so`'s `StoreFs`, with a fake store for its tests); and the importer's window copy (in
  `arrow_ipc`).
  - The Parquet source of a streamed run opening a file, and cloning its workers' readers, when the first
    claim in it is taken, and closing it after its last claim, with every footer still read when the
    source is built (§5.3). A streamed run asks the metadata cache for no mapping pin:
    `get_or_parse_shared_via_fs` already takes the pin as an argument (`True` at
    `parquet_reader_factory.mojo`'s `open`), so the source passes `False` through a new field of its
    options, and the cache's `_ensure_mmap_pin` maps nothing for it.
  - A streamed Parquet source does not take the cursor-grain route. Its gate is process-wide
    (`set_cursor_grain_enabled`, `cursor_grain_feed.mojo:483`), so a streamed source is built with a
    per-source option that turns the route off for it alone, whatever the gate says, so that a claim
    stays the one unit the accounting of §5.3 and the order of §5.4 count, as the row-range split stays
    off.
  - The limit at the Parquet cursor (`_claim`), and the stop once a trailing limit's row count is
    reached, with stride 1 and no row-range split for a streamed run, given through a new parameter of
    both `build_parquet_source` (local) and `build_parquet_source_on`.
  - The limit at `BatchMorselSource`'s slot claim, and the same stop once a trailing limit's row count is
    reached, with a new stride option on `BatchMorselOptions`. So a stream over a resident table, a
    breaker's output, a `UNION ALL` or a whole-decoded CSV, JSONL or Iceberg file stops early as the
    Parquet scan does.
  - For both: `None` on a refusal that leaves the source askable next dispatch, `is_exhausted()`,
    `claim_of(position)`, and the claim each worker is decoding.
  - The per-chunk size accessor for a projection's column chunks, and the in-memory source's per-slot
    size array, for the claims' estimates (§5.3).
  - The comparison of a file set's columns across files when the source is built, nested properties
    included (§6.3).
  - The check of each file before each claim, in streamed runs only: the existing
    `FileIdentity.stat_path` of `byte_buffer`, comparing a local file's device, inode, size and
    modification time; and the remote version check: the footer read returning the tag its answer
    carried, kept in the metadata cache with the footer, and a footer's second request (S3's exact read,
    Azure's ranged GET after its HEAD) carrying the first answer's tag; a defaulted `FileSystem` method
    that pins a handle to a given tag, which S3's handle already supports and `AzureFs` gains with its
    `If-Match` reads; in `azure_blob`, `AzureStore.get_range` given an optional `If-Match` and its 412
    made an error of its own, and `AzureFs.read_footer` keeping the HEAD's ETag; the defaulted
    `read_footer_matching`, implemented by S3, Azure and `StoreFs` and called by
    `read_parquet_preamble`'s second request; `StoreFs` forwarding both; a version-changed error constant
    in `fs`, which both file systems raise; and that error mapped to `STREAM_SOURCE_CHANGED` (§5.9).
  - The builder call that counts each resident handle's readers before the first segment, and a resident
    batch read by one segment moved into its source, not copied (§5.3).
  - The importer's window copy, at any offset, with validity rebased (§5.12).

  Tests: §9.2, the sources group, driven through the second pull request's three calls. The file-check
  and remote-version tests of the run group read through `get_next`, so they land with the fourth pull
  request. A user sees little change: Python already copies a top-level column at an offset before it
  registers a table (`python/komira/_arrow.py:131-133`, `:154-156`), and Node's importer takes offsets
  (`node/src/arrow_import.ts:15-19`), so what changes is that a pyarrow table whose nested children are
  at an offset registers without that copy failing.
- **The fourth pull request, in `sdk_exec`, `async_rt` and `engine_runtime`.**
  - The channel between the stream's own thread and the reader, in `sdk_exec`: a struct holding the
    request and answer wake flags, the queue of batches with each batch's claim bytes, the stream's
    accounting cell and the error. Its wake flags use `async_rt`'s `wait_on_address` and
    `wake_one_by_address` (`async_rt/runtime/wake_primitives.mojo:131`, `:170`). It cannot live in
    `arrow_ipc`: `async_rt` reaches `arrow_ipc` through `join_assembly`, `plan_ir` and `scan_source`, so
    an edge from `arrow_ipc` to `async_rt` would be a cycle. `sdk_exec` already depends on `async_rt`,
    `morsel`, `pipeline_exec` and `arrow_ipc`, so the channel adds no dependency. The Mojo tests read
    batches through it.
  - The failed run's error text and step string added to `RunControl` in a shared cell (§6.3), so the
    stream sets them and the C calls of the fifth pull request can read them.
  - The entry for the stream's own thread in `async_rt`'s thread boundary, with an 8 MiB stack (§5.10).
  - The park of the stream's thread: the two wake flags, the 1 ms waits that see a cancel, and the
    process id that refuses a stream used after `fork` (§5.10).
  - `StreamedRun` and `open_sql`:
    - the frame of the stream's thread holds the cache, the pool, the builder, the published outputs and
      the last pipeline, and is dropped when the run is over (§5.2, step 7);
    - every reason to run materialised that the plan shows is decided at open, and the lowered plan is
      never changed;
    - the cap of eight running streams, its place taken atomically at open, and a ninth refused by name
      (§5.10);
    - a trailing `LIMIT` of a streamed run is left out through the build call's operator count, and its
      count goes to the result sink;
    - the stream's child token;
    - a root breaker's output is handed out uncut.
  - The stream's schema from the first batch, with every field nullable, and the empty answer's schema
    built as today's; and the fall-back when a file set disagrees. The conformance sweep with its Mojo
    runner is a pull request of its own after this one (§6.3).
  - Statements with effects run inside open, and the other unstreamed shapes run materialised inside the
    stream (§5.11).
  - The helper in `engine_runtime` that reads the process's anonymous resident memory, and the
    resident-memory tests.

  Tests: §9.1, and §9.2's schema and run groups, through `open_sql` in Mojo. A user sees nothing: no C
  call exists yet.
- **The fifth pull request, in `arrow_ipc` and `so`.**
  - **First, a compile proof.** No `abi("C")` function at `main` is generic: today's callbacks
    (`_exported_get_next` and the rest, `c_data_stream.mojo`) are plain module functions over one fixed
    state type. So the pull request's first commit is a test in `arrow_ipc` that takes the address of a C
    callback instantiated for a fake feed type, installs it in an `ArrowArrayStream`, and calls it
    through the struct. That generic C callbacks compile and run is inferred until that test passes. If
    Mojo refuses it, the fallback keeps every callback a plain function: the exporter's private state
    holds a small table of plain function pointers (next batch, error, cancel, release of the feed) that
    `so` fills from `sdk_exec`'s channel, under the module's `# FFI-BOUNDARY:` comment, and no public
    signature carries a pointer.
  - The incremental exporter state in `arrow_ipc`, generic over a small trait of its own, a feed that
    hands the next batch or the end, the error's errno and text, and a cancel. The C callbacks are the
    exporter's functions instantiated for the feed's type, so `arrow_ipc` names no type of `sdk_exec`.
    `sdk_exec`'s channel implements the feed, and so does a fake feed in `arrow_ipc`'s own tests, which
    test the exporter's returns with no engine. `so` instantiates the exporter over `sdk_exec`'s channel.
    No new dependency: `so` already depends on both.
  - `komira_sql_open`, `komira_run_error_code` and `komira_run_error_step` (the next minor), reading the
    cell the fourth pull request added.
  - The throughput measurement, the fifth pull request's gate (§5.3), and the small-batch measurement
    (§5.12).

  Tests: the C-interface tests of §9.2. After it, a C caller can stream. Python and Node do not call it
  yet.

The pull requests after them:

- **The Python and Node pull request: Python and Node read streams.** `sql()` stays whole (§12, decision
  29).
  - `Session.stream(query)` in Python and `session.stream(query)` in Node, through `komira_sql_open`,
    with the first-batch pull. `sql()` is unchanged.
  - Every terminal of a streamed `Result` reads on the helper thread, and the `Result` keeps the run
    handle.
  - It also brings `to_reader()`'s wrapper, and Node's iterator, `signal`, finalizer and late-error path
    (§7.2).
  - **What a user sees change.** One new public method, `stream()` (`Session.stream` in Python,
    `session.stream` in Node), marked as an interface change. A stream ends early through pyarrow's and
    Python's own protocols and Node's `return()` (§7). A streamed `Result`'s schema marks every field
    nullable (§6.3, §7), which the changelog entry and `stream()`'s docstring say. Results of `sql()`
    change in nothing. The docs that say `to_reader()` reads only what is asked change with it.
  - **How streaming is turned off if it misbehaves.** A caller stops calling `stream()`. `sql()` never
    streams, so it needs no switch.
  - **Until this pull request, no user of Python or Node sees streaming at all.** Only C callers can
    stream after the fifth pull request.

  Because §5.11 runs every statement with effects inside open, and every unstreamed shape materialised
  inside the stream, no statement is left undone after this pull request, and none that works today
  fails, except in the named cases §6.3 lists. Results of `sql()` meet none of them (§12, decision 29).
- **The plan pull request.** `komira_plan_open` (the next minor) and `open_plan`. `komira.pl`'s
  `collect_batches` streams, with its chunks made to `chunk_size` rows in the binding (§7.1).
  `DataFrame.materialize()` and `collect()` stay whole (§12, decision 29). The
  pandas `to_*` and polars `sink_*` writers run inside open.
- **The CSV pull request: a CSV source that streams.** It claims byte ranges cut at line ends, decodes
  one range per claim, and keeps the types inferred at open. Then `read_csv(chunksize=n)` and
  `iterator=True`, each chunk a `pyarrow.Table` of up to `n` rows (§11). Tested by
  `read_csv_chunks_are_pyarrow_tables_of_up_to_n_rows` (§9.2).
- **The writes pull request: streamed writes.** `COPY ... TO` and the SDK writers as a streamed run with
  an in-engine writer (§8), still run to completion inside open.
- **The read-ahead pull request, if measured.** The stream's own thread starts the next dispatch by
  itself when half the bound is free. It is built only if a later measurement (a slow reader, or a query
  the throughput check did not cover) shows the idle time matters (§12, decision 2). If the fifth pull
  request's own throughput check needs it, it is built there instead (§5.3).
- **Later pull requests.**
  - The keyed join probes split their output into chunks, as CROSS does, and a probe in the last pipeline
    streams.
  - The JSONL and Iceberg sources claim parts of a file instead of decoding it whole.
  - A `UNION ALL`'s branches stream into the union.
  - The limit goes on the row-range split's counter, so a streamed scan may split large row groups
    (§5.4).
  - Charging a source's copy and cut, and a join's build side, to the pool, for every run.
  - Exporter and importer offset support for the variable-length, nested and union types, if anything
    comes to need it (§5.12).
  - A cancel check inside a sort, merge and combine.

The first five pull requests touch the libraries each names. This document is their design, as a change
across several packages needs one. The CSV pull request and the writes pull request do not depend on each
other.

## 11. The chunk of `read_csv(chunksize=n)`

**Decided: a chunk is a `pyarrow.Table` of up to `n` rows** (§12, decision 31). `read_csv(chunksize=n)`
and `iterator=True` are left out until streaming is done: they need a CSV source that streams, a later
pull request (§10). When they come, each chunk is an Arrow type, not a type of komira's own:

- **Why Arrow.** The engine's answer is Arrow already, every stream's batch is a `pyarrow.RecordBatch`,
  and pyarrow is in every environment the package runs in, the examples' included (they have only pyarrow
  and protobuf, `python/docs/tasks/BUCK`). A chunk of komira's own would be a second result type, and it
  would need an in-memory scan in the plan wire that does not exist today
  ([dataframe_surface_verbs.md](dataframe_surface_verbs.md), `scan_in_memory` not built).
- **Why a `Table`, not a `RecordBatch`.** A chunk of `n` rows can span several of the engine's batches,
  which are one morsel each and are not coalesced (§12, decision 22). A `Table` holds those batches as
  its chunks without a copy; only the batch that crosses the count is sliced, which is also without a
  copy. The stream's own batches stay `pyarrow.RecordBatch`.
- **Where it departs from pandas.** pandas' `read_csv(chunksize=n)` yields pandas `DataFrame`s, so pandas
  code written against a chunk (`chunk[chunk.x > 0]`) does not run on a komira chunk as it is. The caller
  writes it with pyarrow (`chunk.filter(...)`), or turns a chunk into pandas with `chunk.to_pandas()`
  when pandas is installed. The docstring of `read_csv` and the task page for a CSV larger than memory
  (rank 28, `docs/tasks/`) say so.

## 12. Decisions taken

Each is decided here so the pull requests can start, with its reason.

1. **The model is dispatches pulled by the reader** (§5.1). It fits the fork-join executor unchanged. No
   worker and no lock waits on a reader, so a stream read back into its own context cannot deadlock. A
   blocking queue would hold the context's dispatcher while a reader pauses. Pull per batch would lose
   either the parallelism or a dispatch per batch.
2. **No read-ahead for now** (§5.1). The engine idles while the reader works. Whether that matters is
   measured in the fifth pull request. The stream's own thread starts dispatches by itself only if a
   measurement shows
   it matters, at the cost of a release that waits for the dispatch in flight.
3. **The bound is fixed by the engine** (§5.3). No caller sets the limit on claims or the limit on bytes
   until a user shows a case the default serves badly (no speculative knob). The default sizes the limit
   on bytes from the scan's row groups, so that every worker can be busy.
4. **No unordered stream** (§5.4). A stream's order is the materialised order, and DuckDB's with its
   default settings. Handing batches out unordered would be faster only by the wait for a dispatch's
   slowest claim, and it would need a second path before a batch is queued. polars'
   `maintain_order=False` is refused by name.
5. **A stream returns after its first batch** (§7.1). `stream()` pulls the first batch before it returns.
   Errors before the first batch stay at the call with their code and step, so code that catches errors
   around the call catches every error a query meets before it produces rows. The cost is that the call
   runs one dispatch, or the breakers, even when nothing is read. Opening without a pull would move every
   execution error to the reads. That results read whole by default, and a stream is asked for, is
   decision 29.
6. **The plan door's streamed cancel is `komira_plan_open`** (the plan pull request).
   `komira_plan_stream_run` (ABI 1.12) gives the materialised plan door the run handle
   `komira_sql_stream_run` (removed 2027-01-01) gave SQL, so frames have cancel and progress before a stream does;
   `komira_plan_open` is the streamed call beside it, as `komira_sql_open` is beside
   `komira_sql_stream_run` (removed 2027-01-01).
7. **A shape that cannot stream yet runs materialised inside the stream, and a statement with effects
   runs to completion inside open** (§5.11). Neither is refused, so the bindings need no fallback of
   their own, and a stream breaks no statement that works today except in the named cases §6.3 lists (a
   held stream whose file changed or whose credentials expired, and a later batch that disagrees). A
   statement with effects must not depend on the caller reading: a C caller that opens a `COPY` and
   releases the stream unread still has its file, and learns of a failure from the open call.
8. **One operator pool per context, with a tally per run; what a stream holds for its reader is not
   charged to it** (§5.3). Two runs can now be open on one context, so their operators share the
   context's budget, and the dispatch lock keeps them from running at once, as today. Charging a stream's
   held batches to the pool would let an unread `Result` make another query's sort fail where it runs
   today. So a stream's held bytes are bounded by its own limits instead, outside the pool, as today's
   answer is. There is no cap on open results, as there is none on today's. Only streams whose run is
   still going are capped, at eight (decision 26).
9. **Each running stream has its own thread, whose frame holds the run, and the frame goes when the run
   is over** (§5.10, §5.2 step 7). Some sources can be taken or built only once, a limit's budget must
   survive every dispatch, and the builder borrows the cache and pool from the frame that made them. A
   frame that lives as long as the run satisfies all three without a pointer type or a change to the
   builder. Dropping it at the run's end, not at release, means a finished `Result` holds only its queue,
   as today's holds only its answer. Holding the cache and pool by shared ownership instead would avoid
   the thread, at the cost of a larger change across two libraries' generic parameters, and stays open.
10. **The stream's schema is the first batch's, as today, with every field nullable** (§6.3). The lowered
    plan carries no schema, and a schema derived from the built last pipeline could disagree with the
    first batch after it had been handed out, failing a query that works today. Taken from the first
    batch, it cannot disagree with it, and nested results stream too. The cost is that `get_schema` waits
    for the first dispatch. A file set whose files disagree is found when the last pipeline is built, and
    runs materialised. Every field nullable, because a later batch can carry a null where the first had
    none. The conformance sweep looks for any later disagreement on real queries.
11. **A late error's code and step are on the run handle** (§6.3), read by `komira_run_error_code` and
    `komira_run_error_step`, which the fifth pull request adds, over the code and step the fourth pull
    request stores in `RunControl`. A binding never parses the text, and the context's last error, which
    a stream outlives, is not overloaded. `ENOMEM` is used for `MEMORY_BUDGET_EXCEEDED`, so a raw
    consumer such as DuckDB or pyarrow sees a memory error, and `EIO` for every other engine error.
12. **A failed stream stays failed.** Every `get_next` after an error or a cancel returns the same errno
    and text. Arrow defines no stream that resumes.
13. **An error's position decides, not its time** (§5.7). It makes the rule about which call returns the
    error deterministic, at the cost of letting the claims being worked on finish after an error.
14. **The limit sits at the source's claim, and a claim and its reservation are one step** (§5.3, §5.4).
    A claim is the unit that is either wholly in one dispatch or wholly in a later one, which keeps order
    across dispatches without a window.
15. **A streamed run claims one unit per cursor move** (§5.4). The claim order and stealing are not used
    by the real builder today, so stride 1 costs only the adaptive stride of up to 32 claims per move,
    which the throughput check measures. A window instead would cost memory the bound would have to
    cover.
16. **The importer copies the window of an array at any offset, with its validity rebased** (§5.12). The
    importer copies by design, so taking the offset costs nothing extra, and keeping it would copy each
    morsel's prefix. The step before a batch is queued does not copy the zero-copy slices, which would
    cost every query. It
    copies only a column of another type left at an offset, which the morsel split does not produce.
    Every batch meets the per-batch export check before it is queued, on every path.
17. **Only a trailing root limit of a run decided to stream moves to the step before a batch is queued,
    and it is cut with the limit operator's own function** (§5.5). The lowering and the plan wire are
    unchanged. A run that runs materialised keeps the plan's own limits, so a join with a limit stops
    early as today. A limit with an operator above it stays an operator whose budget, made once, counts
    every dispatch. The stream's own thread ends the stream once that budget is spent, so later
    dispatches do not decode the rest of the input for nothing.
18. **A root breaker's output is handed out uncut, as one batch** (§5.6). The in-memory cut refuses
    nested and large columns that a breaker's output can hold, so cutting it would fail queries that work
    today. The output is in memory whole already. Handing it out in pieces waits for a cut that serves
    every type.
19. **A file set whose files disagree on a column runs materialised, decided when the last pipeline is
    built** (§6.3, §5.11). The source has every footer by then and nothing has run, so falling back costs
    the footers read twice. Without it, a later batch would disagree with the schema after earlier
    batches were handed out.
20. **A resident batch read once is moved into its source** (§5.3). It removes one of the two copies
    today's engine makes, for materialised runs as well.
21. **The dispatch lock is taken around each segment of a materialised run, and around each breaker,
    build and dispatch of a streamed run, only by streams' threads and caller threads, and its wait is
    cancellable** (§5.9).
22. **No empty batch is handed out by a stream, and batches are not coalesced** in the first five pull
    requests. A morsel's output is the unit. The fifth pull request measures what small batches cost.
23. **A stream cancels a child of the run handle's token, never the handle's own** (§5.2, §5.8). A cancel
    of the handle is permanent and reaches every run given it, so an early release or a limit's end must
    not use it.
24. **The first dispatch takes one claim per worker** (§5.2, §5.3). Two claims per worker would make
    every `stream()` and every `LIMIT` decode and hold about twice the row groups today's run does before
    its first batch.
25. **A stream refuses a changed file by name, and hands out no batch that refers to a mapping** (§5.9,
    §5.12). A file truncated in place under a live mapping crashes the process. The check before each
    claim turns that into `STREAM_SOURCE_CHANGED` for the stream's life, leaving only one claim's decode
    exposed, as a materialised run's reads are today. The copy made when a batch is queued keeps a
    reader's batches out
    of the file's reach.
26. **A context runs at most eight running streams (each with its own thread), and a ninth is refused by
    name** (§5.10). Threads and file mappings must be bounded by construction. Waiting for a free place
    could deadlock a caller that holds the others unread. A refusal fails no query that works today,
    because a stream is asked for and `sql()` still answers the same query whole. Running the ninth whole
    inside its stream was not chosen: the caller who asked for a stream would get today's memory without
    being told.
27. **A NULL run handle is allowed** in `komira_*_open`. Release still cancels the stream's own token.
28. **The old run calls stay as they are, and no pull request rebuilds them** (§6.5). `sql()` runs them,
    and keeps today's behaviour (decision 29), so its answer, batches, order and schema stay byte for
    byte today's. Rebuilding them over the streamed run would change the batch count and which rows a
    final `LIMIT` keeps. They keep their schema rule (the first batch's), their one batch of no rows, and
    every refusal at the call.
29. **Results read whole by default; a caller who wants batches asks for them** (§7). `sql()` keeps
    today's behaviour and returns the whole answer. A stream is asked for when the query runs:
    `Session.stream(query)` in Python, `session.stream(query)` in Node, `collect_batches` in `komira.pl`,
    `komira_sql_open` and `komira_plan_open` in C. A finished answer cannot fail, but a stream's run
    outlives the call, so a stream held unread and then read can fail where today's answer cannot: its
    local file rewritten in place or only touched, or its remote object replaced
    (`STREAM_SOURCE_CHANGED`, §5.9), or its S3 or Azure credentials expired (the session's store never
    refreshes them, `src/so/store_fs.mojo:220`). Each fails by name, at the read, after the batches
    before it. Under this decision only a caller who asked for a stream meets them, so every query that
    works today through `sql()` still works, unchanged, and the promise of §6.3 holds for the default
    path. Not chosen:
    - streaming by default, which gives every scan bounded memory without asking, but lets a notebook's
      held results fail as listed;
    - streaming by default with unfinished streams run to their end into memory when the session does
      something else, which still fails a result whose file something outside the session rewrites, and
      makes the next query pay for the previous one's rest.

    The cost is a second way to run a query, and that users get streaming only by asking. The examples
    (`docs/tasks/`) are unchanged; the one task that reads more than memory (rank 28, "process a CSV
    larger than memory") uses `Session.stream` once a CSV source streams.
30. **The logical plan is the same for a streamed run as for a materialised one.** No plan or envelope
    field says whether to stream. Streaming is a property of the call that runs the plan
    (`komira_sql_open`, `komira_plan_open`), so one plan runs either way, and the plan wire, the lowering
    and their goldens are unchanged (§5.5, decision 17).
31. **A `read_csv(chunksize=n)` chunk is a `pyarrow.Table` of up to `n` rows** (§11). An Arrow type, not
    a type of komira's own: the answer is Arrow already and pyarrow is always installed. A `Table`
    because one chunk can span several engine batches without a copy; the stream's own batches stay
    `pyarrow.RecordBatch`. It departs from pandas, whose chunks are `DataFrame`s; `chunk.to_pandas()`
    gives one.

## 13. Docs this design finds stale

Docs describe only what the code does, so each of these is fixed by the pull request that changes the
behaviour, not here:

- `Result.to_reader()`'s docstring says it "reads its batches as they are asked for". That is true of the
  reader, and not of the engine, which has computed them all. The Python and Node pull request rewords it
  to say that a `sql()` result reads an answer already computed, and that a `stream()` result reads its
  batches as they are asked for.
- `Session.close()`'s docstring says it "frees the context, after the call running on another thread, if
  any, returns" (`python/komira/_session.py:434-436`). With a stream running, closing frees the context's
  share, but the worker threads stop only when the last running stream's run is over or released (§5.10).
  The Python and Node pull request says so in the docstring.
- [libkomira_run_abi.md](libkomira_run_abi.md) §5 ("Materialized first") and §10 (`ECANCELED` "when one
  exists") point forward to this document once the fifth pull request lands.
- The `read_csv` task page (rank 28, "process a CSV larger than memory") says `to_reader()` reads batches
  as they are asked for. It is fixed with the Python and Node pull request and the CSV pull request.
