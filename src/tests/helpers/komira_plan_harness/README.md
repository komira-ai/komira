# komira_plan_harness

Test-only. The canonical result text of a query result, for conformance suites
that run plans and compare results, and the calls that run a plan through a
shared library. The BUCK file's header says what each file holds and what each
welded test catches; this README is about `door_ffi.mojo`, the one file that
makes the C calls.

## door_ffi.mojo: the C calls behind Mojo values

Its clients are `door.mojo`'s `PlanDoor`, a plan door named on the command
line, and [`komira_so_door`](../komira_so_door/README.md)'s `SoDoor`, the
published libkomira, and `SoSession`, which makes libkomira's other calls
(tables, SQL, credentials, bindings, a UDF runtime) on a `DoorSession`'s
context through the functions at the end of the file. It is the only code of
any of them that holds a foreign pointer. It says what a call returned; which library is accepted, and how a
refusal is worded, is the client's.

The types a plan call and a run handle use, by name:

| type | what it is | what it owns and frees |
|---|---|---|
| `DoorLibrary(path)` | an opened shared library | its handle, never closed: a Mojo library closed while its runtime's globals or threads are live kills the process at exit |
| `DoorRun(session)` | a run handle, from `komira_run_new` | the handle, freed once by `komira_run_free` when the `DoorRun` is destroyed; `Movable`, not `Copyable`. It holds the library, not the session |
| `DoorSession(lib)`, `DoorSession(lib, workers, memory_budget_bytes)` | one context of a library, from `komira_ctx_new` or `komira_ctx_new_with_options` | the context, freed once by `komira_ctx_free` when the session is destroyed; `Movable`, not `Copyable` |
| `PlanAnswer` | what a plan call answered: its status, and a `Table` when that is `DOOR_OK` | its rows: every buffer is copied out of the library's Arrow C stream, which is released exactly once |
| `RunProgress` | what `DoorRun.progress()` reports: the segments finished (`done`) and counted (`total`) | plain integers, no foreign pointer |

`DoorSession.plan_stream(plan)` runs plan bytes through `komira_plan_stream`.
`DoorSession.plan_stream_run(plan, run)` runs them through
`komira_plan_stream_run` under `run`, whose `cancel()` stops the plans run
under it and whose `progress()` counts their segments. The call borrows `run`
for the call only, and the plan's bytes too. A handle made through another
`DoorLibrary` is `PLAN_DOOR_FOREIGN_RUN`, before any call: only the library that
made a handle can read it. A `DoorRun` makes the calls `run_calls()` names, and
its caller checks they are there before it makes one (`SoDoor.new_run` does):

```mojo
from komira_plan_harness.door_ffi import run_calls
from std.testing import assert_true

var calls = run_calls()
var named: List[String] = [
    "komira_plan_stream_run",
    "komira_run_cancel",
    "komira_run_free",
    "komira_run_new",
    "komira_run_progress",
]
for name in named:
    assert_true(name in calls, name)
```

A run handle needs a library that exports those calls, and this package names
no such library: it is a test dependency of the engine, so it cannot wait for
libkomira, which is built from the engine, and its plan-door stubs export no
run call. So the examples of a run handle are in
[`komira_so_door`'s README](../komira_so_door/README.md#a-run-handle-progress-and-cancel),
where they run against libkomira through `SoDoor.new_run`.
