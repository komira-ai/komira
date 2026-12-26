# cgroup

cgroup v2 for a process that bounds its children: find the process's own
cgroup, hand controllers down, make and remove a child, write the child's
limits, kill everything in it, and read what it used as plain values.

| what | how |
|---|---|
| the own cgroup | `Cgroup.own()`: the `0::` line of `/proc/self/cgroup`, under `/sys/fs/cgroup` |
| move in the tree | `parent()`, `child(leaf)` (nothing is touched) |
| shape the tree | `make_child(leaf)`, `remove()` (deepest first), `controllers()`, `subtree_control()`, `enable_controllers(...)` |
| write a limit | `write_cpu_max`, `write_cpu_weight`, `write_cpuset_cpus`, `write_cpuset_mems`, `write_memory_oom_group`, `write_memory_max`, `write_memory_high`, `write_memory_low`, `write_memory_min`, `write_memory_swap_max`, `write_memory_zswap_writeback` |
| end it | `kill()` (`cgroup.kill`) |
| read what it used | `memory_current`, `memory_peak`, `memory_events`, `cpu_stat`, `cpu_pressure`, `memory_pressure`, `io_pressure` |
| read a limit | `cpu_max`, `memory_max` |
| the text of a file | `parse_memory_events`, `parse_cpu_stat`, `parse_pressure`, `parse_cpu_max`, `parse_limit`, `parse_count`, `own_cgroup_of`, `parent_of`, `format_cpu_max`, `format_limit` |

A `Cgroup` is a mount and a name under it, so a test points it at a scratch
directory shaped like `/sys/fs/cgroup` and a production caller at the real
mount. Every file call is the standard library's (`open`, `mkdir`, `rmdir`,
`listdir`): the package has no C shim and makes no foreign call, and the
library depends on nothing but the standard library (its tests take their
scratch directory from `runtime_paths`, a dev-dependency). It applies no policy: which limits a child
gets, and what a caller does with the counters, are the caller's.

Every call raises a `CgroupError` on failure: its `kind` says what was being
done (`READ`, `WRITE`, `MAKE`, `REMOVE`, `PARSE`, or `REFUSED` for an argument
refused before any call), `path` the file, `detail` why. A value the kernel
does not accept is its refusal, a `WRITE`. A write into a cgroup whose
directory is gone is a `WRITE` too ("no such cgroup"), checked before the file
is opened, so no write ever makes a directory.

Every example below runs as a test when the package is built, so it cannot
go stale.

## A child with limits

A scratch tree stands in for `/sys/fs/cgroup` here; on a host, `Cgroup.own()`
finds the process's cgroup under the real mount. The process's cgroup hands
`cpu` and `memory` to its children, and the child gets its limits before
anything runs in it. Each write is the text the kernel takes.

```mojo
from cgroup import Cgroup, Controller, CpuMax
from std.os import makedirs
from std.tempfile import mkdtemp
from std.testing import assert_equal

var root = mkdtemp(prefix="cgroup_readme_")
makedirs(root + "/mnt/system.slice/agent.service", exist_ok=True)
with open(root + "/self_cgroup", "w") as f:
    f.write("0::/system.slice/agent.service\n")

var service = Cgroup.own(root + "/mnt", root + "/self_cgroup")
var controllers = List[Controller]()
controllers.append(Controller.CPU)
controllers.append(Controller.MEMORY)
service.enable_controllers(controllers)

var lease = service.make_child("lease-1")
lease.write_memory_oom_group(True)  # an OOM kill takes the whole lease
lease.write_memory_max(UInt64(3 << 30))  # 3 GiB; None writes "max"
lease.write_cpu_weight(UInt64(250))  # 2.5 times the default share
lease.write_cpu_max(CpuMax(UInt64(150_000), 100_000))  # 1.5 CPUs
lease.write_cpuset_cpus("2-3")  # only CPUs 2 and 3
lease.write_memory_high(UInt64(5 << 29))  # throttled above 2.5 GiB
lease.write_memory_swap_max(UInt64(0))  # no swap

assert_equal(lease.name(), "/system.slice/agent.service/lease-1")
with open(lease.dir() + "/cpu.max", "r") as f:
    assert_equal(f.read(), "150000 100000")
with open(service.dir() + "/cgroup.subtree_control", "r") as f:
    assert_equal(f.read(), "+cpu +memory")

# The kernel writes the counters; the scratch tree stands in for it.
with open(lease.dir() + "/memory.current", "w") as f:
    f.write("1056768\n")
assert_equal(lease.memory_current(), UInt64(1056768))
assert_equal(lease.memory_max().value(), UInt64(3 << 30))

lease.kill()  # every process in the lease and below it

# On the kernel's file system a cgroup's files go with it; on a scratch tree
# a written file would keep its directory, so this child has none.
var spare = service.make_child("spare")
_ = spare.make_child("inner")
spare.remove()  # the child and every cgroup below it, deepest first
```

## What a child used

The counters come back as plain values. A counter the kernel did not write is
`None`, never 0: `cpu.stat` has no throttling lines without the `cpu`
controller, and a kernel before 5.17 has no `oom_group_kill`.

The methods read the child's files. On a host the kernel writes them; on this
scratch tree the example writes them first, in the kernel's text.

```mojo module
from cgroup import Cgroup, CpuMax
from std.os import makedirs
from std.tempfile import mkdtemp
from std.testing import assert_equal, assert_false, assert_true


def kernel_writes(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def main() raises:
    var mount = mkdtemp(prefix="cgroup_readme_used_")
    makedirs(mount + "/system.slice/agent.service/lease-2", exist_ok=True)
    var service = Cgroup(mount, "/system.slice/agent.service")
    var lease = service.child("lease-2")  # names the child; touches nothing

    var svc = service.dir() + "/"
    kernel_writes(svc + "cgroup.controllers", "cpuset cpu io memory pids\n")
    kernel_writes(svc + "cgroup.subtree_control", "cpu memory\n")
    assert_equal(len(service.controllers()), 5)
    assert_equal(service.subtree_control()[1], "memory")

    lease.write_cpuset_mems("0")  # memory from NUMA node 0 only
    lease.write_memory_low(UInt64(1 << 30))  # reclaimed last below 1 GiB
    lease.write_memory_min(UInt64(256 << 20))  # never reclaimed below 256 MiB
    lease.write_memory_zswap_writeback(False)  # compressed pages stay in RAM
    lease.write_cpu_max(CpuMax(None, 100_000))  # writes "max 100000"
    assert_false(Bool(lease.cpu_max().quota_us))  # no quota

    var d = lease.dir() + "/"
    kernel_writes(d + "memory.peak", "2113536\n")
    kernel_writes(d + "memory.events", "low 0\nhigh 0\nmax 0\noom 0\noom_kill 0\n")
    kernel_writes(d + "cpu.stat", "usage_usec 9631\nuser_usec 7036\nsystem_usec 2595\n")
    var pressure = "some avg10=0.00 avg60=0.00 avg300=0.00 total=0\n"
    kernel_writes(d + "cpu.pressure", pressure)
    kernel_writes(d + "memory.pressure", pressure)
    kernel_writes(d + "io.pressure", pressure)
    assert_equal(lease.memory_peak(), UInt64(2113536))
    assert_equal(lease.memory_events().oom_kill, UInt64(0))
    assert_false(Bool(lease.memory_events().oom_group_kill))  # a 5.15 kernel's file
    assert_equal(lease.cpu_stat().system_usec.value(), UInt64(2595))
    assert_true(Bool(lease.cpu_pressure().some))
    assert_false(Bool(lease.memory_pressure().full))  # no full line here
    assert_equal(lease.io_pressure().some.value().total_usec, UInt64(0))
```

The same values come from the text alone:

```mojo
from cgroup import parse_cpu_stat, parse_memory_events, parse_pressure
from std.testing import assert_equal, assert_false, assert_true

var events = parse_memory_events(
    "low 0\nhigh 0\nmax 12\noom 1\noom_kill 3\noom_group_kill 1\n",
    "memory.events",
)
assert_equal(events.max, UInt64(12))  # usage reached memory.max 12 times
assert_equal(events.oom_kill, UInt64(3))  # the OOM killer killed 3 processes
assert_equal(events.oom_group_kill.value(), UInt64(1))

var stat = parse_cpu_stat("usage_usec 9631\nuser_usec 7036\nsystem_usec 2595\n")
assert_equal(stat.usage_usec.value(), UInt64(9631))
assert_false(Bool(stat.nr_throttled))  # no cpu controller: absent, not 0

var memory = parse_pressure(
    "some avg10=1.23 avg60=0.40 avg300=0.08 total=4120\n"
    + "full avg10=0.50 avg60=0.10 avg300=0.00 total=1501\n"
)
assert_equal(memory.some.value().avg10_centi, UInt32(123))  # 1.23 %
assert_equal(memory.full.value().total_usec, UInt64(1501))
assert_true(Bool(memory.full))
```

## Limits as text

`cpu.max` is `<quota> <period>` or `max <period>` in microseconds; a memory
limit is a number of bytes or `max`. The parsers take exactly the shapes the
kernel writes.

```mojo
from cgroup import format_cpu_max, format_limit, parse_count, parse_cpu_max, parse_limit
from std.testing import assert_equal, assert_false, assert_true

var capped = parse_cpu_max("150000 100000\n")
assert_equal(capped.value().quota_us.value(), UInt64(150000))
assert_false(Bool(parse_cpu_max("max 100000\n").value().quota_us))  # no quota
assert_false(Bool(parse_cpu_max(" 1 100000")))  # not the kernel's shape
assert_equal(format_cpu_max(capped.value()), "150000 100000")

assert_false(Bool(parse_limit("max\n", "memory.max")))  # no limit
assert_equal(parse_limit("536870912\n", "memory.max").value(), UInt64(536870912))
assert_equal(format_limit(None), "max")
assert_equal(format_limit(UInt64(536870912)), "536870912")
assert_equal(parse_count("1056768\n", "memory.current"), UInt64(1056768))
```

## The own cgroup and its parents

```mojo
from cgroup import Cgroup, own_cgroup_of, parent_of
from std.testing import assert_equal, assert_false

assert_equal(own_cgroup_of("0::/user.slice/s.scope\n").value(), "/user.slice/s.scope")
assert_false(Bool(own_cgroup_of("1:cpu:/x\n")))  # cgroup v1 alone
assert_equal(parent_of("/user.slice/s.scope"), "/user.slice")

var scope = Cgroup("/sys/fs/cgroup", "/user.slice/s.scope")
assert_equal(scope.dir(), "/sys/fs/cgroup/user.slice/s.scope")
assert_equal(scope.parent().value().name(), "/user.slice")
assert_false(Bool(Cgroup("/sys/fs/cgroup", "/").parent()))  # the root
```

## Tests

The tests run on scratch trees under the runner's private directory, never on
the host's cgroup mount:

- `tests/test_own_cgroup.mojo`: the `0::` line and parents from literals,
  `Cgroup.own` on a scratch proc file, children and the names `child` refuses.
- `tests/test_limits_text.mojo`: `cpu.max`, the memory limits and single counts
  as text.
- `tests/test_memory_events.mojo`: `memory.events` fixtures of two kernels.
- `tests/test_cpu_stat_and_pressure.mojo`: `cpu.stat` and pressure fixtures.
- `tests/test_child_files.mojo`: the files written for a child, the reads, and
  `remove`.

The cases on a real cgroup v2 are `//src/cgroup/integration:cgroup_integration`
(`integration/test_cgroup_integration.mojo`), a named target the farm runs and
the pull request check leaves out: it reads `/proc/self/cgroup` and
`/sys/fs/cgroup`, and makes a child of the process's own cgroup when the
process may.

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `cgroup`, version 0.1.0
(`mopm.toml`). The library is `src/cgroup/` (`tree.mojo`, `Cgroup` and `Controller`; `parse.mojo`, the text of
each file; `error.mojo`, `CgroupError`; and the `__init__.mojo` that re-exports them), its tests are `tests/`. The
package has no dependencies, no native archive and no C shim. Its tests find the runner's private directory with
`runtime_paths`, a sibling package named under `[dev-dependencies]` of `mopm.toml`: it is locked and built for the
tests, and is not part of the packed package. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dev-dependency and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path package of the dev-dependency, as `mopm lock` writes them (no registry is reached: it is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses (written by hand) |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `coverage_held` | the metrics the package holds at the coverage target: line and branch |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifest of the sibling; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once the tests have passed. After any change to a source, a test, a manifest
of this package or of a sibling, run `buildrules mojo sync` with the packages staged, commit what it writes, and build
`komira//src/cgroup:lib` on the farm.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package
(`mojo-komira-ai.cgroup-0.1.0-mojo1.1.0_0.conda`), which records no dependency beyond the compiler (`:conda_holds` reads
that back, so a dev-dependency that leaked into the package turns it red). Publishing it (`mopm publish`) uploads, so it
is a step of a CI job that takes that file, not a build action.

`:cgroup` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`), with no `deps`. It also compiles and
runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
