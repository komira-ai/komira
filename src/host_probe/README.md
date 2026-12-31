# host_probe

What the host looks like: cgroup-aware CPU topology, memory and hugepage probes, worker placement.

The package's modules are each imported by name (the package root
re-exports nothing):

| module | what it answers |
|---|---|
| `host_probe.cpu_max` | the whole-CPU cap that a cgroup v2 `cpu.max` file sets |
| `host_probe.engine_placement` | `EnginePlacement`, the policy for pinning worker threads, as one plain value |
| `host_probe.cpu_topology` | which CPUs the process may use (cpuset- and cgroup-aware), split into compute and IO lanes, with NUMA nodes, and the thread-pinning calls |
| `host_probe.thp_policy` | the host's transparent-hugepage settings and whether hugepage advice pays off on it |
| `host_probe.proc_probe` | how much RAM a cache may size itself against |
| `host_probe.service_workers` | how many unpinned workers a runtime that shares its host runs |

Probes read the kernel (`sched_getaffinity`, `/sys`, `/proc`) once per
process and cache the answer. The cgroup v2 files (the process's own cgroup,
its `cpu.max` and the `memory.max` above it) are read through the
[`cgroup`](https://github.com/komira-ai/komira/blob/main/src/cgroup/README.md) package. None of them reads an environment variable,
and none raises over what it reads: on a probe failure, or off Linux, each
falls back to a stated safe value. (`service_worker_count` raises only to
refuse a configured count below 1.) The decisions are pure functions of what was read, kept
public so they can be checked without the host they describe.

Every example below runs as a test when the package is built, so it cannot
go stale.

## The pinning policy

`EnginePlacement()` turns every policy off: workers are unpinned, there is
no separate IO lane, no NUMA restriction and no reserved driver CPU. A
reserved driver CPU means something only when workers are pinned, which
`driver_reserved()` encodes. The program that embeds the engine sets the
policy (for example from its flags); nothing reads it from the environment.

```mojo module
from host_probe.cpu_topology import engine_driver_cpu, engine_numa_node_id, engine_worker_count
from host_probe.engine_placement import EnginePlacement
from std.testing import assert_equal, assert_false, assert_true


def main() raises:
    var off = EnginePlacement()
    assert_false(off.pin_workers or off.io_lane or off.numa_local)
    assert_false(EnginePlacement(reserve_driver_cpu=True).driver_reserved())
    assert_true(EnginePlacement(pin_workers=True, reserve_driver_cpu=True).driver_reserved())

    # With the default policy no CPU is reserved and no NUMA node is chosen,
    # and the worker count is at least 1 on any host.
    assert_equal(engine_driver_cpu(off), -1)
    assert_equal(engine_numa_node_id(off), -1)
    assert_true(engine_worker_count(off) >= 1)
```

## Where a pin lands

Worker `k` pins to the `k`-th CPU of the compute lane, so `nw` pinned workers
occupy only the lane's first `nw` CPUs. Which NUMA nodes they sit on is a
function of the worker count, not of the lane. These functions answer that
from a lane and the per-node CPU lists, with no system call. Node lists are
indexed by ordinal: the i-th online node, in ascending id order.

```mojo module
from host_probe.cpu_topology import numa_nodes_spanned, numa_nodes_spanned_by_pin, numa_pin_node_histogram, pinned_lane_prefix
from std.testing import assert_equal


def main() raises:
    # Two nodes of four CPUs each; the compute lane is all eight.
    var nodes: List[List[Int]] = [[0, 1, 2, 3], [4, 5, 6, 7]]
    var lane: List[Int] = [0, 1, 2, 3, 4, 5, 6, 7]

    assert_equal(numa_nodes_spanned(lane, nodes), 2)
    var first_three: List[Int] = [0, 1, 2]
    assert_equal(pinned_lane_prefix(lane, 3), first_three)
    assert_equal(len(pinned_lane_prefix(lane, 20)), 8)  # capped at the lane
    assert_equal(numa_nodes_spanned_by_pin(lane, 3, nodes), 1)
    assert_equal(numa_nodes_spanned_by_pin(lane, 6, nodes), 2)
    var four_and_two: List[Int] = [4, 2]
    assert_equal(numa_pin_node_histogram(lane, 6, nodes), four_and_two)
```

## The worker count of a service that shares its host

A runtime that shares its host with other processes runs one unpinned worker
per logical CPU the process may use, hyperthreads included, capped by the
cgroup v2 `cpu.max` quota rounded up, and at least one. A configured count
wins. `derive_service_worker_count` is that rule over plain counts;
`service_worker_count` applies it to this process's affinity mask, taken once
per process so a thread that pins itself cannot shrink it, and to its quota.
A configured count below 1 is refused with `WorkerThreadsError`.

```mojo module
from host_probe.cpu_max import cpu_max_quota_cores
from host_probe.service_workers import derive_service_worker_count, service_worker_count
from std.testing import assert_equal, assert_true


def main() raises:
    assert_equal(cpu_max_quota_cores("max 100000\n"), 0)  # no quota
    assert_equal(cpu_max_quota_cores("150000 100000\n"), 2)  # 1.5 CPUs rounds up

    # Eight logical CPUs: no quota, a quota of 1.5 CPUs, a configured count.
    var counts = List[Int]()
    var refused = String("accepted")
    try:
        counts.append(derive_service_worker_count(8, 0, None))
        counts.append(derive_service_worker_count(8, 2, None))
        counts.append(derive_service_worker_count(8, 2, 12))
        counts.append(derive_service_worker_count(0, 0, None))  # never 0
        counts.append(service_worker_count())
        _ = derive_service_worker_count(8, 0, 0)
    except e:
        refused = String(e)
    var want: List[Int] = [8, 2, 12, 1]
    for i in range(len(want)):
        assert_equal(counts[i], want[i])
    assert_true(counts[4] >= 1)
    assert_equal(refused, "host_probe: worker_threads must be at least 1 (worker_threads=0)")
```

## Transparent hugepages

The kernel lists every legal value of a hugepage setting and brackets the
active one. The parsers turn the file's text into a token, and
`resolve_auto_mode` decides the advice: `MADV_HUGEPAGE` only when the host's
setting is `madvise` and the process has not disabled hugepages. `always`
resolves to off (the kernel already does it, so the advice only adds cost),
and so does anything unreadable or unrecognised.
`hugepage_auto_advice_mode()` applies the same decision to this host.
On a kernel before Linux 5.0 `/proc/self/status` has no `THP_enabled:` field,
so a process that set `PR_SET_THP_DISABLE` reads as available. The package's
tests observe that row on the real kernel and so require Linux 5.0 or later.

```mojo module
from host_probe.thp_policy import ADVICE_HUGEPAGE, ADVICE_OFF, THP_DEFRAG_DEFER, THP_DEFRAG_DEFER_MADVISE, THP_ENABLED_ALWAYS, THP_ENABLED_MADVISE, THP_ENABLED_UNKNOWN, THP_PROCESS_AVAILABLE, THP_PROCESS_DISABLED, parse_thp_defrag, parse_thp_enabled, parse_thp_process_enabled, resolve_auto_mode
from std.testing import assert_equal


def main() raises:
    assert_equal(parse_thp_enabled("always [madvise] never\n"), THP_ENABLED_MADVISE)
    assert_equal(parse_thp_enabled("[always] madvise never\n"), THP_ENABLED_ALWAYS)
    assert_equal(parse_thp_enabled(""), THP_ENABLED_UNKNOWN)  # a missing file
    assert_equal(parse_thp_defrag("always defer [defer+madvise] madvise never\n"), THP_DEFRAG_DEFER_MADVISE)

    assert_equal(parse_thp_process_enabled("Name:\tprog\nTHP_enabled:\t0\n"), THP_PROCESS_DISABLED)
    assert_equal(parse_thp_process_enabled("Name:\tprog\n"), THP_PROCESS_AVAILABLE)  # older kernels

    assert_equal(resolve_auto_mode(THP_ENABLED_MADVISE, THP_DEFRAG_DEFER, THP_PROCESS_AVAILABLE), ADVICE_HUGEPAGE)
    assert_equal(resolve_auto_mode(THP_ENABLED_MADVISE, THP_DEFRAG_DEFER, THP_PROCESS_DISABLED), ADVICE_OFF)
    assert_equal(resolve_auto_mode(THP_ENABLED_ALWAYS, THP_DEFRAG_DEFER, THP_PROCESS_AVAILABLE), ADVICE_OFF)
    assert_equal(resolve_auto_mode(THP_ENABLED_UNKNOWN, THP_DEFRAG_DEFER, THP_PROCESS_AVAILABLE), ADVICE_OFF)
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `host_probe`, version 0.1.0
(`mopm.toml`). The library is `src/host_probe/` (the modules of the table above), its tests are `tests/`. The
package depends on one sibling package, `cgroup` (`[dependencies]` of `mopm.toml`), which reads the cgroup v2 files
with the standard library's file calls; its `:lib` is built from that package's `:lib`. It has no native archive: it
calls only libc's `fopen`, `fread`, `fclose`, `sched_getaffinity` and `sched_setaffinity` (and the tests `prctl`)
through `external_call`, which the toolchain's default libraries resolve at link time, so it needs no shim and no link
flag. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependency and where the library and its tests are |
| `mopm.lock` | what `mopm lock` writes (with no registry reachable): the toolchain pins and the path package of the dependency |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses (written by hand) |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure (the branches are the compiler's IR decisions of the library's sources, `:coverage[branches]`); `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source,
a test, `mopm.toml`, `mopm.lock` or `mopm-toolchain.toml`, run `buildrules mojo sync`, commit what it
writes, and build `komira//src/host_probe:lib` on the farm. (The sync writes the toolchain pins,
`mojo_pins.bzl` and `mopm_pins.bzl`, to the directory the `[cells] toolchains` line of `.buckconfig` names:
`tools/build/cells/toolchains/` here.) A test file that `buildrules mojo sync` has not listed is not
run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package
(`mojo-komira-ai.host_probe-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed.
Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:host_probe` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). It also compiles and runs the
README's examples above (`[tests][readme]`) against `:lib`, which `:lib` does not do; the tests are not run again.
