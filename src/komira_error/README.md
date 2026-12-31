# komira_error

The one error type every Mojo komira package raises. A `KomiraError` says where
a query failed, as a `Stage`, and keeps what the library said about it: the
code, the step, the status of the C call, and the message.

Every example below runs as a test when the package is built.

## The stages

A query fails in one of six stages:

| stage | what failed |
|---|---|
| `Stage.SETUP` | before a query runs: the library could not be used, no context was made, or an argument was refused |
| `Stage.PARSE` | reading the SQL text, or a plan's bytes |
| `Stage.BIND` | resolving names, types and sources, a table binding among them |
| `Stage.OPTIMIZE` | optimizing the logical plan |
| `Stage.PHYSICAL_PLAN` | building the physical plan |
| `Stage.RUNTIME` | running it, or reading its answer |

The library reports each refusal at a step, `parse`, `bind`, `optimize`,
`lower` or `execute`, or at none. `stage_of` is the table from that step, and
the code, to a stage. With no step, a `PLAN_WIRE_*` code is the decoding of a
plan's bytes, and anything else was refused before any step ran.

```mojo module
from komira_error import Stage, stage_of
from std.testing import assert_true


def main() raises:
    assert_true(stage_of(String("parse"), String("SQL_SYNTAX_ERROR")) == Stage.PARSE)
    assert_true(stage_of(String("lower"), None) == Stage.PHYSICAL_PLAN)
    assert_true(stage_of(String("execute"), String("MEMORY_BUDGET_EXCEEDED")) == Stage.RUNTIME)
    assert_true(stage_of(None, String("PLAN_WIRE_MALFORMED")) == Stage.PARSE)
    assert_true(stage_of(None, None) == Stage.SETUP)
    print(Stage.PHYSICAL_PLAN)
```

## The error

`KomiraError` has the fields `stage`, `code`, `step`, `status` and `message`.
`code`, `step` and `status` are none when there is nothing to say: an error
that never reached the C interface has no status, and a refusal with no code
has none. Printed, it is its message.

A function raises it by type (`raises KomiraError`), so `except e:` gives `e`
that type. A `try` body that calls such a function may call only functions
that raise the same type.

```mojo module
from komira_error import KomiraError, Stage
from std.testing import assert_equal, assert_true


def main() raises:
    def refuse() raises KomiraError:
        raise KomiraError(
            Stage.RUNTIME,
            "execute: the query needs more memory than its budget",
            code=String("MEMORY_BUDGET_EXCEEDED"),
            step=String("execute"),
            status=-3,
        )

    var stage = Stage.SETUP
    var text = String("")
    try:
        refuse()
    except e:
        stage = e.stage
        text = String(e)
    assert_true(stage == Stage.RUNTIME)
    assert_equal(text, "execute: the query needs more memory than its budget")
```

## The codes the Mojo packages raise

The library's codes keep their names. A Mojo package raises these of its own:

| code | stage | when |
|---|---|---|
| `ARGUMENT_INVALID` | `SETUP` | an argument is refused before any call: an option below 1, a string holding a NUL byte, an empty location |
| `COLUMN_NOT_FOUND` | `BIND` | a frame names a column its input does not have |
| `CONTEXT_NOT_CREATED` | `SETUP` | the library made no context: the engine did not start |
| `CPU_UNSUPPORTED` | `SETUP` | the CPU lacks a feature the library was built for |
| `EXPRESSION_UNSUPPORTED` | `BIND` | a frame's expression the package builds no plan for: an operator over a column type it has no rule for, an aggregate where none may be |
| `LIBRARY_NOT_LOADED` | `SETUP` | the library file could not be opened, or the CPU's features could not be read |
| `LIBRARY_VERSION_UNSUPPORTED` | `SETUP` | the library reports an interface version this package cannot use, or lacks a call its version promises |
| `NAME_DUPLICATED` | `BIND` | two output columns of one frame verb have the same name |
| `RESULT_NOT_READ` | `RUNTIME`, `BIND` | an answer of the library could not be read: a query's result (`RUNTIME`), a source's bytes (`BIND`) |

```mojo module
from komira_error import (
    ARGUMENT_INVALID,
    COLUMN_NOT_FOUND,
    CONTEXT_NOT_CREATED,
    CPU_UNSUPPORTED,
    EXPRESSION_UNSUPPORTED,
    KomiraError,
    LIBRARY_NOT_LOADED,
    LIBRARY_VERSION_UNSUPPORTED,
    NAME_DUPLICATED,
    RESULT_NOT_READ,
    Stage,
)
from std.testing import assert_equal, assert_false


def main() raises:
    var e = KomiraError(Stage.SETUP, "threads must be at least 1, not 0", code=String(ARGUMENT_INVALID))
    assert_equal(e.code.value(), "ARGUMENT_INVALID")
    assert_false(Bool(e.status))
    print(CONTEXT_NOT_CREATED, CPU_UNSUPPORTED, LIBRARY_NOT_LOADED, LIBRARY_VERSION_UNSUPPORTED, RESULT_NOT_READ)
    print(COLUMN_NOT_FOUND, EXPRESSION_UNSUPPORTED, NAME_DUPLICATED)
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/komira_error`, version 0.1.0 (`mopm.toml`). The library is `src/komira_error/`, its test is `tests/`. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_held` | the coverage metrics this package holds at the 99% target, one per line (`line`, `branch`), read by the coverage gate |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once the test of `tests/` has passed. After any change to a source, a test, or a manifest of this package, run `buildrules mojo sync`, commit what it writes, and build `komira//src/komira_error:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.komira_error-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the test has passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:komira_error` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the test is not run again.
