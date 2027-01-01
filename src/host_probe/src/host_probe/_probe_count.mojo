# =============================================================================
# _probe_count — the process's probe counters, in one `_Global` slot
# =============================================================================
#
# `topology_probe_count()` (cpu_topology.mojo) and `thp_probe_count()`
# (thp_policy.mojo) each say how many times this process ran an UNCACHED
# probe: they are the falsifiers of the two per-process freezes. Both counters
# live in one process-lifetime slot, and `_probe_count_add` is the one place
# that reaches it, for a read (`delta` 0) and for a bump (`delta` 1) alike.
# =============================================================================

from std.ffi import _Global
from std.memory import OwnedPointer
from std.memory.alloc import unsafe_alloc

# The counter of `CpuTopology`'s uncached derivation.
comptime PROBE_TOPOLOGY: Int = 0
# The counter of the THP policy's uncached sysfs and procfs probe.
comptime PROBE_THP: Int = 1
# How many counters the slot holds: one past the highest counter above.
comptime _PROBES: Int = PROBE_THP + 1


struct _ProbeCounts(Copyable, Movable):
    """The counters, indexed by `PROBE_TOPOLOGY` and `PROBE_THP`.

    Plain data (an `Array` of `Int`), so it is legal as `_Global`
    process-lifetime storage: no heap-owning field.
    """

    var counts: Array[Int, _PROBES]

    def __init__(out self):
        self.counts = Array[Int, _PROBES](fill=0)


def _init_probe_counts() -> OwnedPointer[_ProbeCounts]:
    var raw = unsafe_alloc[_ProbeCounts](1)
    # SAFETY: FFI carve-out — `raw` is fresh uninitialized storage handed
    # straight to the `_Global` OwnedPointer, which owns it for process
    # lifetime. Exactly one `init_pointee_move` into it, no aliasing.
    raw.unsafe_write(_ProbeCounts())
    return OwnedPointer[_ProbeCounts](unsafe_from_raw_pointer=raw)


comptime _PROBE_COUNTS = _Global[
    "komira_host_runtime_probe_counts",
    _init_probe_counts,
]


def _probe_count_add(probe: Int, delta: Int) -> Int:
    """Adds `delta` to the counter `probe` (`PROBE_TOPOLOGY` or `PROBE_THP`)
    and returns its new value: `delta` 0 reads it and stores nothing. 0 when
    the slot is unavailable, which is never worse than not counting (the
    counters are falsifiers, never gates)."""
    try:
        # SAFETY: FFI carve-out — `get_or_create_ptr` points at the
        # process-lifetime `_Global` slot, never freed; the pointer is used
        # only in this body, neither stored nor returned, and `probe` is one
        # of the `PROBE_*` constants, each below `_PROBES`.
        var gp = _PROBE_COUNTS.get_or_create_ptr()  # cov: unreachable _Global.get_or_create_ptr raises only when given on_error_msg, and this one is not
        if delta != 0:
            gp[][].counts[probe] += delta
        return gp[][].counts[probe]
    except:
        return 0  # cov: unreachable _Global.get_or_create_ptr raises only when given on_error_msg, and this one is not
