# The work-stealing runtime: a runtime for a service that shares its host

Status: design, not built. **EXISTS** names code on `main`; **NEW** names code this design adds.
The runtime this document describes is `WorkStealingRuntime`, the conformer that
`MODEL_WORK_STEALING` in `src/async_rt/src/async_rt/runtime/runtime_trait.mojo` reserves. The engine keeps
`PerCoreAsyncRuntime` ([async_runtime.md](async_runtime.md)). This runtime is a second one beside
it, not a replacement.

## The end state

tokio's multi-thread scheduler is the default answer for every piece of this runtime. Each
section says what it copies from tokio, and where it departs, it says what in Mojo or in komira
forces the departure: Mojo has no `Send` check, a komira task is an explicit state machine and not a
future, the runtime conforms to komira's `Runtime` trait, and komira bounds every queue.

A service that shares its host with other processes builds a `WorkStealingRuntime` and runs its
tasks on it. The end state has these properties:

- **Workers are not pinned.** The runtime starts one worker thread per logical CPU that the
  process may use. It reads that number from `host_probe`: the affinity mask, capped by the cgroup
  `cpu.max` quota. A config value overrides it. The runtime never sets a thread's affinity.
- **Any worker runs any task.** Each worker has a small fixed local queue. One global queue takes
  work from outside the runtime and the overflow of full local queues. A worker with no work
  steals half of another worker's queue.
- **Any worker resumes any task.** There is one reactor for the whole runtime. A completion goes
  to the task, not to a worker. The task then goes onto a queue that every worker can take from.
- **An idle worker sleeps.** A worker that finds no work after one round of stealing parks at once.
  It does not spin. A new task wakes one worker, never all of them. An idle service uses close to
  no CPU.
- **Blocking work has its own threads.** File I/O, file-system requests and hashing run on a
  blocking pool. The pool has a fixed number of threads and a bounded queue. Both come from
  config. The pool never grows.
- **Everything is bounded.** The number of live tasks, the number of reactor registrations and
  the blocking queue each have a limit from config. Past a limit, the call that asks for more
  gets a named error at once. Nothing grows without a limit.
- **The OS decides the CPU share.** The runtime reserves no cores. A service gets its share
  through its cgroup (`cpu.weight`, and `cpu.max` when the host sets a quota). The runtime exports
  counters, so a test can see starvation.

The problem it solves: in `PerCoreAsyncRuntime` every task stays on the worker that started it,
and each worker owns its reactor ([async_runtime.md, "Why does every task stay on one
worker?"](async_runtime.md#why-does-every-task-stay-on-one-worker)). On a host where other
processes use every core, Linux sometimes gives a worker's core to another process. Then the
queued tasks and the completions of that worker wait, while other workers have nothing to do.
Workers also spin before they park: up to 8,192 turns (`SPIN_LIMIT_MAX` in
`src/async_rt/src/async_rt/runtime/worker.mojo`, whose comment gives about 390 µs) while work keeps arriving,
and 256 turns per window after three empty windows ([async_runtime.md, "How does a worker
loop?"](async_runtime.md#how-does-a-worker-loop)). On a shared host that spin is CPU taken from
the other processes.

## Who uses which runtime?

| Program | Runtime | Why |
|---|---|---|
| The query engine (`src/engine_runtime/engine_runtime_build.mojo`, `build_engine_runtime`) | `PerCoreAsyncRuntime` (EXISTS) | It owns the host or the VM. Fork-join dispatch, claimed task ids and morsel pools balance its load by moving data ([async_runtime.md](async_runtime.md#why-does-every-task-stay-on-one-worker)). |
| A service that shares its host with other processes (for example a storage service next to build jobs that use every core) | `WorkStealingRuntime` (NEW) | Its tasks are long-lived connections and requests of very different cost. Its CPU comes and goes with the other processes. |
| A synchronous caller, a test, one call to a remote API | `BlockingRuntime` (EXISTS) | One reactor on the calling thread ([async_runtime.md](async_runtime.md#which-runtimes-implement-the-runtime-trait)). |
| A server on Cloud Run or on AWS Lambda | `GcpCloudRunRuntime`, `AwsLambdaRuntime` (EXISTS) | One request at a time per instance. |

**How a program gets its runtime.** A build setting chooses the runtime, not code. A program
says in its `mopm.toml` where it runs: on AWS Lambda, on Cloud Run, as a server that shares its
host, or as a server that owns its host. mopm passes the setting to the compiler, and one komira
entry point builds the matching runtime. Only that runtime is compiled into the program. The
mechanism is mopm's build-settings design (`docs/design/build-settings.md` in komira-ai/mopm).

`WorkStealingRuntime` is the runtime for the value "a server that shares its host". The entry
point must be able to build it from that setting: the worker count, `max_tasks`,
`max_registrations`, `blocking_threads` and `blocking_queue` come from the program's config, with
defaults ([open questions](#open-questions)).

### A library never picks or starts a runtime

**Rule.** Only the final program or shared library picks the runtime, through its build setting. A
library takes the runtime from its caller: it is generic over `[RT: Runtime]` and uses the reactor
or `ReactorHandle` its caller passes in. A library never names a concrete runtime type
(`PerCoreAsyncRuntime`, `BlockingRuntime`, `GcpCloudRunRuntime`, `AwsLambdaRuntime`,
`WorkStealingRuntime`), and never builds one inside a call to drive its own I/O.

**Because.** A library compiled against one runtime is wrong under every other: it brings the
runtime the program did not choose into the program. A library that starts a private
`BlockingRuntime` inside a call blocks the thread that called it. On a worker of
`WorkStealingRuntime` that thread is a worker, so the call holds a worker and every task queued
behind it. tokio refuses the same thing: `Runtime::block_on` on a thread that already drives a
runtime panics with "Cannot start a runtime from within a runtime"
([tokio `Runtime::block_on`][tokio-block-on]).

**How it is enforced.**

- **A build lint**, `//:runtime_choice_lint` (NEW, a Zig tool beside `//:pointer_lint`). It reads
  every `.mojo` file of every library under `src/`, outside `tests/`, and refuses a concrete
  runtime type name. Three kinds of package are not read: `async_rt`, which defines the runtimes;
  the entry-point packages, which are the only places that build one (`engine_runtime` and
  `sdk_exec` for the engine, and the komira entry point that the build setting drives); and
  programs. The packages that break the rule today are rows of a known-uses file
  (`tests/runtime_choice_known.tsv`, one package per line in sorted order, beside the pointer
  lint's data files and outside `tools/build/`, so a pull request that removes a row has the two
  lints and what depends on them selected, not the whole check set). The file only
  shrinks: the lint fails on a row whose package no longer breaks the rule, so each fix removes its
  row. No row is added: the pull request's check reads the file at the change base and at HEAD and
  refuses a row whose package the base's copy has no row for, naming the row
  (`tools/build/ci/change/change.zig`, `only_shrinks`), so a new library cannot pass the lint by
  adding its own row. The base's copy at the file's earlier path (`tools/build/lint/`, where it was
  until it moved) is read as the base's copy, so the move itself adds no row. A package renamed with its row is refused too: a package fixes the rule before
  it is renamed. The check reads rows only; a package added to the lint's `not_read` or a known-uses
  file at another path is an edit of `//:runtime_choice_lint` itself, which review reads. Its
  negative cases are the scenarios of `tools/build/lint/runtime_choice_lint_test.zig`, which name
  each runtime type in a library (rule T15).
- **A run-time check**, as in tokio. The C shim of `async_rt` keeps a per-thread "drives a
  runtime" mark (`src/async_rt/src/async_rt/runtime/nested_runtime.mojo`: `mark_thread_drives_runtime`,
  `thread_drives_runtime`). Building a `BlockingRuntime` and `block_on` raise
  `NestedRuntimeError` ("cannot start a runtime on a thread that drives one") on a marked thread,
  so a call that the lint cannot see still fails by name instead of holding a worker. The worker
  threads of `WorkStealingRuntime` set the mark at start (step 4; EXISTS, `_worker_entry` in
  `src/async_rt/src/async_rt/work_stealing/worker.mojo`). The worker threads of
  `PerCoreAsyncRuntime` set it at start too (step 15; EXISTS, `_worker_pthread_entry` in
  `src/async_rt/src/async_rt/runtime/pthread_worker.mojo`). An engine scan of S3 objects builds each worker's S3
  store on its first read, on the worker; the store takes the engine's runtime and a factory of
  its reactors from libkomira (`src/so/store_fs.mojo`, `engine_reactor`), sends on a reactor of
  its own from it, and starts no runtime (EXISTS, `src/objectstore_s3/s3_fs.mojo`,
  `_ensure_stores`). `aws_core` took its step of step 15: it starts no runtime, and its sends,
  streaming sends, credential transports and credential chain take the caller's reactor and have
  no form without one (`src/aws_core/aws_send.mojo`, `src/aws_core/aws_stream.mojo`,
  `src/aws_core/credential_chain.mojo`). The engine's Postgres scan kinds took their step
  (step 15, `db_source_postgres`): they drive their connections on the reactor the engine
  passes (`src/sdk_exec/engine_database.mojo`, `engine_database_reactor`, which `run_plan_batch`
  builds on the thread that runs the plan) and start no runtime. The MySQL scan kinds
  (`src/db_source_mysql/mysql_scan_kind.mojo`) were written that way: they drive their one
  connection on the same reactor (`test_mysql_scan_on_work_stealing` reads a table from a task on
  `WorkStealingRuntime`).

**The packages that break the rule today** (on main at the time of writing). These commands print
them:

```
grep -rlE 'PerCoreAsyncRuntime\[' src --include=*.mojo | grep -vE '/tests/|/test_[^/]*\.mojo$|^src/async_rt/' | cut -d/ -f2 | sort -u
grep -rlE 'BlockingRuntime\[' src --include=*.mojo | grep -vE '/tests/|/test_[^/]*\.mojo$|^src/async_rt/' | cut -d/ -f2 | sort -u
```

- Libraries that name `PerCoreAsyncRuntime`: `azure_blob`, `gcp_firestore`, `http_client`,
  `log_index`, `objectstore_gcs`. (`engine_runtime` and `sdk_exec` also name it; they are the
  engine's entry point and keep it.)
- Libraries that start a private `BlockingRuntime` inside a call: `apns`,
  `broker_coordinator`, `db`, `db_postgres`, `gcp_core`, `gcp_fcm`, `gcp_firestore`,
  `gcp_monitoring`, `gcp_secret_store`, `gcp_wif`, `http_auth`, `http_client`, `iceberg_catalog`,
  `job_supervisor`, `kg_llm`, `notify_client`, `oci`, `secrets_azure`, `secrets_conjur`,
  `smtp_client`, `webpush`, `wns`.

These packages also name a runtime type in code, and the known-uses file lists them too:

- `aws_lambda_http`: its Lambda entry (`src/aws_lambda_http/serverless_entry.mojo`) builds
  `AwsLambdaRuntime`, which belongs to the komira entry point that the build setting drives.
- `http_server`: its Cloud Run entry (`src/http_server/serving/serverless_entry.mojo`) builds
  `GcpCloudRunRuntime`, which belongs to the komira entry point that the build setting drives.
- `relay_sdk`: starts a private `BlockingRuntime` in its client.

Each is one step in the [order of work](#order-of-work).

### The Runtime trait: what is generic over it, and what must change

`trait Runtime` (EXISTS, `src/async_rt/src/async_rt/runtime/runtime_trait.mojo`) has the members `Sink`,
`RUNTIME_MODEL`, `TASKS_ARE_THREAD_PINNED`, `worker_count()`, `poll_completions(worker_idx,
timeout_us)`, `timer_advance(worker_idx, now_ns)`, `timer_now_ns(worker_idx)` and
`signal_shutdown_all()`.

This command, run from the repository root, prints the packages with at least one item generic
over it, outside test files:

```
grep -rlE 'RT: Runtime|Rt: Runtime|\[[A-Za-z_]+ *: *Runtime\]' src tools --include=*.mojo \
  | grep -vE '/tests/|/test_[^/]*\.mojo$' | awk -F/ '{print $1"/"$2}' | sort -u
```

Among them are `async_rt` (the trait and its conformers), the HTTP stack (`http_core`,
`http_client`, `http_server`, `grpc`), the database drivers, the cloud clients, the stores and
services built on them, and the code generators under `tools/build`.

What generic code uses today:

- **`RT.Sink` only.** Outside `async_rt`, generic code uses `RT` only to name `Reactor[RT.Sink]`.
  The caller passes the reactor in as a `mut reactor` argument (for example
  `IoStream.try_read[RT, o]` in `src/http_core/src/http_core/transport/io_stream.mojo`).
- **One model branch.** Before step 12 no code outside tests read `RT.RUNTIME_MODEL` or
  `RT.TASKS_ARE_THREAD_PINNED`, and `HttpClient` always counted its h1 dials in a `PerCorePool`.
  Since step 12 `HttpClient`'s `RT`-generic methods branch with `comptime if RT.RUNTIME_MODEL ==
  MODEL_WORK_STEALING` (`_note_h1_dial` in `src/http_client/client.mojo`): on the new runtime the
  dial is counted in a `SharedPool` (`src/http_client/shared_pool.mojo`), on every other model in
  the `PerCorePool` as before. No other code reads either member.
- **No trait method calls.** Outside tests, no code calls `worker_count()`, `poll_completions`,
  `timer_advance` or `timer_now_ns` through the trait.

So the new runtime conforms to the trait without a change to any generic signature. These changes
are still necessary:

1. **The trait's docstrings.** They claimed that the HTTP client branches on `RUNTIME_MODEL` and
   sizes pools by `worker_count()`. It did not; since step 12 it branches on `RUNTIME_MODEL` to
   pick its h1 pool, and it still does not size pools by `worker_count()`. They also write
   `poll_completions[worker_idx]` as a compile-time parameter; it is a run-time argument. The
   conformer PR corrects them.
2. **`poll_completions` on the new runtime.** The workers drive the one reactor. A call from
   outside takes the driver only if it is free, takes one turn of it (the timers that are due
   fire, then it polls up to its timeout and no longer than the next deadline), and puts every task
   it wakes on the global queue (it is not a worker, so it has no local queue). It returns the
   number of events. A `worker_idx` outside `[0, worker_count())` raises, as on the other
   conformers. `timer_advance` and `timer_now_ns` are stubs on the other conformers; since step 6
   the new runtime implements them on its timer wheel ([timers](#timers)).
3. **The code that keeps per-thread state** must change before it runs on the new runtime. The
   list is in [Where generic code assumes a task stays on its
   worker](#where-generic-code-assumes-a-task-stays-on-its-worker).

## How does it work?

```
 spawn or wake from outside a worker ──► global queue (intrusive list, length ≤ max_tasks)
                                              ▲   │
                         overflow (128 + 1) ──┘   │ batch pop
             ┌───────────────────┬────────────────┴──┐
             ▼                   ▼                   ▼
        worker 0            worker 1            worker N-1     each: LIFO slot + local ring (256)
        ring ◄─steal half─── ring ◄─steal half─── ...           the LIFO slot is not stolen
             │                   │                   │
             └── a parking worker takes the driver if it is free (eager hand-off) ──┘
                                 ▼
              shared reactor (one epoll / kqueue) + registration table + timer wheel
                                 │ event: op id → entry (generation, readiness, waiters) → task
                                 ▼
                     wake(task): ring of the waking worker, else the global queue

 blocking pool: B fixed threads, bounded queue; a result wakes its task through its entry
```

### Tasks and the task state word

A **task** (NEW) is a heap cell with a header and a body. The body is a state machine with a
`step` method, the same idea as `SuspendableHandler` (EXISTS,
`src/async_rt/src/async_rt/runtime/suspendable_handler.mojo`). A step runs until the task parks, yields or
finishes. It returns `PARKED`, `YIELDED`, `DONE` or `ERR`. The runtime resumes no coroutines
([async_runtime.md, "Why are suspensions explicit state
machines?"](async_runtime.md#why-are-suspensions-explicit-state-machines)).

The header holds one atomic 64-bit **state word**. We copy its shape from tokio's
`task/state.rs` ([tokio source][tokio-state]):

| Field | Meaning |
|---|---|
| `RUNNING` | A worker is in the task's `step` now. |
| `NOTIFIED` | The task is in a queue, or a wake came while it ran. |
| `COMPLETE` | The task finished, was cancelled, or failed. Its result is in the join slot. |
| `CANCELLED` | Its token was cancelled; the next run ends it without a step. |
| `JOIN_INTEREST` | A `JoinHandle` exists. |
| reference count | The bits above the flags. |

**References.** One reference is held by each of: the spawner until `spawn` returns; the queue
entry while the task is queued; the worker that runs it, from `run` to the end of the step (the
**run reference**); the `JoinHandle`; each waiter field that holds the task. The cell is freed
when the count reaches zero. `live_tasks` counts tasks that are not `COMPLETE`; it goes down when
`COMPLETE` is set, not when the cell is freed. A queue entry's reference becomes the run reference
when a worker pops the task, so `run` does not change the count.

A waiter field holds the task's **waiter token**, not a reference (step 5; EXISTS,
`src/async_rt/src/async_rt/work_stealing/task_slots.mojo`). The registration table is shared by every task of
the runtime and knows no body type, so a token names a slot of the runtime's task table, one slot
per task it may hold alive (`max_tasks`, made at start), with the slot's generation. The slot holds
the reference. A task's completion frees its slot and moves the generation on, so a token left in
a waiter field names nothing and wakes nothing; a completing task does not visit the waiter fields
it filled.

**Transitions.** Each is one compare-and-swap loop on the state word, never two separate stores:

| Name | From | To | Then |
|---|---|---|---|
| `wake` | idle (not `RUNNING`, not `NOTIFIED`, not `COMPLETE`) | `+NOTIFIED`, reference + 1 | Put the task on a queue ([where](#queues-and-stealing)). |
| `wake` | `RUNNING`, not `NOTIFIED` | `+NOTIFIED`, no reference | Nothing. The worker that runs it sees the bit after the step. |
| `wake` | `NOTIFIED` or `COMPLETE` | unchanged | Nothing. |
| `cancel` | any, not `COMPLETE` | `+CANCELLED`, then as `wake` | The cancelled task is scheduled, so its next run ends it. |
| `run` | `NOTIFIED`, not `RUNNING` | `-NOTIFIED`, `+RUNNING` | The queue reference becomes the run reference. If `CANCELLED` is set, end the task (`complete`) without a step; else call `step`. |
| `to_idle` (after `PARKED`) | `RUNNING` | `-RUNNING`; `NOTIFIED` kept if set | If `NOTIFIED` was set, the run reference becomes a queue reference and the task goes on this worker's ring. If not, the run reference is dropped. |
| `yield` (after `YIELDED`) | `RUNNING` | `-RUNNING`, `+NOTIFIED` | The run reference becomes the queue reference; the task goes at the back of this worker's ring. |
| `complete` (after `DONE`, `ERR`, or a run with `CANCELLED`) | `RUNNING` | `-RUNNING`, `+COMPLETE` | Free the task's slot, which retires its waiter token from every waiter field it filled, free its completion entries, remove its timers from the wheel and free their entries, publish the result or the cancellation to the join slot, lower `live_tasks`, drop the run reference. |

These transitions give two guarantees. A task is in at most one queue at a time. Only one thread
runs a task's `step` at a time. Everything else in this design rests on those two guarantees.

A task keeps in its header the completion and timer entries it holds (waiter fields need no list:
the slot's generation retires its token). Only the thread that runs the task touches that list, so
it needs no lock. This is why a
cancel only wakes the task: the task's own last run clears them, never the thread that cancels.
Descriptor entries belong to their sockets, not to tasks ([the registration
table](#the-registration-table)).

### Worker count

**Decision.** The worker count is the number of **logical** CPUs in the process's affinity mask,
capped by the cgroup v2 `cpu.max` quota, rounded up, and at least 1. A config value
(`worker_threads`) overrides it. Threads are never pinned.

**Because.**

- The service's tasks are I/O and request handling, not vector kernels. Two such threads on the
  two hyperthreads of one core do not lose much to each other. The per-core rule in `host_probe`
  ("two compute threads on one core thrash the ALUs", `cpu_topology.mojo`) is for the engine.
- On a shared host the OS gives out time per logical CPU. When other processes take some of the
  CPUs, a pool sized to the physical cores has fewer threads to schedule on the CPUs that are free.
- The quota cap keeps the pool no bigger than the CPU time the cgroup may use. More threads than
  that only add context switches.
- tokio's default is `std::thread::available_parallelism()` ([tokio `Builder::worker_threads`][tokio-builder]).
  On Linux that function counts the affinity mask and the cgroup quota
  ([Rust std docs][rust-available-parallelism]). We copy the rule.

**How.** `host_probe` (EXISTS) already reads both inputs: `_read_allowed_cpus()` takes the
affinity mask once per process, and `_read_cgroup_v2_quota_cores()` reads `cpu.max` with the same
round-up. But `engine_worker_count(placement)` returns `physical_core_count()`, the engine's
per-core count. So `host_probe` has `service_worker_count(worker_threads)` (EXISTS,
`src/host_probe/src/host_probe/service_workers.mojo`): the logical CPUs of the mask capped by
the quota, at least 1, or `worker_threads` when the config gives it (a value below 1 raises
`WorkerThreadsError`). The rule itself is the pure `derive_service_worker_count`, and the
`cpu.max` text is read by the pure `cpu_max_quota_cores` (`cpu_max.mojo`), which
`cpu_topology.mojo` uses too. On macOS, and when the mask cannot be read, the logical count is
`std.sys.num_logical_cores()`. Because `host_probe` takes the mask once per process, before any
thread is pinned, a pinned thread cannot make the count too small. `available_parallelism` reads
the mask of the calling thread and can undercount there.

**What we do differently from tokio.** tokio also reads the environment variable
`TOKIO_WORKER_THREADS`. We do not read any environment variable: the count is a config value that
the service takes from a flag (rule S2).

**Not done.** The runtime does not call `pin_current_thread_to` or
`confine_current_thread_to`, and it does not read `EnginePlacement`. cgroup v1 quotas are not
read; this is the same as `host_probe` today.

### Queues and stealing

| Queue | Shape | Capacity | Full |
|---|---|---|---|
| **LIFO slot** (EXISTS, per worker, `LocalQueue` in `src/async_rt/src/async_rt/work_stealing/local_queue.mojo`) | one task, touched only by its worker | 1 | The task already in it moves to the ring. |
| **Local ring** (EXISTS, per worker, `LocalQueue` and `Stealer` in `local_queue.mojo`) | fixed ring; the owner pushes and pops, other workers steal | 256 | The owner moves 128 tasks and the new one to the global queue in one batch. |
| **Global queue** (EXISTS, `GlobalQueue` in `src/async_rt/src/async_rt/work_stealing/global_queue.mojo`) | intrusive linked list through the task headers, under a mutex, with an atomic length | no storage limit; its length is at most `max_tasks` | It cannot be full ([why](#why-a-wake-never-fails)). |
| **Spawn limit** (EXISTS, `WorkStealingRuntime.spawn` in `src/async_rt/src/async_rt/work_stealing/runtime.mojo`) | count of live tasks | `max_tasks` (config) | `spawn` raises `TaskLimitError` ("work-stealing runtime: task limit reached (max_tasks=N)"). |

**Where a task goes.**

- **A spawn or a wake inside a step**, on a worker thread: the LIFO slot of that worker. This is
  the message-passing case: the task that was just woken runs next, while its data is in cache.
- **A wake found by the worker that holds the driver** (a completion, a timer): that worker's
  ring, not its LIFO slot.
- **A spawn or a wake on any other thread** (the blocking pool, a thread outside the runtime, an
  outside `poll_completions`): the global queue.

**When a push wakes another worker.** As in tokio's `schedule_local`: a worker calls
`notify_one` ([idle](#idle-park-after-one-failed-steal)) after a push to its ring, and after a push
to its LIFO slot that moved an earlier task out to the ring. Filling an empty LIFO slot does not
notify: the worker runs that task next. A push to the global queue always calls `notify_one`.

**What a worker runs next.** In each turn a worker takes the first of these that has a task:

1. Every `global_queue_interval` turns, the global queue first. This is fairness: tasks from
   outside are not starved by a busy local ring. As in tokio, the interval tunes itself: it is
   200 µs divided by a moving average of step time (weight 0.1 per step), kept between 2 and 127,
   and it starts at 61.
2. The LIFO slot, at most 3 times in a row. After 3 the slot is off until the worker takes a task
   from the ring. This stops two tasks that wake each other from holding a worker for ever.
3. The local ring.
4. The global queue. The worker takes `min(len / workers + 1, free ring slots, 128)` tasks in one
   batch, so one worker does not take all of it.
5. A steal. The worker becomes a **searcher** if fewer than half of the workers are searching.
   It starts at a random worker and tries each other worker once. It takes half (`n - n/2`
   tasks) of the first ring that is not empty. As in tokio, the LIFO slot is not stolen.
6. If the steal finds nothing, the worker parks ([idle](#idle-park-after-one-failed-steal)).

**What we copy from tokio** ([`queue.rs`][tokio-queue], [`worker.rs`][tokio-worker],
[`idle.rs`][tokio-idle], [inject `shared.rs`][tokio-inject], and the scheduler post on
the tokio blog): the 256-slot local ring, the head word with a separate steal position,
steal-half, the overflow of 128 tasks plus the new one, the batch size from the global queue, the
global queue as an intrusive list under a mutex with an atomic length, the LIFO slot and its limit
of 3 polls (`MAX_LIFO_POLLS_PER_TICK`), the random start of a steal, the limit of half the workers
searching, the self-tuning global queue interval (`stats.rs`), and an `event_interval` of 61 for
the driver poll of a busy worker.

**What we do differently, and why.** Only the bound:

- **The global queue is bounded by the spawn limit.** tokio's inject queue has no limit. Ours has
  the same shape, but `spawn` refuses past `max_tasks`, so its length never passes `max_tasks`.
  komira requires every queue to be bounded. (Today `LocalSpawner.spawn` instead retries a full
  queue up to 1,000,000 times with `cpu_pause()` and then raises.) Here no push can fail, and the
  only refusal is the spawn limit, which raises at once.

The LIFO slot is not stolen, as in tokio. A task in the slot of a worker that the OS holds off its
CPU waits for that worker. That window is one task per worker, and it ends when the worker next
runs ([open questions](#open-questions)).

#### Why a wake never fails

A wake must not fail: the completion has happened, and the task must run.

1. The `NOTIFIED` bit puts a task in at most one queue.
2. A `COMPLETE` task is never put on a queue (`wake` does nothing to it).
3. A push to the LIFO slot or the ring cannot fail: a full slot moves its task to the ring, and a
   full ring moves half of it and the new task to the global queue.
4. A push to the global queue cannot fail: it links the task's own header into the list, so it
   needs no storage. Its length is at most the number of tasks that are not `COMPLETE`, and
   `spawn` keeps that at most `max_tasks`.

So the spawn limit is the only place where the runtime says no to a task, and it says it to the
caller who asked for new work. A ring of fixed slots was weighed for the global queue (like
`MorselPool`'s `_VyukovMpmcQueue`, EXISTS in `src/async_rt/src/async_rt/morsel/morsel_pool.mojo`) and refused:
a thread descheduled in the middle of a push or a pop holds its slot, so such a ring can report
full with fewer entries than its capacity.

### I/O: one shared reactor

**Decision.** The runtime has **one reactor** (`SharedReactor`; EXISTS since step 5 with its
registration table and the driver, in `src/async_rt/src/async_rt/work_stealing/shared_reactor.mojo`, and the
driver's turns in `src/async_rt/src/async_rt/work_stealing/worker.mojo`) with one epoll set (kqueue on
macOS), one registration table and one timer wheel. No worker owns it. Whoever holds the
**driver**, a try-lock, may poll the epoll set and advance the timer wheel.

- A worker that parks tries to take the driver. If it gets it, it waits in `epoll_wait` (or
  `kevent`) with a timeout up to the next timer. Otherwise it waits on its own wait word. An unpark
  writes the driver's wake channel if the worker waits in the driver, else it wakes the wait word.
  This is tokio's `park.rs`.
- A busy worker polls the driver with timeout 0 every `event_interval` (61) turns, if the driver
  is free. This is tokio's maintenance step.
- The holder runs no task while it holds the driver. After a poll it records the readiness, puts
  the woken tasks on its ring, releases the driver and only then runs tasks.
- **Eager hand-off.** A worker that comes out of the driver with tasks to run wakes one parked
  worker before it runs them, so that worker can take the driver. tokio has this as
  `enable_eager_driver_handoff`, off by default. We turn it on: without it, while the only worker
  that could poll is running a long step or is held off its CPU, the other workers sit parked on
  their wait words and nobody sees I/O.
- When the last worker parks, the driver is free (no one else holds it), so it takes the driver.
  So while every worker is parked, one of them waits in the driver.
- `notify_one` does not wake the worker in the driver while another worker is parked: it wakes
  the one that parked before it. So while any worker is parked, one waits in the driver. tokio
  wakes the worker that parked last even when it holds the driver; the others then sit on their
  wait words, and nobody polls until one of them parks again or a busy worker's maintenance poll
  comes.

**Alternatives weighed.**

- **Per-worker reactors whose ready tasks other workers can take.** Each worker keeps its own
  epoll set. A completion it reads wakes the task into a queue that others can steal from. This
  keeps today's `Reactor` almost as it is, but it fails the case this runtime is for: when the OS
  holds a worker off its CPU, nobody polls that worker's reactor, and its completions wait for as
  long as the worker is held.
- **One reactor polled by several threads at once.** The kernel allows many threads in
  `epoll_wait` on one set, but every ready descriptor would wake each of them. Only one thread at
  a time holds the driver.

**The risk that is left.** The driver holder can itself be held off its CPU, between the return of
`epoll_wait` and the release of the driver. For that time no other worker can poll. The holder
keeps the driver only for the system call and the wake pushes, never for a task, so the window is
short. A per-worker reactor has the same risk for the whole time its worker is held. tokio has the
same window.

**What we copy from tokio** ([`park.rs`][tokio-park], [`worker.rs`][tokio-worker]): the driver
behind a try-lock; the worker that wins it parks in the I/O and timer driver, the others park on
their own wait word; the unpark rule; the maintenance poll every `event_interval` turns; the eager
hand-off (switched on). There is no spin in tokio's park, and none in ours.

**What we do differently, and why.** A tokio worker waits on a condition variable; ours waits on a
32-bit word through `wait_on_address`, which the repository already has (EXISTS,
`src/async_rt/src/async_rt/runtime/wake_primitives.mojo`).

#### The registration table

A **registration table** (EXISTS since step 5, `src/async_rt/src/async_rt/work_stealing/shared_reactor.mojo`) replaces the per-worker `Worker._ready_cache` and
`SuspendableHandlerDriver`'s parked map. It is a fixed array of `max_registrations` entries
(config). Free entries are kept on a stack under a mutex. A full table makes a registration raise
`RegistrationLimitError`, a named error, to the task.

Each entry has one atomic 64-bit **entry word** that packs a 32-bit generation, a 2-bit state
(`FREE`, `ACTIVE`, `FILLING`), 4 readiness bits (read, write, hang-up, error) and a 16-bit
readiness tick. A completion entry uses the first readiness bit as "result ready"; a timer entry
uses it as "fired". The tick wraps; a task would have to miss 65,536 edges between its read of the
tick and its park for a wrap to hide one. Every change to
the word is one compare-and-swap of the whole word, so a generation check and a state change can
never be split. An entry also has two waiter fields, one for read and one for write, each a task's
waiter token or none ([references](#tasks-and-the-task-state-word)). Each waiter field is one
atomic word: an event takes a waiter with one compare-and-swap to none, and a park that gives up
clears its own token with one compare-and-swap. So there is no per-entry lock. (Step 5 had
descriptor entries only, so the state was `FREE` or `ACTIVE`; `FILLING` came with the completion
entries of step 7, `_Completion` in `src/async_rt/src/async_rt/work_stealing/shared_reactor.mojo`.)

The kernel cookie of an entry is its op id: `OP_ID_ALLOC_BASE + (generation << 24 | entry index)`.
The base keeps op ids apart from the descriptor cookies of today's reactor. The generation wraps
after 2^32 reuses of one entry; a stale event would have to wait in the kernel through all of them
to be taken for a new one.

**Locks.** The runtime has these short locks: the free-entry stack, the task table, the timer
lock, the global queue and the parked list. A thread holds at most one of them at a time, and
never across a system call or a `wake`. A wake runs after the lock that found its task is
released. With no nesting there is no lock order to break.

There are three kinds of entry:

- **A descriptor entry**, one per registered socket or pipe for as long as it is registered. The
  socket object owns the entry, not a task, so a connection in a pool keeps its entry when the task
  that used it ends, and a socket split into a read half and a write half has one entry with a
  waiter for each half. A task only fills a waiter field. It
  is added once with `EPOLL_CTL_ADD`, edge-triggered (`EPOLLET` with read, write and hang-up;
  `EV_CLEAR` on kqueue), as `register_long_lived` does today. Today's per-op registrations
  (`register_read`, `register_write` in `src/async_rt/src/async_rt/reactor/reactor.mojo`) are level-triggered
  and one `epoll_ctl` per wait; they are not used here.
- **A timer entry**, one per pending deadline, in the timer wheel ([timers](#timers)).
- **A completion entry** for a wait with no descriptor: a blocking-pool result, a `oneshot` send,
  a join, a notify. The producer stores the result and wakes the waiter. Since step 11 a join, a
  channel receive, a notify and a lock wait this way (EXISTS, `src/async_rt/src/async_rt/work_stealing/waits.mojo`).
  Their producer may be any thread and knows no task type, so it signals the entry and, if a task
  waits there, posts the entry's index on the reactor's posted list. An entry is on the list at
  most once, so the list never holds more than `max_registrations` indices. A worker drains the
  list after each step, so a wake from a step goes on that worker's ring. Each turn of the driver
  drains it after its poll, and a post that finds the list empty writes the driver's wake channel,
  so a wake from outside the workers reaches a task while every worker is parked.

#### The cross-worker protocol for parking

[async_runtime.md](async_runtime.md#why-does-every-task-stay-on-one-worker) gives the reason
against stealing: "a steal moves a task with state (frame, parked operations, registrations), so
parking needs a cross-worker protocol". This is that protocol. It answers each of the three parts.

- **Frame.** The task's state is its heap cell. A steal moves a pointer to the cell, never the
  state. The state word ensures that one thread runs the step at a time.
- **Registrations.** They belong to the shared reactor, not to a worker. `epoll_ctl` on one set is
  safe from any thread. So a task registers from whichever worker runs it, and the driver holder
  sees every event.
- **Parked operations.** A parked operation is a waiter field in a table entry. Any worker that
  holds the driver can wake it.

The steps for a read on a socket (a write is the same with the write bits):

1. **Register** (once per socket). When the socket is registered, it takes an entry, gets its op
   id and adds the descriptor to the epoll set.
2. **Try.** The task first reads the entry word and remembers the readiness tick. Then it reads
   from the socket. If it gets data, it goes on. If it gets `EAGAIN`, it goes to step 3. The tick
   is read before the system call, so an edge that comes during the call changes the tick.
3. **Park.** The task stores its waiter token in the read waiter field.
   Then, with one compare-and-swap, it clears the read-ready bit only if the tick is still the one
   it remembered. If the tick has changed, an edge came during the try: the task clears its waiter
   field and goes back to step 2. Otherwise the step returns `PARKED`.
4. **Event.** The driver holder reads the event and decodes the entry index and generation from the
   cookie. With one compare-and-swap it checks the generation and the `ACTIVE` state, sets the ready
   bits and adds 1 to the tick. If the generation does not match, the entry was reused and the event
   is dropped. Then it takes the read waiter if the read bit is ready, the write waiter if the
   write bit is ready, and both if hang-up or error is set, and only then wakes them.
5. **Resume.** Any worker pops the task and runs its step, which goes back to step 2.
6. **An event during the step.** It can come at any time after step 1. If it comes before step 3,
   the tick changes and step 3 retries the read. If it comes after step 3, the task is `RUNNING`
   or idle: the wake sets `NOTIFIED` and the task runs again. The event is never lost, and the task
   is never in two queues.
7. **Deregister.** Before it closes the descriptor, the socket's owner calls `EPOLL_CTL_DEL`, then frees the
   entry with a compare-and-swap that sets `FREE` and adds 1 to the generation. It must not close
   first: the kernel drops a closed descriptor from the set by itself, and the `EPOLL_CTL_DEL`
   would then fail. A late event sees the new generation and is dropped (step 4).

**What we copy from tokio** ([`scheduled_io.rs`][tokio-scheduled-io]): one registration per
descriptor, edge-triggered, with its readiness bits and tick in one atomic word, a generation in
the kernel cookie, a waiter per direction, and the rule that clears readiness only if the tick
still matches, which stops an edge that comes between the `EAGAIN` and the park from being lost.

**What we do differently, and why.** tokio stores a `Waker` per direction; we have no futures, so
a waiter field holds a task reference and the wake is the state-word `wake`. tokio's registration
set grows; ours is a fixed table, because komira bounds every queue, and a full table is a named
error. Waits with no descriptor (a blocking result, a join, a channel) use the same entry shape as a
stand-in for a `Waker`.

#### Timers

We copy tokio's time driver ([`time/mod.rs`][tokio-time]); the timers EXIST since step 6
(`Timer` and the driver's turn, in `src/async_rt/src/async_rt/work_stealing/timers.mojo`). The timer wheel (EXISTS,
`src/async_rt/src/async_rt/timer/timer_wheel.mojo`, `TimerWheel`) sits behind one mutex, **the timer lock**. Its
own header says it has one owner and no internal lock; whoever holds the timer lock is that owner.

- A task adds a timer by taking a timer entry, then, under the timer lock, inserting the entry in
  the wheel. The number of timers is bounded by `max_registrations`.
- The runtime keeps the time the driver will wake in a word, `next_wake`, which is written and
  read only under the timer lock. If the new deadline is earlier than `next_wake`, the task writes
  the driver's wake channel after it releases the lock, so the driver's wait ends and it takes the
  new deadline.
- Before it waits, the driver holder takes the timer lock, advances the wheel to now, takes the
  waiters of the timers that fired, sets `next_wake` to the wheel's next deadline, and releases the
  lock. Then it wakes those waiters onto its own ring and waits until `next_wake`. Because the
  insert and the driver both read and write `next_wake` under the lock, an insert either comes
  before the driver sets it (and the driver sees the timer) or after (and the insert sees
  `next_wake` and wakes the driver).
- To drop a timer, a task takes the timer lock, removes the entry from the wheel and frees it.
- `epoll_wait` takes milliseconds, so a deadline is rounded up to the next millisecond, as tokio
  and today's reactor do.

This replaces one `timerfd` per deadline on Linux ([async_runtime.md,
limits](async_runtime.md#what-are-its-limits-and-open-questions)). While every worker is busy, a
timer fires at the next maintenance poll (every `event_interval` turns of some worker). If every worker runs one
long step, a timer waits for the first step to end; the runtime does not preempt a step.

### Thread safety in Mojo

In this runtime a task can resume on a different thread from the one that started it. Mojo has no
`Send` trait, and the repository has no marker for thread safety (no `Send`, `Sync` or
`ThreadSafe` trait in `src/`). The design must say what a task may hold.

**What a task type must satisfy.** A task conforms to `StealableTask` (NEW). The trait has the
`step` method and the result type. A type conforms only by stating it. Its rule: every field is one
of these:

- a plain value (an integer, a `String`, a `List` of plain values),
- an owned heap value (`OwnedPointer[T]`) of a type that keeps this rule,
- a shared value whose shared part is atomic (`ArcPointer` of atomics; a `CancellationToken`
  clone; the producer side of an `mpsc` channel),
- a registration-table op id of the shared reactor.

A task must not hold: a `Pointer`; a worker id or a reactor address
(`TaskContext.worker_addr`, `TaskContext.reactor_addr`); a `Reactor` or `IoSubsystem`;
`MorselStepCtx`; a borrowed erased handle (`make_borrowed_erased`, `StateBoundWork`,
`NestedBorrowBundle`); or a per-thread pool (`PerCorePool`, the TLS session cache, `HttpServer`
state).

**How it is enforced.** The compiler cannot check fields against a trait, so three things hold
the rule together:

1. **A trait bound.** `WorkStealingRuntime.spawn` takes `T: StealableTask`. A type is never
   stealable by accident.
2. **A build lint.** `//:steal_lint` (EXISTS since step 10: a Zig tool beside `//:pointer_lint`,
   `tools/build/lint/steal_lint.zig`) reads every struct that declares `StealableTask` and refuses
   a field of a type on the deny list above, also inside another type or behind an alias or a
   struct of the same file. Its per-thread pools are `PerCorePool`, `H2ClientPool` (the HTTP/2
   client pool) and `SessionCache` (the TLS session cache). Its negative cases are a fixture per
   denied type (rule T15), the scenarios of `tools/build/lint/steal_lint_test.zig`.
3. **A test that moves every step.** A test fixture runs each step of a task on a different thread
   from the step before. Each `StealableTask` in `async_rt` has a case in it (EXISTS since step 9:
   `test_every_step_on_a_new_thread`, in `src/async_rt/tests/test_work_stealing_handler_task.mojo`).

**What we copy from tokio, and what we do differently.** tokio uses Rust's `Send + 'static`
bound on `tokio::spawn`, and the compiler checks every field. A task that is not `Send` goes to
`spawn_local` on a `LocalSet` ([tokio `task::spawn`][tokio-spawn]). We copy the bound as a trait
and add the lint, because Mojo cannot check fields. We do not copy `spawn_local`: a task that must
stay on one thread belongs on `PerCoreAsyncRuntime`.

**Existing types, one by one.**

| Type | Safe to resume on another thread? | What must change |
|---|---|---|
| `ErasedHandleBase` (owning, from `make_erased`) | Yes. It holds an owned heap blob and three function pointers, and nothing of the thread. The state word ensures one runner. | Nothing. |
| `ErasedHandleBase` (borrowed, from `make_borrowed_erased`) | No. It is valid only while the dispatcher's barrier holds the pool. | Not a task here. |
| `SuspendableHandler` (the trait) | The shape is right: the reactor comes in through each `step`, and no borrow is held between steps. But `step` took `mut reactor: Reactor[S]`, and two workers must not hold `mut` on one reactor. | Done in step 9: `step` takes a `ReactorHandle` (`src/async_rt/src/async_rt/reactor/reactor_handle.mojo`, the register, deregister and timer calls). `Reactor` conforms to it, and so does `TaskReactor` (`src/async_rt/src/async_rt/work_stealing/handler_task.mojo`), the handle a `HandlerTask` gives its handler: a `SharedReactor` share and the registrations and timers the handler made through it. It is a struct of its own, not `SharedReactor` conforming, because the handle hands out bare op ids, so something must own the `Registration` and `Timer` values behind them (and drop them when the task ends), and `Timer` lives in a module that imports `SharedReactor`. Code that needs more of the per-core `Reactor` reaches it with `per_core_reactor` and runs on the per-core runtime only. |
| `SuspendableHandlerDriver`, `ErasedHandlerDriver` | No. Their parked map and counters are plain values, driven by one worker. | Not used. The registration table replaces the parked map. |
| `StagedHandler` | Yes as a value. Its ops hold op ids. | Done in step 9: its ops (`AsyncOp.start`, `AsyncOp.poll`) take a `ReactorHandle`. |
| `TaskContext` | No. It holds a worker address and a reactor address. | Not allowed in a task. |
| `MorselStepCtx`, `MorselStepDriver`, `ParkedMorselSlab` | No. They borrow the worker's reactor and keep per-worker state. | Not used. |
| `JoinHandle`, `_SpawnSlot` | The slot is cross-thread safe: the result is written, then the atomic word is stored. But `join()` blocks the thread. | Join from outside the runtime as today. Done in step 11: inside a task, a join waits on a completion entry: `TaskJoin` (`src/async_rt/src/async_rt/work_stealing/task_join.mojo`), which `spawn_with_task_join` gives in place of a handle. It names the task by its outcome type, so a body can hold the join of a task of its own type. |
| `CancellationToken` | Yes, through `clone()`. One token value is not shared between threads. | Each task holds its own clone. |
| `mpsc` channel | The producer side, yes. The consumer side is single-consumer (`try_recv` loads and stores `dequeue_pos` with no compare-and-swap), which is right for one task at a time. | Done in step 11: a receive that waits on a completion entry instead of polling: `task_channel` (`src/async_rt/src/async_rt/work_stealing/task_channel.mojo`), whose `TaskReceiver.try_recv` and `park` follow the tick protocol of a descriptor read. |
| `spsc` channel | Yes, with one producer task and one consumer task. | Nothing. |
| `oneshot` channel | Yes, since step 8. Before it, `send` set the state with a compare-and-swap before it wrote the slot, so a receiver on another thread could take an empty slot. | Done in step 8: `send` writes the slot first, then publishes the state (`test_oneshot_receiver_never_takes_an_empty_slot`). |
| `broadcast` channel | Yes, since step 8. Before it, `try_recv` checked the slot's sequence before the copy and not after it, so a producer that lapped could overwrite the value during the copy. | Done in step 8: `try_recv` checks the write position after the copy and reports LAGGED (`test_broadcast_lap_during_copy_is_detected`). |
| `AsyncMutex`, `AsyncRwLock`, `Semaphore`, `Notify` | The data is safe on any thread. But each blocks the thread in `wait_on_address` with 1 ms waits, which holds a worker. | Versions that wait on a completion entry, or a call through the blocking pool. Done in step 11 for `Notify` and `AsyncMutex`: `TaskNotify` and `TaskMutex` (`src/async_rt/src/async_rt/work_stealing/task_notify.mojo`, `task_mutex.mojo`), each with a waiter queue of `max_waiters` places fixed when it is made (`WaiterLimitError` past it). `AsyncRwLock` and `Semaphore` have none yet (NEW). |
| The logger's worker id (`src/log/src/log/engine/worker_id_tls.mojo`) | Yes, if each runtime thread binds its id at start, as `PerCoreAsyncRuntime` does. A record then goes to the ring of the thread that wrote it. | Bind it on every worker and blocking thread. |

### The cooperative budget

We copy tokio's budget ([`task/coop/mod.rs`][tokio-coop]): a task gets 128 units each time a
worker starts its step. Each runtime operation that finds its resource ready (a read or write that
does not return `EAGAIN`, a channel receive that finds a value, a completion entry that holds a
result) spends one unit. When the units run out, the next such operation does not run: it reports
"yield", and the step returns `YIELDED`. The task goes to the back of the worker's ring, so a task
whose socket always has data cannot hold a worker for ever. The counter `budget_yields` counts
these, after tokio's `budget_forced_yield_count`. EXISTS since step 5: `StepIo` and
`COOP_BUDGET` in `src/async_rt/src/async_rt/work_stealing/step_io.mojo`; the reads and writes of a
`Registration` spend it.

**What we do differently, and why.** A tokio operation that runs out of budget returns `Pending`
and wakes its own task. We have no futures: the operation returns a "yield" result to the step,
and the step must return `YIELDED`. The budget lives in the worker, not in a thread-local, because
the repository has no thread-locals for this (`src/async_rt/src/async_rt/primitives/need_preempt.mojo`); the
runtime passes it to the step: `StealableTask.step` takes the worker's `StepIo` (step 5), which
also names the task for the waiter field it parks in. The `ReactorHandle` of step 9 comes to a
handler's step the same way: `HandlerTask` holds the handler's `TaskReactor` and hands it to each
step ([thread safety](#thread-safety-in-mojo)).
As in tokio, the budget does not stop a step that runs long without calling the runtime.

### Idle: park after one failed steal

**Decision.** A worker with no work does one round of stealing, checks again, and parks. There is
no spin window. A worker parks in the driver when it can take it, else on its own 32-bit wait word
through `wait_on_address` (EXISTS, `futex` on Linux, `__ulock_wait` on macOS) with no timeout.

**The protocol.** We copy it from tokio's `idle.rs` and `worker.rs` ([source][tokio-idle]):

- One atomic word holds the number of **searching** workers and the number of **unparked**
  workers. The list of parked workers is under a mutex.
- **`notify_one`.** It reads the word with an atomic read-modify-write. If a worker is searching,
  or no worker is parked, it does nothing. Otherwise it takes the mutex, checks again, and wakes
  exactly one worker: the one that parked last. The woken worker starts as a searcher.
- When a searcher finds work and it was the last searcher, it looks at every worker's ring and
  the global queue, and if any holds a task it calls `notify_one`. Wake-ups chain, one at a time.
  They never wake every worker at once. tokio calls `notify_one` here without the look, so one
  spawn into a parked runtime wakes two workers, and the second finds nothing; with the look it
  wakes one. A task pushed after the look calls `notify_one` itself, which now finds no searcher.
- At most half of the workers (rounded up) search at the same time. The check and the change of
  the count are one compare-and-swap, so two workers that race cannot both pass it.
- **Before it parks**, a worker records that it parks. If it was the last searcher, it then looks
  at every worker's ring and LIFO slot, the global queue and the driver once more, and if any has
  a task it calls `notify_one` (tokio's `notify_if_work_pending`). Without that look, a task pushed
  while a searcher was active, and missed by that searcher, could wait until its worker finished its
  current step. Because `notify_one` reads with a read-modify-write, either the parking worker sees
  the new task, or the producer sees the parked worker. This is the handshake of today's sleeping
  flag and `wake_with_elision`, made for N workers instead of one.

**An idle service uses close to no CPU.** With no tasks and no timers, every worker is parked. One
waits in `epoll_wait` with no timeout, and the others wait on their wait words with no timeout. No
thread runs.

**What we do differently from `PerCoreAsyncRuntime`.** That runtime spins before it parks, up to
8,192 turns and at least 256 (the tiers in `src/async_rt/src/async_rt/runtime/worker.mojo`), because there a
parked worker pays a wake on each of many closely spaced dispatches. Here the CPU that a spin takes
belongs to other processes. A worker that parks too soon costs one wake: a write to a wait word or
to the driver's wake channel, and a return from the kernel. A spin costs CPU in every idle period
of every worker.

### Blocking work: a fixed pool with a bounded queue

**Decision.** The runtime owns a **blocking pool** (EXISTS since step 7,
`src/async_rt/src/async_rt/work_stealing/blocking_pool.mojo`) of `blocking_threads` threads and a queue of
`blocking_queue` entries. Both come from config. The threads start with the runtime and stop with
it. The pool never adds a thread. A job is a value of the runtime's job type (`BlockingJob`), as a
task is a value of its body type: `WorkStealingRuntime[T, J]`, and a service with several kinds of
job gives them one type.

- `spawn_blocking(job)` from a task takes a completion entry, puts the job and the entry's op id
  on the queue, and returns the op id. The task parks on the entry. When a pool thread finishes the
  job, it moves the entry from `ACTIVE` to `FILLING` with a compare-and-swap that also checks the
  generation, writes the result, sets `ACTIVE` with the result-ready bit, and wakes the waiter. If
  the compare-and-swap fails, the entry was freed or reused, and the result is dropped. Freeing an
  entry waits while it is `FILLING`, so a result never lands in an entry that has a new owner. The
  wake comes from outside a worker, so the task goes on the global queue. The task holds the
  `BlockingCall` that owns the entry, and polls it; a poll that finds the result spends one unit of
  the step's budget.
- A job carries its task's waiter token ([references](#tasks-and-the-task-state-word)). A pool
  thread that takes a job whose task is cancelled, or has completed (its token names no task now),
  drops it without running it. A job that has started runs to its end; its result is dropped if
  the entry was freed.
- A full queue makes `spawn_blocking` raise `BlockingQueueFullError` ("work-stealing runtime:
  blocking queue full (blocking_queue=N)") at once. The caller decides what to do: answer the
  client with "busy", or try again later.
- A job must not wait for another blocking job or for a task. In a pool of fixed size, such a wait
  can hold every thread.
- An idle pool thread waits on a wait word with no timeout. It does not spin.
- What goes here: file reads and writes, file-system requests (`open`, `stat`, `fsync`), hashing a
  large buffer, and every call that parks its thread on its own reactor. That last group is the
  private `BlockingRuntime` calls that many libraries make today (for example
  `src/gcp_core/token_http.mojo`). On
  the new runtime they run in the pool until they take the runtime from their caller ([a library
  never picks or starts a runtime](#a-library-never-picks-or-starts-a-runtime)).

**What we do differently from tokio, and why.** tokio's pool starts threads when it needs them, up
to `max_blocking_threads`, 512 by default, and keeps an idle thread for 10 s
([tokio `Builder::max_blocking_threads`][tokio-builder], [`blocking/pool.rs`][tokio-blocking]).
Its queue (`VecDeque` in `pool.rs`) has no limit. On a busy host one service can then hold
hundreds of threads, each with its stack and its memory. Our pool has a fixed size and a bounded
queue. A burst waits in the queue, then gets a named error, and the thread count stays the same.

The default sizes, and whether short file work and long remote calls need separate lanes, are
[open questions](#open-questions). The I/O lane of `PerCoreAsyncRuntime` (`post_to_io_lane`) is
not reused: it is pinned to hyperthread siblings, it exists only on some hosts, it drops work when
its queues are full, and it returns no result.

### CPU share next to other processes

**Decision.** The runtime reserves no cores. It pins nothing and it keeps no core free. The
service's share of the host comes from the OS, through the cgroup's `cpu.weight` (and `cpu.max`
when the host sets a quota). The runtime does not read `cpu.weight`; the host sets it.

**Counters.** The runtime exports a snapshot (`WorkStealingMetrics`, read with atomic loads;
EXISTS in `src/async_rt/src/async_rt/work_stealing/metrics.mojo` with the counters of the parts built so far)
so a test can see starvation:

| Counter | Per | What it shows |
|---|---|---|
| `local_queue_depth` | worker | Tasks waiting in the worker's ring and LIFO slot. |
| `global_queue_depth` | runtime | Tasks waiting in the global queue. |
| `live_tasks` | runtime | Tasks spawned and not complete. |
| `spawn_refused` | runtime | Spawns refused by `max_tasks`. |
| `steal_count`, `steal_operations` | worker | Tasks taken by steals, and the steals that took any. |
| `steal_rounds` | worker | Passes of the steal step that found nothing, counted in the step itself; the loop parks after each. |
| `overflow_count` | worker | Times a full ring moved half to the global queue. |
| `park_count`, `unpark_count` | worker | Parks, and wakes that ended a park. |
| `parked_workers` | runtime | Workers parked now, with no wake on its way to them. |
| `steps` | worker | Task steps run. |
| `busy_ns` | worker | Time spent running steps. |
| `ready_wait_ns` | worker | A histogram (powers of two) of the time from a task's wake to the start of its next step: the time it was ready but not running. |
| `driver_polls`, `driver_events` | runtime | Driver polls and the events they returned. |
| `registrations` | runtime | Registration entries in use. |
| `searching_peak` | runtime | The most workers that searched at once. |
| `registration_refused` | runtime | Registrations refused because the table was full. |
| `budget_yields` | worker | Steps that ended because the task ran out of budget. |
| `blocking_queue_depth`, `blocking_busy`, `blocking_refused` | runtime | The pool's queue, the threads running a job, and the jobs refused. |

These follow tokio's `RuntimeMetrics` ([docs][tokio-metrics]): `worker_local_queue_depth`,
`global_queue_depth`, `worker_steal_count`, `worker_park_count`, `worker_park_unpark_count`,
`worker_poll_count`, `worker_overflow_count`, `blocking_queue_depth`, and the schedule-latency
histogram. The tests in this document read them, and the outside measurement reads
`ready_wait_ns`. How a service publishes them (through the series metrics of
[logging_and_telemetry.md](logging_and_telemetry.md)) is an [open question](#open-questions).

## How the choice is compiled

The choice is made at compile time, from the program's build setting ([how a program gets its
runtime](#who-uses-which-runtime)). `WorkStealingRuntime` is a new type in `async_rt` that
conforms to `Runtime`, like the other four, and the komira entry point builds it when the setting
is "a server that shares its host". Code generic over `[RT: Runtime]` is generated only for the
runtime the setting picks.

### Where generic code assumes a task stays on its worker

Each of these is correct under `PerCoreAsyncRuntime` and wrong when a task can move. Each needs a
change, or must stay off the new runtime, before a service uses it there.

| Site | The assumption | On the new runtime |
|---|---|---|
| `src/http_client/pool.mojo`, `PerCorePool` ("per-pthread, lock-free"; "NO atomics. NO locks") | A connection checked out on one thread is checked back in on the same thread. | Done in step 12: `SharedPool` (`src/http_client/shared_pool.mojo`), a `ConnectionPool` under one spin lock whose clones share it, with `max_hosts` places of fixed size made at start. `HttpClient` selects it with `comptime if` on `RT.RUNTIME_MODEL` (`_note_h1_dial`); `share_h1_pool` gives it the program's pool. |
| `src/http_client/session_cache.mojo` (per-pthread TLS session cache) and the HTTP/2 client pool in `src/http_client/client.mojo` | The same: one thread per cache and per pool. | Shared with a lock, or one per task. |
| `src/http_server/server.mojo`, `HttpServer` (one `Reactor[NoopSink]`, the connection slab and the descriptor map, "per-pthread state") | One thread owns the reactor and every connection on it. Its generic dispatch also asserts `RT.Sink == NoopSink`. | Done in step 12, beside `HttpServer`: `HttpTask` (`src/http_server/task_server.mojo`), a stealable task that is an acceptor (`HttpTask.acceptor`, which finishes with its listener and the sockets it took) or one connection (`HttpTask.connection`), on the shared reactor. The program spawns the connections, since a library names no runtime; `max_tasks` bounds them. |
| `src/async_rt/src/async_rt/runtime/tcp_stream.mojo` and `src/db_postgres/wire/pg_tls.mojo` (`poll_completions(-1)`), and `IoOp.wait` in `src/async_rt/src/async_rt/ops/io_op.mojo` (`run_once`) | A wait drives the thread's own reactor and blocks the thread until the descriptor is ready. | A blocked worker cannot run other tasks. Such calls run on the blocking pool until they are step machines. |
| The `BlockingRuntime` per call or per client (for example `src/gcp_core/token_http.mojo`) | The call parks its own thread, and the library picks its own runtime. | Until its step in the order of work (step 15), the call runs on the blocking pool, whose threads are not marked, so `NestedRuntimeError` does not fire there. Then it takes the reactor handle from its caller. On the engine (`PerCoreAsyncRuntime`) there is no blocking pool: a call there takes the engine's reactor instead, as an S3 read does (`src/objectstore_s3/s3_fs.mojo`, `_ensure_stores`, each store on a reactor from the factory libkomira passes). `aws_core` took its step: every send and credential request of it takes the caller's reactor (`src/aws_core/aws_send.mojo`). The engine's workers are marked, so a call there that starts a runtime of its own fails with `NestedRuntimeError` (`_worker_pthread_entry` in `src/async_rt/src/async_rt/runtime/pthread_worker.mojo`). |
| `src/async_rt/src/async_rt/runtime/worker.mojo`, `Worker._ready_cache`; `src/async_rt/src/async_rt/runtime/morsel_step_driver.mojo`; `src/async_rt/src/async_rt/runtime/parked_morsel_slab.mojo` | A completion is routed only to the worker that owns the reactor. | Not used. The registration table replaces them. |
| `src/async_rt/src/async_rt/runtime/task_context.mojo`, `TaskContext` | A task holds its worker's address and its reactor's address. | Not allowed in a stealable task. |
| `src/azure_blob/azure_fs.mojo`, `src/gcp_firestore/firestore_watch_source.mojo`, `src/http_client/response_body.mojo`, `src/objectstore_gcs/grpc_backend.mojo` | Name `PerCoreAsyncRuntime` in library code. | Made generic over `[RT: Runtime]` (step 14). |
| `src/async_rt/src/async_rt/runtime/runtime.mojo`, `PerCoreAsyncRuntime.poll_completions` | Workers 0 and 1 are "independent async universes", and two threads must not drive one worker. | No change; the new runtime does not share this. |
| `src/async_rt/src/async_rt/runtime/runtime_trait.mojo`, the docstrings of `MODEL_*` and `Runtime` | They say the client branches on the model and sizes pools by `worker_count()`. | Corrected with the conformer (step 4). |

## Tests that fail first

Each piece lands with tests that fail before the piece exists. No test asserts time (rule T10):
each waits for an explicit event or reads a counter, and a lost wake shows as a hang that the
build's time limit stops, as in `test_reactor_park_no_lost_wakeup` (EXISTS). A test that "holds a
worker off its CPU" does it with a task that blocks its thread on a wait word the test controls.
That is what the OS does to the thread when it gives the core to another process.

| Piece | Test (NEW) | What it asserts |
|---|---|---|
| worker count | `test_service_worker_count_logical_capped_by_quota` | Over fake affinity masks and `cpu.max` values (the pure derive functions): logical count; capped by the rounded-up quota; `max` means no cap; at least 1; an override wins. |
| task state | `test_task_state_wake_while_running_reschedules_once` | A wake during `step` sets `NOTIFIED`; after `to_idle` the task is on a queue exactly once. |
| task state | `test_task_state_double_wake_queues_once`, `test_task_state_wake_after_complete_does_nothing` | Two wakes queue the task once; a wake after `complete` queues nothing. |
| task state | `test_cancel_of_parked_task_ends_it_and_frees_its_entries` | A task parked on a socket is cancelled from another thread; it runs once with no step, its join gives `CancelledError`, and `registrations` goes back down. |
| local ring | `test_local_ring_steal_half_conserves_tasks` | Concurrent owner pops and stealers: every task is taken exactly once; a steal takes `n - n/2`. |
| local ring | `test_local_ring_full_overflows_half_to_global` | The 257th push moves 128 tasks and the new one to the global queue; none is lost. |
| spawn limit | `test_spawn_past_max_tasks_raises_task_limit_error` | With `max_tasks` tasks alive, the next spawn raises `TaskLimitError` with the full message, and `global_queue_depth` does not grow. |
| stealing | `test_stalled_worker_queue_is_drained_by_others` | Worker A is held; the tasks in A's ring all finish on other workers; `steal_count` > 0. |
| stealing | `test_task_finishes_when_its_starting_worker_is_held` | A task parks on a socket read, then its starting worker is held. The data arrives. The task finishes, and the thread that ran its last step is not the held one. |
| driver | `test_edge_between_eagain_and_park_is_not_lost` | The descriptor becomes ready after the task's `EAGAIN` and before it parks; the task reads the data. |
| driver | `test_stale_event_after_entry_reuse_wakes_nothing` | An entry is freed and taken again while an event for its old generation is in flight; the event wakes no task. |
| driver | `test_registration_table_full_raises` | The next registration past `max_registrations` raises `RegistrationLimitError`. |
| driver | `test_driver_is_handed_on_when_its_holder_runs_a_task` | All but one worker are parked; the driver holder comes out of the driver with a task and is held in it; a socket then becomes ready, and its task runs on another worker. |
| timers | `test_driver_wait_rounds_up_to_the_next_millisecond` | The driver's wait is the time to the next deadline in whole milliseconds rounded up; no timer is no limit, a passed deadline no wait, and a long wait is held at the poll's 32 bits. |
| timers | `test_timer_fires_while_every_worker_is_busy` | All workers run tasks that yield in a loop; a timer still fires (maintenance poll). |
| timers | `test_timer_takes_a_registration_entry_and_refuses_past_the_limit` | A timer takes an entry of the registration table; past `max_registrations` the next timer raises `RegistrationLimitError`; a fired timer wakes its waiter once, and a park on it is refused. |
| timers | `test_timer_fires_when_every_worker_is_parked` | A task sets a timer and parks; then every worker parks; the timer fires. |
| timers | `test_earlier_timer_wakes_parked_driver` | The driver waits for a late deadline; a new earlier timer ends that wait. Repeated over many cycles, with the push timed around the driver's entry into its wait, the timer always fires. |
| timers | `test_next_deadline_skips_cancelled_entries_on_every_level` | The wheel's next deadline, which the driver waits for, is the earliest entry not cancelled on any of its six levels. |
| timers | `test_dropped_timer_never_fires` | A task drops a timer before its deadline; its waiter is never woken, and `registrations` goes back down. |
| timers | `test_dropped_timers_do_not_pile_up_in_the_wheel` | Timers set and dropped many times, with no advance, leave at most `max_registrations` cancelled entries in the wheel. |
| idle | `test_parked_runtime_wake_is_not_lost` | Many cycles of spawn from outside while all workers park; every task runs (a lost wake hangs). |
| idle | `test_push_during_search_is_not_stranded` | A worker pushes to its ring while another worker searches and misses it, then the pushing worker is held; the task still runs on another worker. |
| idle | `test_one_spawn_wakes_one_worker` | With all workers parked, one spawn raises the sum of `unpark_count` by exactly 1. |
| idle | `test_searching_workers_never_exceed_half` | The searching count, sampled on each transition, is never above half the workers. |
| idle | `test_worker_parks_after_one_failed_steal` | With no work, each park follows exactly one empty steal round: the rise in `steal_rounds` equals the rise in `park_count`. |
| budget | `test_budget_forces_a_yield_after_128_ready_operations` | A task whose socket always has data reads 128 times in one step, then the 129th read reports yield and the step returns `YIELDED`; another task on the same worker runs before it goes on. |
| blocking pool | `test_blocking_queue_full_raises_and_threads_stay_fixed` | With all threads held and the queue full, the next `spawn_blocking` raises `BlockingQueueFullError`; the thread count is unchanged. |
| blocking pool | `test_blocking_result_wakes_its_task` | A job's result wakes the task that waits on it; the task reads the result. |
| blocking pool | `test_blocking_job_of_cancelled_task_does_not_run` | A queued job whose task is cancelled is dropped, not run. |
| blocking pool | `test_late_blocking_result_does_not_reach_a_reused_entry` | A running job's task is cancelled and its entry is taken by another task; the job's result is dropped and the new owner sees none. |
| waits | `test_task_join_wakes_the_joining_task_with_the_outcome` | A task that joins a running task parks, and the other task's completion wakes it once with the value. |
| waits | `test_late_outcome_does_not_reach_a_reused_entry` | A dropped join's entry is taken by another join; the first task's outcome does not reach it. |
| waits | `test_task_receive_parks_until_a_send_from_outside_wakes_it` | With every worker parked, a send from outside the runtime wakes the receiving task. |
| waits | `test_send_between_the_empty_check_and_the_park_is_not_lost` | A send after the receive found the ring empty and before the park makes the park refuse; the value is taken. |
| waits | `test_notify_one_wakes_the_first_parked_task_only` | One `notify_one` wakes the first parked task and no other. |
| waits | `test_dropped_notified_passes_its_notify_one_on` | A wait woken by `notify_one` and dropped before a poll saw it hands the notification on. |
| waits | `test_mutex_hands_the_lock_to_parked_tasks_in_order` | Each unlock hands the lock to the next parked task, in the order they asked. |
| waits | `test_dropped_lock_wait_passes_a_handed_lock_on` | A wait handed the lock and dropped before a poll saw it hands the lock on. |
| thread safety | `test_every_step_on_a_new_thread` | Each `StealableTask` in `async_rt` gives the same result when each step runs on a different thread. |
| thread safety | the negative cases of `//:steal_lint` | A `StealableTask` with each denied field type fails the lint. |
| channels | `test_oneshot_receiver_never_takes_an_empty_slot`, `test_broadcast_lap_during_copy_is_detected` | The two cross-thread races in the channel table above. |
| runtime choice | `test_blocking_runtime_on_a_worker_thread_raises_nested_runtime_error` | A shard on a worker of `PerCoreAsyncRuntime`, which marks its workers at start (EXISTS, `src/async_rt/tests/test_nested_runtime_error.mojo`), and from step 4 a task on `WorkStealingRuntime`, that build a `BlockingRuntime` get `NestedRuntimeError` with the full message. |
| runtime choice | `test_a_task_that_starts_a_blocking_runtime_gets_nested_runtime_error` | From step 4 (EXISTS, `src/async_rt/tests/test_work_stealing_runtime.mojo`): every worker of `WorkStealingRuntime` marks itself at start, so a task that builds a `BlockingRuntime` fails with `NestedRuntimeError` and its full message; the thread that spawns and joins is not marked. |
| runtime choice | the negative cases of `//:runtime_choice_lint`, and `test_known_use_row_for_a_clean_package_fails` | A library that names each runtime type fails the lint; a known-uses row for a package that no longer breaks the rule fails it too. |
| runtime choice | `a row added to the known-uses file is refused, naming the row, and nothing is written` (`//tools/build/ci:change_unit`) | The pull request's check refuses a known-uses row for a package the change base's copy has no row for; a removed row and a reordered file pass. |
| conformance | `test_work_stealing_runtime_conforms_runtime` | `RUNTIME_MODEL == MODEL_WORK_STEALING`, `TASKS_ARE_THREAD_PINNED == False`, and generic code monomorphizes over it. |

**The outside measurement that decides it.** A service's p99 request latency on a host where other
processes use every core, with `PerCoreAsyncRuntime` and then with `WorkStealingRuntime`, and the
CPU the service uses when it has no requests. The same service and load run under both. This
measurement is not a test in the pull request check (rule B9); it is run outside it, on a real
host.

## Order of work

Each step is one pull request in this repository. Each lists its first tests from the table above.

1. **`host_probe`: `service_worker_count(worker_threads)`.** Logical CPUs capped by the quota.
   Tests: `test_service_worker_count_logical_capped_by_quota`.
2. **`async_rt`: the task cell, the state word and `StealableTask`.** No runtime yet; the tests
   drive the transitions on threads they start.
   Tests: the `test_task_state_*` tests.
3. **`async_rt`: the local ring, the LIFO slot and the global queue.**
   Tests: `test_local_ring_steal_half_conserves_tasks`, `test_local_ring_full_overflows_half_to_global`.
4. **`async_rt`: `WorkStealingRuntime` with workers, spawn, join, the idle protocol, the
   metrics snapshot and the `Runtime` conformance.** No I/O yet: tasks only yield or finish. Until
   step 5, `poll_completions` returns 0 and the park check has no driver to look at; until step 6,
   `timer_advance` and `timer_now_ns` are stubs, as on the other conformers. The trait docstrings
   are corrected here.
   Tests: `test_work_stealing_runtime_conforms_runtime`, `test_spawn_past_max_tasks_raises_task_limit_error`,
   `test_stalled_worker_queue_is_drained_by_others`, and the
   idle tests.
5. **`async_rt`: the shared reactor, the registration table, the driver and its eager hand-off,
   and the cooperative budget.**
   Tests: `test_task_finishes_when_its_starting_worker_is_held`,
   `test_edge_between_eagain_and_park_is_not_lost`, `test_stale_event_after_entry_reuse_wakes_nothing`,
   `test_registration_table_full_raises`, `test_driver_is_handed_on_when_its_holder_runs_a_task`,
   `test_cancel_of_parked_task_ends_it_and_frees_its_entries`,
   `test_budget_forces_a_yield_after_128_ready_operations`.
6. **`async_rt`: timers on the driver's timer wheel.**
   Tests: the timer tests (`test_timer_fires_while_every_worker_is_busy`,
   `test_timer_fires_when_every_worker_is_parked`, `test_earlier_timer_wakes_parked_driver`,
   `test_dropped_timer_never_fires`), and the tests of the parts they rest on.
7. **`async_rt`: the blocking pool.**
   Tests: the blocking-pool tests.
8. **`async_rt`: the channel fixes.** `oneshot` writes its slot before it publishes; `broadcast`
   checks its sequence after the copy. These are bug fixes that help both runtimes.
   Tests: `test_oneshot_receiver_never_takes_an_empty_slot`, `test_broadcast_lap_during_copy_is_detected`.
9. **`async_rt`: `ReactorHandle`, and `SuspendableHandler` frames as stealable tasks.** This
   changes a public trait signature.
   Tests: `test_every_step_on_a_new_thread`.
10. **`//:steal_lint`.**
    Tests: its negative cases.
11. **`async_rt`: waits on a completion entry.** Join, `mpsc` receive, notify and mutex for tasks.
    Tests: the waits tests above, in `src/async_rt/tests/test_work_stealing_task_join_and_receive.mojo`
    and `src/async_rt/tests/test_work_stealing_task_notify_and_mutex.mojo`.
12. **`http_client`: `SharedPool` and the model branch.** Then an HTTP server shape with one task
    per connection on the shared reactor.
    Tests: `src/async_rt/tests/test_work_stealing_accept.mojo` (for `Registration.try_accept`,
    which the acceptor uses), `src/http_client/tests/test_http_client_model_branch.mojo`,
    `src/http_client/tests/test_shared_pool.mojo`, and
    `src/http_server/tests/test_task_server.mojo`.

13. **`//:runtime_choice_lint`, its known-uses file, and the run-time `NestedRuntimeError`
    check.** The file lists every package of the two lists in [A library never picks or starts a
    runtime](#a-library-never-picks-or-starts-a-runtime).
    Tests: the lint's negative cases; `test_known_use_row_for_a_clean_package_fails`;
    `test_blocking_runtime_on_a_worker_thread_raises_nested_runtime_error`.
14. **One step per library that names `PerCoreAsyncRuntime`:** `azure_blob`, `gcp_firestore`,
    `http_client`, `log_index`, `objectstore_gcs`. Each becomes generic over `[RT: Runtime]` and
    removes its row from the known-uses file. `log_index` takes no runtime at all: the idle-hook
    slot is a member of `PerCoreAsyncRuntime`, not of the trait, so `make_native_index_idle_hook`
    builds the hook and its caller installs it on the runtime it built.
    Tests: each package's existing tests, run with the runtime the test passes in.
15. **One step per library that starts a private `BlockingRuntime`:** `apns`, `aws_core`,
    `broker_coordinator`, `db`, `db_postgres`, `gcp_core`, `gcp_fcm`, `gcp_firestore`,
    `gcp_monitoring`, `gcp_secret_store`, `gcp_wif`, `http_auth`, `http_client`,
    `iceberg_catalog`, `job_supervisor`, `kg_llm`, `notify_client`, `oci`, `secrets_azure`,
    `secrets_conjur`, `smtp_client`, `webpush`, `wns`. Each call takes the reactor handle from its
    caller instead, and the package removes its row. A synchronous caller passes the reactor of the
    `BlockingRuntime` its program built.
    These libraries take the same step:
    - `db_source_postgres` (EXISTS: its scan kinds, writer and sink take the reactor of the runtime
      their caller drives, `[RT: Runtime]`; `sdk_exec`'s `EngineDatabaseRuntime` is the engine's
      choice; `test_postgres_scan_on_work_stealing` reads and writes from a task on
      `WorkStealingRuntime`)
    - `objectstore_s3` (EXISTS: `S3Store`, `S3ConditionalStore`, `S3Fs`, `S3ScanFs` and
      `S3Streams` are generic over `[RT: Runtime]` and take a factory of the caller's reactors
      beside the connector factory, one reactor per store, so per worker of a concurrent read;
      libkomira passes the engine's runtime and `engine_reactor`;
      `test_s3_on_work_stealing` reads from tasks on `WorkStealingRuntime`)
    - `relay_sdk`
    - `secret_store` (EXISTS: `SecretStore.resolve` is generic over `[RT: Runtime]` and takes
      the caller's `Reactor[RT.Sink]`, the shape the stores of `gcp_secret_store`,
      `secrets_azure` and `secrets_conjur` took in their steps, so the three conform to it;
      the in-memory stores leave the reactor untouched, and `aws_secret_store`'s sends on it;
      `komira_secret_store_conformance` resolves with each of the three through the trait,
      from a task on `WorkStealingRuntime` among others)

    The step for `aws_core` has landed (EXISTS: its sends, streaming sends, credential transports
    and credential chain take the caller's `Reactor[RT.Sink]` and have no form without one;
    `test_aws_core_on_work_stealing` sends and refreshes from tasks on `WorkStealingRuntime`).
    The "drives a runtime" mark on the worker threads of `PerCoreAsyncRuntime` has landed too
    (EXISTS: `_worker_pthread_entry` in `src/async_rt/src/async_rt/runtime/pthread_worker.mojo`
    sets it before the worker runs a task;
    `test_blocking_runtime_on_a_worker_thread_raises_nested_runtime_error` and
    `test_every_per_core_worker_is_marked_by_its_runtime` hold it, and
    `test_a_postgres_scan_and_an_s3_read_finish_on_marked_engine_workers` runs a Postgres scan and
    an S3 read through the plan door of one session on an engine whose workers are marked). No
    code reachable from a worker of `PerCoreAsyncRuntime` starts a runtime of its own:
    `relay_sdk`, the one row left of this step, is not called by the engine or by any service
    built on that runtime.
    Tests: each package's existing tests, run with a caller-supplied runtime; for each, a case
    that calls it from a task on `WorkStealingRuntime` and finishes without `NestedRuntimeError`.

Step 13 depends on nothing above, and can land first, so no new use appears while the rest land.
Steps 14 and 15 come after step 9, so each library changes once, to take a `ReactorHandle`. After
step 7 a service can run on the runtime with its I/O on the blocking pool. After step 12 its HTTP
traffic runs on the shared reactor. After step 15 no library picks a runtime.

## Sources

- tokio, read on its default branch: [`runtime/scheduler/multi_thread/queue.rs`][tokio-queue],
  [`worker.rs`][tokio-worker], [`idle.rs`][tokio-idle], [`park.rs`][tokio-park],
  [`runtime/scheduler/inject/shared.rs`][tokio-inject], [`runtime/scheduler/mod.rs`][tokio-scheduler],
  [`runtime/task/state.rs`][tokio-state], [`runtime/time/mod.rs`][tokio-time],
  [`task/coop/mod.rs`][tokio-coop], [`runtime/io/scheduled_io.rs`][tokio-scheduled-io],
  [`runtime/blocking/pool.rs`][tokio-blocking],
  [`runtime/builder.rs`][tokio-builder], [`RuntimeMetrics`][tokio-metrics],
  [`task::spawn`][tokio-spawn].
- "Making the Tokio scheduler 10x faster", a post on the tokio blog that describes
  the local queue, steal-half, the LIFO slot and the searching limit.
- [`std::thread::available_parallelism`][rust-available-parallelism].
- In this repository: [async_runtime.md](async_runtime.md), `src/async_rt/src/async_rt/runtime/` and
  `src/host_probe/src/host_probe/cpu_topology.mojo`.

[tokio-queue]: https://github.com/tokio-rs/tokio/blob/master/tokio/src/runtime/scheduler/multi_thread/queue.rs
[tokio-worker]: https://github.com/tokio-rs/tokio/blob/master/tokio/src/runtime/scheduler/multi_thread/worker.rs
[tokio-idle]: https://github.com/tokio-rs/tokio/blob/master/tokio/src/runtime/scheduler/multi_thread/idle.rs
[tokio-park]: https://github.com/tokio-rs/tokio/blob/master/tokio/src/runtime/scheduler/multi_thread/park.rs
[tokio-inject]: https://github.com/tokio-rs/tokio/blob/master/tokio/src/runtime/scheduler/inject/shared.rs
[tokio-scheduler]: https://github.com/tokio-rs/tokio/blob/master/tokio/src/runtime/scheduler/mod.rs
[tokio-state]: https://github.com/tokio-rs/tokio/blob/master/tokio/src/runtime/task/state.rs
[tokio-blocking]: https://github.com/tokio-rs/tokio/blob/master/tokio/src/runtime/blocking/pool.rs
[tokio-builder]: https://docs.rs/tokio/latest/tokio/runtime/struct.Builder.html
[tokio-metrics]: https://docs.rs/tokio/latest/tokio/runtime/struct.RuntimeMetrics.html
[tokio-spawn]: https://docs.rs/tokio/latest/tokio/task/fn.spawn.html
[tokio-block-on]: https://docs.rs/tokio/latest/tokio/runtime/struct.Runtime.html#method.block_on
[tokio-time]: https://github.com/tokio-rs/tokio/blob/master/tokio/src/runtime/time/mod.rs
[tokio-scheduled-io]: https://github.com/tokio-rs/tokio/blob/master/tokio/src/runtime/io/scheduled_io.rs
[tokio-coop]: https://github.com/tokio-rs/tokio/blob/master/tokio/src/task/coop/mod.rs
[rust-available-parallelism]: https://doc.rust-lang.org/std/thread/fn.available_parallelism.html

## Open questions

- The defaults of `max_tasks`, `max_registrations`, `blocking_threads` and `blocking_queue`.
- Whether the blocking pool needs a second lane, so long remote calls do not hold up short file work.
- Whether a task in the LIFO slot of a worker that the OS holds off its CPU waits too long in practice (tokio does not steal the slot); the outside measurement shows it.
- How the service publishes the metrics snapshot: series metrics, a log line, or both.
- Whether the server shape on the shared reactor replaces `HttpServer`; since step 12 it sits
  beside it.
- Whether `service_worker_count` should follow a quota change while the service runs (it reads the quota on each call, and the runtime calls it once, at start).
- Whether cgroup v1 quotas need support.
