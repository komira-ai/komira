# clock

The process clocks, each read as a plain integer:

| function | clock | unit |
|---|---|---|
| `now_ns()` | monotonic (`CLOCK_MONOTONIC` on Linux, `CLOCK_UPTIME_RAW` on macOS) | nanoseconds, for measuring intervals |
| `now_unix_ms()` | wall clock (`CLOCK_REALTIME`) | milliseconds since the Unix epoch |
| `now_unix_us()` | wall clock (`CLOCK_REALTIME`) | microseconds since the Unix epoch |
| `thread_cpu_ns()` | the calling thread's CPU time (`CLOCK_THREAD_CPUTIME_ID`) | nanoseconds |

And the `Clock` trait, for code that decides by the time (a deadline, a
timeout, the age of a thing) and takes its clock as a value: `MonotonicClock`
reads `now_ns()`, and `ManualClock` moves only when a test moves it.

Every read is a direct `clock_gettime` call (on macOS, `now_ns` is
`clock_gettime_nsec_np`). The package has no C shim and depends on nothing
but the standard library (its tests also use `fork_join`), so any
package can import it. A read the platform
refuses returns 0; neither kernel documents that as possible for these
clocks.

The functions read the real clock and nothing else: there is no process-wide
override and no environment variable. Code that needs a "now" a test controls
takes a `Clock` (below), or the instant as an argument.

Every example below runs as a test when the package is built, so it cannot
go stale.

## Measuring an interval

`now_ns()` never goes backwards, so the difference of two reads is the
elapsed time. It is a vDSO call on Linux (no system call), cheap enough for
a hot path.

```mojo module
from clock import now_ns
from std.testing import assert_true


def main() raises:
    var start = now_ns()
    var total = 0
    for i in range(1000):
        total += i  # the work being measured
    var elapsed = now_ns() - start  # nanoseconds; never negative
    print("summed", total, "in", elapsed, "ns")
    assert_true(total == 499500)
    assert_true(now_ns() >= start)
```

The reads are monotonic, so `elapsed` cannot underflow. Its value depends on the
machine, so report it (a metric, a log line) rather than compare it to a
constant.

## Wall-clock time

`now_unix_ms()` and `now_unix_us()` read the same wall clock in two units:
milliseconds for expiry timestamps and HTTP `Date` headers, microseconds for
timestamp comparisons. Use them for instants, never for intervals: the wall
clock can step.

```mojo module
from clock import now_unix_ms, now_unix_us
from std.testing import assert_true


def main() raises:
    var ms_before = now_unix_ms()
    var us = now_unix_us()
    var ms_after = now_unix_ms()
    assert_true(ms_before > Int64(1_000_000_000_000))  # a 13-digit epoch reading
    assert_true(ms_before < Int64(4_102_444_800_000))  # before 2100
    assert_true(us // 1000 >= ms_before and us // 1000 <= ms_after)
```

## CPU time of the calling thread

`thread_cpu_ns()` counts only the calling thread, so other busy threads in
the process do not inflate it. Bracketing a region with both clocks gives
its occupancy (CPU time over wall time); below 1.0 the thread spent part of
the region blocked. It is a real system call on Linux, ten to sixty times the
cost of `now_ns()`, so read it once per region, not per row.

```mojo module
from clock import now_ns, thread_cpu_ns
from std.testing import assert_true


def main() raises:
    var wall_start = now_ns()
    var cpu_start = thread_cpu_ns()
    var acc = UInt64(0)
    for i in range(20_000_000):
        acc = acc + UInt64(i) * UInt64(i)
    var cpu_busy = thread_cpu_ns() - cpu_start
    var wall_busy = now_ns() - wall_start
    assert_true(acc != UInt64(1))  # the loop's result is used
    assert_true(cpu_busy > UInt64(0))  # computing burns this thread's CPU
    # Occupancy is cpu_busy / wall_busy: near 1.0 for a loop that never blocks.
    # It depends on the machine and its load, so report it; do not assert on it.
    print("cpu", cpu_busy, "ns of wall", wall_busy, "ns")
```

## A clock a test moves

Code that judges a deadline takes any `Clock` and holds it. Production gives
it `MonotonicClock`, which reads `now_ns()`. A test gives it a copy of a
`ManualClock` and keeps the original: the copies share one time, and the time
moves only when `advance_ns` moves it, never on a read and never with the
machine's clock. So a test of a timeout neither sleeps nor depends on how fast
the machine is. The unit is nanoseconds, and only the difference of two
readings of one clock means anything.

```mojo module
from clock import Clock, ManualClock, MonotonicClock
from std.testing import assert_equal, assert_false, assert_true


struct Lease[C: Clock](Movable):
    var clock: Self.C
    var expires_ns: UInt64

    def __init__(out self, var clock: Self.C, ttl_ns: UInt64):
        self.expires_ns = clock.now_ns() + ttl_ns
        self.clock = clock^

    def expired(self) -> Bool:
        return self.clock.now_ns() >= self.expires_ns


def main() raises:
    var clock = ManualClock(start_ns=1_000)
    var lease = Lease(clock.copy(), ttl_ns=500)
    assert_false(lease.expired())
    clock.advance_ns(499)
    assert_false(lease.expired())  # one nanosecond short
    clock.advance_ns(1)
    assert_true(lease.expired())  # the test moved the lease's clock
    assert_equal(clock.now_ns(), UInt64(1_500))

    var live = Lease(MonotonicClock(), ttl_ns=60_000_000_000)
    assert_false(live.expired())  # a minute on the machine's clock
```

`ManualClock` may be read and advanced from any thread; advances made at the
same time all land. An advance that would pass `UInt64.MAX` stops there
instead of wrapping round, so the clock never goes backwards.

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `clock`, version 0.1.0
(`mopm.toml`). The library is `src/clock/` (`clock.mojo`, the four functions; `seam.mojo`, the `Clock` trait and its two
conformers; and the `__init__.mojo` that re-exports them), its tests are `tests/`. The package has no dependencies, no native archive and no C shim. Its tests run
code on a second thread (one blocks in a join while another works; several advance one manual clock at once) and take
that thread helper from `fork_join`, a sibling package named under `[dev-dependencies]` of `mopm.toml`: it is locked and
built for the tests, and is not part of the packed package.
The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dev-dependency and where the library and its test are |
| `mopm.lock` | the toolchain pins and the path packages of the dev-dependency's closure, as `mopm lock` writes them (no registry is reached: they are siblings) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses (written by hand) |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the siblings; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once the tests have passed. After any change to a source, a test, a manifest
of this package or of a sibling, run `buildrules mojo sync` with the packages staged, commit what it writes, and build
`komira//src/clock:lib` on the farm.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package
(`mojo-komira-ai.clock-0.1.0-mojo1.1.0_0.conda`), which records no dependency beyond the compiler (`:conda_holds` reads
that back, so a dev-dependency that leaked into the package turns it red). Publishing it (`mopm publish`) uploads, so it
is a step of a CI job that takes that file, not a build action.

`:clock` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`), with no `deps`. It also compiles and
runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
