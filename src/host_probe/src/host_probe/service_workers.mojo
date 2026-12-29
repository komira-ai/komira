# =============================================================================
# service_workers — the worker count of a runtime that shares its host
# =============================================================================
#
# A service that shares its host with other processes runs one unpinned
# worker per LOGICAL CPU the process may use: its tasks are I/O and request
# handling, so two of them on the two hyperthreads of one core lose little to
# each other, and the OS hands out time per logical CPU. The count is capped
# by the cgroup v2 `cpu.max` quota, rounded up, because threads past the CPU
# time the cgroup may use only add context switches. A configured count
# (`worker_threads`, from the service's flags) wins over both.
#
# This is not `engine_worker_count`, which counts PHYSICAL cores for the
# engine's compute workers.
#
# The rule is `derive_service_worker_count`, a pure function of the counts.
# `service_worker_count` feeds it this process's affinity mask (taken once per
# process, before any thread pins itself, so a pinned thread cannot shrink it)
# and its quota, which it reads on each call (not cached). A runtime calls it
# once, at start.
# =============================================================================

from std.sys import num_logical_cores
from std.sys.info import CompilationTarget

from host_probe.cpu_topology import (
    _read_allowed_cpus,
    _read_cgroup_v2_quota_cores,
)


struct WorkerThreadsError(Copyable, Movable, Writable):
    """A configured worker count below 1; `worker_threads` is the count that
    was refused."""

    var worker_threads: Int

    def __init__(out self, worker_threads: Int):
        self.worker_threads = worker_threads

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            "host_probe: worker_threads must be at least 1 (worker_threads=",
            self.worker_threads,
            ")",
        )


def derive_service_worker_count(
    logical_cpus: Int, quota_cores: Int, worker_threads: Optional[Int]
) raises WorkerThreadsError -> Int:
    """The worker count of a runtime that shares its host.

    Args:
        logical_cpus: The logical CPUs in the process's affinity mask; 0 when
            the mask could not be read.
        quota_cores: The cgroup v2 quota as whole CPUs, rounded up
            (`cpu_max.cpu_max_quota_cores`); 0 for no quota.
        worker_threads: A configured count, which wins when given.

    Returns:
        `worker_threads` when given; else `logical_cpus` capped by
        `quota_cores` when that is above 0; at least 1.

    Raises:
        WorkerThreadsError: `worker_threads` is given and below 1.
    """
    if worker_threads:
        var configured = worker_threads.value()
        if configured < 1:
            raise WorkerThreadsError(configured)
        return configured
    var n = logical_cpus
    if quota_cores > 0 and quota_cores < n:
        n = quota_cores
    return max(n, 1)


def service_worker_count(
    worker_threads: Optional[Int] = None,
) raises WorkerThreadsError -> Int:
    """The worker count of a runtime that shares this host:
    `derive_service_worker_count` over this process's affinity mask and cgroup
    v2 quota. Off Linux, and when the mask cannot be read, the logical count
    is `num_logical_cores()`; off Linux there is no quota.

    Args:
        worker_threads: A configured count, which wins when given.

    Returns:
        The count, at least 1.

    Raises:
        WorkerThreadsError: `worker_threads` is given and below 1.
    """
    var mask_cpus = 0
    var quota = 0
    comptime if CompilationTarget.is_linux():
        mask_cpus = len(_read_allowed_cpus())
        quota = _read_cgroup_v2_quota_cores()
    return _service_worker_count_from(
        mask_cpus, num_logical_cores(), quota, worker_threads
    )


def _service_worker_count_from(
    mask_cpus: Int,
    logical_cores: Int,
    quota_cores: Int,
    worker_threads: Optional[Int],
) raises WorkerThreadsError -> Int:
    """`service_worker_count` over what it read: the CPUs of the affinity
    mask (0 when it could not be read, and off Linux), the logical cores of
    the machine (used when the mask is 0), the quota cores and the configured
    count."""
    var logical = mask_cpus
    if logical == 0:
        logical = logical_cores
    return derive_service_worker_count(logical, quota_cores, worker_threads)
