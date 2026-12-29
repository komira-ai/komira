# komira_so_door

Test-only. The client a test runs the published libkomira with, so that a test
of the engine's answers compiles none of the engine: the engine is compiled
once, into libkomira, and a test's own file is all it compiles.

Two libraries of one BUCK file:

| library | what a test gets |
|---|---|
| `komira_so_door` | `SoDoor`, a session on libkomira that runs plan bytes; `DoorRun`, a run handle (from `SoDoor.new_run`); `stored_plan`, a plan a build action encoded; the checks of `checks.mojo`, which run on libkomira and must fail on its wrong-row stand-in |
| `komira_sql_door` | `SqlDoor`, which binds SQL text in the test's process and runs the plan with a `SoDoor`; `open_sql_door`, a `SqlDoor` on the library a check is given |

Every example below runs as a test when `komira_sql_door` is built: its
`[tests][readme]` runs them, against libkomira, with the files its
`readme_data` stages (BUCK). `komira_so_door` takes no README
(`readme = False`), because an example of `SqlDoor` imports what it does not
reach. Each example is adapted from the test named above it, with that test
file's own helpers inlined; the test holds the same behaviour with more
cases.

The foreign calls, and who owns and frees each pointer, are
[`komira_plan_harness`](../komira_plan_harness/README.md)'s `door_ffi.mojo`.

## A session and a stored plan

`SoDoor.open(workers=..., memory_budget_bytes=...)` loads libkomira by its file
name from the loader's search path (`lib_dirs` in BUCK), holds it to the ABI
version this tree builds (`KOMIRA_ABI`) and opens a context; 0 for either
option is the host's own value. `run(plan)` gives the rows of
`WirePlanEnvelope` bytes as an Arrow `Table`, and `refusal(plan)` the
`SoRefusal` (status, step, code, message) of a plan the test expects
libkomira to refuse. `stored_plan(path)` reads the hex file that
`proto_encode` (BUCK) writes from a plan kept as protobuf text.

What it owns: a `SoDoor` owns its context, which `komira_ctx_free` frees when
the `SoDoor` is destroyed; it is `Movable`, not `Copyable`. The library itself
is never closed (`door_ffi.mojo` says why). Every buffer of a `Table` it
returns is a copy, so the rows outlive the session.

From `tests/test_libkomira.mojo`, `test_a_stored_plan_gives_its_committed_answer`:

```mojo
from komira_plan_harness import require_table_matches
from komira_so_door import SoDoor, stored_plan

var answer: String
with open("trips_by_fare.tsv", "r") as f:
    answer = f.read()
var door = SoDoor.open()
var plan = stored_plan("trips_by_fare.hex")
require_table_matches(answer, door.run(plan))
require_table_matches(answer, door.run(plan))
```

## A run handle: progress and cancel

`door.new_run()` gives a `DoorRun`: a run handle of the library, which counts
the segments of the plans run under it (`progress()`, with `done` and
`total`) and cancels them (`cancel()`, the plans running now and those run later).
`door.run(plan, run)` and `door.refusal(plan, run)` run a plan under it,
through `komira_plan_stream_run` (`DoorSession.plan_stream_run` in
`door_ffi.mojo`). A plan under a cancelled handle is refused with
`STATUS_CANCELLED` at `REFUSED_AT_EXECUTE`, code `QUERY_CANCELLED`, and the
session answers the next plan.

What it owns: a `DoorRun` owns its handle, made by `komira_run_new` and freed
once by `komira_run_free` when the `DoorRun` is destroyed; it is `Movable`, not
`Copyable`. A plan call borrows it for the call only, so one handle can run
several plans. Use a handle with the `SoDoor` that made
it: a plan run under one that another `SoDoor` made is refused before it is
sent, `PLAN_DOOR_FOREIGN_RUN`. A library without the run calls opens, and
`new_run()` is `SO_DOOR_MISSING_CALL`, naming the first one missing
(`tests/test_standins.mojo`, `test_a_run_handle_needs_its_calls`, holds both).

From `tests/test_libkomira.mojo`, `test_a_run_handle_counts_and_cancels`:

```mojo
from komira_plan_harness import require_table_matches
from komira_so_door import REFUSED_AT_EXECUTE, STATUS_CANCELLED, SoDoor, stored_plan
from std.testing import assert_equal, assert_true

var answer: String
with open("trips_by_fare.tsv", "r") as f:
    answer = f.read()
var door = SoDoor.open(workers=2)
var run = door.new_run()
assert_equal(run.progress().total, 0)
require_table_matches(answer, door.run(stored_plan("trips_by_fare.hex"), run))
var counted = run.progress()
assert_true(counted.total > 0)
assert_equal(counted.done, counted.total)

var cancelled = door.new_run()
cancelled.cancel()
var refusal = door.refusal(stored_plan("trips_by_fare.hex"), cancelled)
assert_equal(refusal.status, STATUS_CANCELLED)
assert_equal(refusal.step, REFUSED_AT_EXECUTE)
assert_equal(refusal.code, "QUERY_CANCELLED")
assert_equal(cancelled.progress().done, 0)
require_table_matches(answer, door.run(stored_plan("trips_by_fare.hex")))
```

## SQL text, asked at once

`SqlDoor.open(workers=..., memory_budget_bytes=...)` is a `SoDoor.open` with
a catalog: `register_parquet(name, path)` registers Parquet files (a file, a
glob or a directory) as a table, read in the test's process. `ask(text)`
parses and binds the query here, encodes its plan and runs the bytes through
libkomira. It never raises: a refusal is a `SqlAnswer` whose `step` is the one
that refused (`STEP_PARSE`, `STEP_BIND`, `STEP_ENCODE`, `STEP_RUN`) and whose
`reason` is that step's own message. `only_batch()` gives the answer's one
batch.

What it owns: a `SqlDoor` owns its `SoDoor` (the field `door`), its catalog and
the footers it read; it is `Movable`, not `Copyable`. A `SqlAnswer` owns its
rows.

From `tests/test_sql_door.mojo`, `test_a_query_over_a_registered_table_answers`
and `test_each_refusal_names_its_step`:

```mojo
from komira_sql_door import STEP_BIND, SqlDoor
from std.testing import assert_equal, assert_false, assert_true

var door = SqlDoor.open(workers=2)
door.register_parquet("t", "t.parquet")
var answer = door.ask("SELECT upper(s) AS u FROM t WHERE k = 12")
assert_false(answer.refused(), answer.reason)
assert_equal(answer.step, "")
var batch = answer^.only_batch()
assert_equal(batch.num_rows(), 1)
assert_equal(batch.schema.field_name(0), "u")
assert_equal(String(batch.column_as_string(0).get(0)), "ABCDEFGH")

var refused = door.ask("SELECT nosuch FROM t")
assert_true(refused.refused())
assert_equal(refused.step, STEP_BIND)
assert_true("nosuch" in refused.reason, refused.reason)
```

## Bind now, run later

`bind(text)` gives the `LogicalPlan` of one query, its footers read now, and
raises the parser's or the binder's own error. `run(plan)` encodes the plan and
gives its rows; `refusal(plan)` gives libkomira's `SoRefusal` of it. So a test
can run one plan on several sessions, or change it before it runs:
`tests/test_run_plan_write_partitioned.mojo` of
[`komira_engine_linked_conformance`](../../conformance/komira_engine_linked_conformance/BUCK)
encodes a bound plan with a write target of its own and runs the bytes with
the `SoDoor` of the session.

What it owns: the caller owns the `LogicalPlan`; `run` and `refusal` borrow it
and encode it again at each call, so it can be run again.

From `tests/test_sql_door.mojo`, `test_a_plan_bound_here_runs_later`:

```mojo
from komira_so_door import REFUSED_AT_EXECUTE
from komira_sql_door import SqlDoor, only_batch
from std.testing import assert_equal

var door = SqlDoor.open(workers=2)
door.register_parquet("t", "t.parquet")
var plan = door.bind("SELECT upper(s) AS u FROM t WHERE k = 12")
var batch = only_batch(door.run(plan))
assert_equal(batch.num_rows(), 1)
assert_equal(String(batch.column_as_string(0).get(0)), "ABCDEFGH")

var starved = SqlDoor.open(workers=2, memory_budget_bytes=1)
starved.register_parquet("t", "t.parquet")
var refusal = starved.refusal(starved.bind("SELECT k, s FROM t ORDER BY s"))
assert_equal(refusal.step, REFUSED_AT_EXECUTE)
assert_equal(refusal.code, "MEMORY_BUDGET_EXCEEDED")
```

## A check on the library it is given

A `Check` (`checks.mojo`) is a function of the library it runs on:
`LIBKOMIRA`, or the wrong-row stand-in as `WRONG_ANSWERS` (every call answers,
with rows that are not the ones asked for) or `WRONG_REFUSALS` (every call is
refused, with a code and a message of its own). A test runs its check on
`LIBKOMIRA`, and `require_each_fails(names, checks)` raises, naming them,
unless every check fails on the stand-in in both modes. `open_door(library)`
opens a `SoDoor` on the library a check is given, and
`open_sql_door(library, workers=..., memory_budget_bytes=...)` a `SqlDoor`;
the options reach libkomira alone, as the stand-in reads neither. The
stand-in is staged at `WRONG_ROW` (`standin/wrong_row.lib`) by the test's BUCK
entry.

What it owns: each call opens a fresh session, which the caller owns; nothing
is shared between two checks.

From `tests/test_sql_door.mojo`, `test_a_check_opens_the_library_it_is_given`:

```mojo module
from komira_so_door import LIBKOMIRA, WRONG_ANSWERS, require_each_fails
from komira_sql_door import open_sql_door
from std.testing import assert_equal


def _one_row(library: Int) raises:
    var door = open_sql_door(library)
    door.register_parquet("t", "t.parquet")
    assert_equal(door.ask("SELECT upper(s) AS u FROM t WHERE k = 12").only_batch().num_rows(), 1)


def main() raises:
    _one_row(LIBKOMIRA)
    require_each_fails(["one_row"], [_one_row])
    var starved = open_sql_door(LIBKOMIRA, memory_budget_bytes=1)
    starved.register_parquet("t", "t.parquet")
    var plan = starved.bind("SELECT k, s FROM t ORDER BY s")
    assert_equal(starved.refusal(plan).code, "MEMORY_BUDGET_EXCEEDED")
    var answering = open_sql_door(WRONG_ANSWERS)
    assert_equal(answering.run(plan).num_rows(), 4)
```
