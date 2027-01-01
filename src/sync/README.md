# sync

`SpinMutex`, a mutual-exclusion lock for plain (non-async) code, over one
atomic word: `try_lock` takes it if it is free, `lock` waits until this call
takes it, `unlock` releases it. A waiter retries with a `sched_yield` between
attempts, then sleeps in short `usleep` steps, so a holder that blocks for a
while (a network refresh) does not cost a busy core per waiter. To share it
between threads, put it behind one shared handle (an `ArcPointer`).

The lock is not reentrant (a thread that locks twice deadlocks itself), not
fair (a waiter has no place in a queue), and does not poison: a holder that
raises must unlock on every path. It guards nothing by itself; the caller
keeps the data it protects next to it.

The package also has `Condvar`, a signal with a timed wait read from a `Clock`
(section "Condvar" below).

## Examples

A held lock is not taken again until it is released:

```mojo module
from std.testing import assert_false, assert_true
from sync import SpinMutex


def main() raises:
    var m = SpinMutex()
    assert_true(m.try_lock())   # free: this call takes it
    assert_false(m.try_lock())  # held: refused, without waiting
    m.unlock()
    assert_true(m.try_lock())   # free again
    m.unlock()
```

A critical section that may raise unlocks on every path:

```mojo module
from std.testing import assert_equal, assert_true
from sync import SpinMutex


def bump(mut m: SpinMutex, mut counter: Int, fail: Bool) raises:
    m.lock()
    try:
        counter += 1
        if fail:
            raise Error("refresh failed")
    finally:
        m.unlock()


def main() raises:
    var m = SpinMutex()
    var counter = 0
    bump(m, counter, False)
    try:
        bump(m, counter, True)
    except e:
        assert_equal(String(e), "refresh failed")
    assert_equal(counter, 2)
    assert_true(m.try_lock())  # the raising call did not leave it held
    m.unlock()
```

## Condvar

`Condvar` is a signal one thread gives and another waits for, with a time limit, for threads that are not reactor
tasks (a worker thread waiting for an order or for its next step). `notify` gives the signal. `wait_until(clock,
deadline_ns)` returns True when a signal ended the wait and False when `clock`, any `Clock` of the `clock` package,
read `deadline_ns` or later first.

A signal given while no thread waits is kept for the next wait, which returns at once; signals given before one wait
end that wait only. The wait reads its time from the clock it is given: on `MonotonicClock` it is an ordinary timed
wait, and on a `ManualClock` only the test moving the clock to the limit ends it, never the machine's time passing.
Between two readings the waiter waits for the time still left by the last reading, on the machine's clock, so a test
on a `ManualClock` keeps its limits a few microseconds ahead. It is built on a pthread mutex and condition variable
(on Linux bound to `CLOCK_MONOTONIC`, on macOS waited on with a relative time), so a change of the wall clock does
not stretch a wait. To share it between threads, put it behind one shared handle (an `ArcPointer`).

A signal given before the wait is not lost, and a wait with no signal ends when the clock reaches its limit:

```mojo module
from std.testing import assert_false, assert_true
from clock import ManualClock
from sync import Condvar


def main() raises:
    var cv = Condvar()
    var clock = ManualClock(start_ns=UInt64(1_000))
    cv.notify()                                       # nobody waits yet: kept
    assert_true(cv.wait_until(clock, UInt64(5_000)))  # signalled, at once
    clock.advance_ns(UInt64(4_000))                   # the clock reaches the limit
    assert_false(cv.wait_until(clock, UInt64(5_000))) # no signal: the time limit
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `sync`, version 0.1.0
(`mopm.toml`). The library is `src/sync/` (`spin_mutex.mojo`, `condvar.mojo` and the `__init__.mojo` that
re-exports `SpinMutex` and `Condvar`), its tests are `tests/`. The package depends on `atomic_alias` and `clock`,
sibling packages named under `[dependencies]` of `mopm.toml`, and has no native archive and no C shim: `Condvar`
calls libc's pthread functions directly. Its tests fork real threads with `fork_join`, a sibling named under
`[dev-dependencies]`: it is locked and built for the tests, and is not part of the packed package. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies, the dev-dependency and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path packages of the closure (`atomic_alias`, `clock`, and `fork_join` with its own dependency), as `mopm lock` writes them (no registry is reached: they are siblings) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses (written by hand) |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the siblings; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once the tests have passed. After any change to a source, a test, a manifest
of this package or of a sibling, run `buildrules mojo sync` with the packages staged, commit what it writes, and build
`komira//src/sync:lib` on the farm.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package
(`mojo-komira-ai.sync-0.1.0-mojo1.3.0_0.conda`), which records its dependencies beyond the compiler,
`mojo-komira-ai.atomic_alias >=0.1,<0.2` and `mojo-komira-ai.clock >=0.1,<0.2` (`:conda_holds` reads them back, so a dev-dependency that leaked into the package
turns it red). Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build
action.

`:sync` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`), with `deps` naming
`atomic_alias` and `clock`. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`;
the tests are not run again.
