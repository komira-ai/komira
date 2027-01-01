# =============================================================================
# test_topology_paths.mojo — the decisions of `cpu_topology` that the real
# probe makes only on a host that fails or limits it, asserted from literals:
# the Linux derivation (empty affinity mask, unreadable sibling files, a cgroup
# CPU quota), the single-lane fallback, one core's compute/IO split, a NUMA
# restriction onto a node, and the lowest allowed sibling of a CPU.
# =============================================================================
#
# Each decision is a pure private function that the probe calls with what it
# read, so the host running the test decides nothing: no syscall, no sysfs, no
# cgroup file is read except where a test says it compares against the
# process-frozen fallback core count.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from host_probe.cpu_topology import (
    CpuTopology,
    IO_PLACEMENT_SIBLING,
    IO_PLACEMENT_UNSET,
    _allowed_cpu_view,
    _append_core_lanes,
    _derive_linux_topology,
    _lowest_allowed_sibling,
    _process_physical_core_count,
    _restrict_to_node,
    _single_lane,
    derive_pools,
)


# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------


def _list(*xs: Int) -> List[Int]:
    var out = List[Int]()
    for i in range(len(xs)):
        out.append(xs[i])
    return out^


def _range(lo: Int, hi: Int) -> List[Int]:
    var out = List[Int]()
    for v in range(lo, hi + 1):
        out.append(v)
    return out^


def _same(got: List[Int], want: List[Int], what: String) raises:
    assert_equal(len(got), len(want), what + ": length")
    for i in range(len(want)):
        assert_equal(got[i], want[i], what + ": index " + String(i))


def _same_topology(got: CpuTopology, want: CpuTopology, what: String) raises:
    _same(got.allowed_cpus(), want.allowed_cpus(), what + " allowed")
    _same(got.compute_cpus(), want.compute_cpus(), what + " compute")
    _same(got.io_cpus(), want.io_cpus(), what + " io")
    assert_equal(got.driver_cpu(), want.driver_cpu(), what + " driver")
    assert_equal(
        Int(got.io_placement_mode()),
        Int(want.io_placement_mode()),
        what + " mode",
    )


def _pairs(n_cpus: Int) -> List[List[Int]]:
    """The sibling lists a 2-way-SMT host with adjacent pairs reads for cpus
    0..n_cpus-1: cpu 2k and 2k+1 list each other."""
    var out = List[List[Int]]()
    for c in range(n_cpus):
        var lo = (c // 2) * 2
        out.append(_list(lo, lo + 1))
    return out^


def _two_node_machine() -> CpuTopology:
    """Eight logical CPUs, four physical cores (compute 0,2,4,6; io 1,3,5,7),
    driver CPU 6, IO placement SIBLING."""
    return CpuTopology(
        _range(0, 7),
        _list(0, 2, 4, 6),
        _list(1, 3, 5, 7),
        6,
        IO_PLACEMENT_SIBLING,
    )


def _two_nodes() -> List[List[Int]]:
    var nodes = List[List[Int]]()
    nodes.append(_range(0, 3))
    nodes.append(_range(4, 7))
    return nodes^


# -----------------------------------------------------------------------------
# _derive_linux_topology: what the Linux probe builds from what it read
# -----------------------------------------------------------------------------


def test_linux_empty_affinity_mask_is_the_fallback() raises:
    """A failed or empty `sched_getaffinity` yields the single-lane fallback,
    whatever sibling lists and quota were read."""
    var got = _derive_linux_topology(List[Int](), List[List[Int]](), 3)
    _same_topology(got, CpuTopology._fallback(), "empty mask")
    assert_equal(len(got.io_cpus()), 0)
    assert_equal(got.io_placement_mode(), IO_PLACEMENT_UNSET)
    # A quota of one CPU is not applied to the fallback either.
    var n = _frozen_cores_at_least_one()
    var one = _derive_linux_topology(List[Int](), _pairs(8), 1)
    _same(one.compute_cpus(), _range(0, n - 1), "empty mask, quota 1")


def test_linux_readable_siblings_split_compute_and_io() raises:
    """Every sibling file readable: one compute CPU per core, its sibling as
    the IO lane, and no quota (0) leaves the cpuset-derived count alone."""
    var got = _derive_linux_topology(_range(0, 7), _pairs(8), 0)
    _same(got.allowed_cpus(), _range(0, 7), "allowed")
    _same(got.compute_cpus(), _list(0, 2, 4, 6), "compute")
    _same(got.io_cpus(), _list(1, 3, 5, 7), "io")


def test_linux_unreadable_sibling_file_is_a_lone_core() raises:
    """A CPU whose sibling file read as empty is its own core with no IO
    sibling; the readable pair beside it keeps its split."""
    var sibs = _pairs(2)
    sibs.append(List[Int]())
    sibs.append(List[Int]())
    var got = _derive_linux_topology(_range(0, 3), sibs, 0)
    _same(got.allowed_cpus(), _range(0, 3), "allowed")
    _same(got.compute_cpus(), _list(0, 2, 3), "compute")
    _same(got.io_cpus(), _list(1), "io")


def test_linux_every_sibling_file_unreadable_makes_every_cpu_a_core() raises:
    """A hardened host with no readable sysfs: each allowed CPU computes, none
    is an IO lane."""
    var sibs = List[List[Int]]()
    for _ in range(4):
        sibs.append(List[Int]())
    var got = _derive_linux_topology(_range(0, 3), sibs, 0)
    _same(got.compute_cpus(), _range(0, 3), "compute")
    assert_equal(len(got.io_cpus()), 0, "io lane")


def test_linux_tighter_quota_caps_compute_and_io_together() raises:
    """A CPU quota below the core count keeps the first `quota` cores and
    their IO siblings; the allowed set is untouched."""
    var got = _derive_linux_topology(_range(0, 7), _pairs(8), 2)
    _same(got.allowed_cpus(), _range(0, 7), "allowed")
    _same(got.compute_cpus(), _list(0, 2), "compute")
    _same(got.io_cpus(), _list(1, 3), "io")
    assert_equal(got.physical_core_count(), 2)


def test_linux_quota_that_does_not_bind_changes_nothing() raises:
    """A quota equal to, above, zero or below zero leaves all four cores."""
    var quotas = _list(4, 9, 0, -1)
    for i in range(len(quotas)):
        var got = _derive_linux_topology(_range(0, 7), _pairs(8), quotas[i])
        var what = "quota " + String(quotas[i])
        _same(got.compute_cpus(), _list(0, 2, 4, 6), what + " compute")
        _same(got.io_cpus(), _list(1, 3, 5, 7), what + " io")


def test_linux_derivation_matches_derive_pools_without_a_quota() raises:
    """With no quota the Linux derivation is exactly `derive_pools`."""
    var allowed = _list(2, 3, 4, 5)
    var sibs = List[List[Int]]()
    sibs.append(_list(2, 3))
    sibs.append(_list(2, 3))
    sibs.append(_list(4, 5))
    sibs.append(_list(4, 5))
    var want = derive_pools(allowed, sibs)
    _same_topology(_derive_linux_topology(allowed, sibs, 0), want, "no quota")


# -----------------------------------------------------------------------------
# _single_lane: the fallback's shape for a given core count
# -----------------------------------------------------------------------------


def test_single_lane_is_every_core_as_compute() raises:
    var got = _single_lane(3)
    _same(got.allowed_cpus(), _range(0, 2), "allowed")
    _same(got.compute_cpus(), _range(0, 2), "compute")
    assert_equal(len(got.io_cpus()), 0, "io lane")
    assert_equal(got.driver_cpu(), -1)
    assert_equal(got.io_placement_mode(), IO_PLACEMENT_UNSET)


def test_single_lane_never_has_fewer_than_one_core() raises:
    """A core count of zero or less (a platform that could not say) is one
    core, never an empty compute lane."""
    var counts = _list(0, -1, -8)
    for i in range(len(counts)):
        var got = _single_lane(counts[i])
        var what = "count " + String(counts[i])
        _same(got.allowed_cpus(), _list(0), what + " allowed")
        _same(got.compute_cpus(), _list(0), what + " compute")
        assert_equal(len(got.io_cpus()), 0, what + " io")


def _frozen_cores_at_least_one() -> Int:
    """The core count the fallback is built from: the snapshot's, sampled
    with the allowed set, when it is positive, and never below 1."""
    var n = _process_physical_core_count()
    var frozen = _allowed_cpu_view().fallback_cores
    if frozen > 0:
        n = frozen
    if n < 1:
        n = 1
    return n


def test_fallback_uses_the_process_frozen_core_count() raises:
    var frozen = _allowed_cpu_view().fallback_cores
    if frozen > 0:
        assert_equal(_process_physical_core_count(), frozen, "the snapshot's count")
    var n = _frozen_cores_at_least_one()
    var got = CpuTopology._fallback()
    _same(got.allowed_cpus(), _range(0, n - 1), "fallback allowed")
    _same(got.compute_cpus(), _range(0, n - 1), "fallback compute")
    assert_equal(len(got.io_cpus()), 0, "fallback io")
    assert_equal(got.driver_cpu(), -1, "fallback driver")


# -----------------------------------------------------------------------------
# _append_core_lanes: one core's members into the compute and IO lanes
# -----------------------------------------------------------------------------


def test_core_lanes_lowest_member_computes_next_is_io() raises:
    var compute = _list(100)
    var io = _list(200)
    _append_core_lanes(_list(9, 5, 9), compute, io)
    _same(compute, _list(100, 5), "compute")
    _same(io, _list(200, 9), "io")


def test_core_lanes_single_member_has_no_io_lane() raises:
    var compute = List[Int]()
    var io = List[Int]()
    _append_core_lanes(_list(7), compute, io)
    _same(compute, _list(7), "compute")
    _same(io, List[Int](), "io")


def test_core_lanes_extra_siblings_are_dropped() raises:
    var compute = List[Int]()
    var io = List[Int]()
    _append_core_lanes(_list(3, 1, 2), compute, io)
    _same(compute, _list(1), "compute")
    _same(io, _list(2), "io")


def test_core_lanes_no_member_adds_nothing() raises:
    var compute = _list(4)
    var io = _list(5)
    _append_core_lanes(List[Int](), compute, io)
    _same(compute, _list(4), "compute")
    _same(io, _list(5), "io")


# -----------------------------------------------------------------------------
# _lowest_allowed_sibling: a sibling that is not allowed never names the core
# -----------------------------------------------------------------------------


def test_lowest_allowed_sibling_ignores_a_lower_sibling_not_allowed() raises:
    assert_equal(
        _lowest_allowed_sibling(5, _list(3, 5), _list(5, 7)),
        5,
        "cpu 3 is lower but not allowed",
    )


def test_lowest_allowed_sibling_takes_a_lower_allowed_sibling() raises:
    assert_equal(
        _lowest_allowed_sibling(5, _list(3, 5), _list(3, 5, 7)),
        3,
        "cpu 3 is lower and allowed",
    )


def test_lowest_allowed_sibling_ignores_a_higher_sibling() raises:
    assert_equal(
        _lowest_allowed_sibling(5, _list(7, 5), _list(5, 7)),
        5,
        "cpu 7 is higher",
    )


def test_pools_group_a_core_whose_lowest_sibling_is_not_allowed() raises:
    """A cpuset that holds cpus 4 and 5 of the core {3,4,5}: they are one core,
    named by 4, the lowest sibling that is allowed."""
    var siblings = List[List[Int]]()
    siblings.append(_list(3, 4, 5))
    siblings.append(_list(3, 4, 5))
    var got = derive_pools(_list(4, 5), siblings)
    _same(got.compute_cpus(), _list(4), "compute")
    _same(got.io_cpus(), _list(5), "io")


# -----------------------------------------------------------------------------
# _restrict_to_node: the restriction onto one chosen node
# -----------------------------------------------------------------------------


def test_restrict_to_second_node_filters_every_lane_in_order() raises:
    var got = _restrict_to_node(_two_node_machine(), _two_nodes(), 1)
    _same(got.allowed_cpus(), _range(4, 7), "allowed")
    _same(got.compute_cpus(), _list(4, 6), "compute")
    _same(got.io_cpus(), _list(5, 7), "io")
    assert_equal(got.driver_cpu(), 6, "driver on the node is kept")
    assert_equal(got.io_placement_mode(), IO_PLACEMENT_SIBLING)


def test_restrict_to_first_node_drops_a_driver_on_the_other() raises:
    var got = _restrict_to_node(_two_node_machine(), _two_nodes(), 0)
    _same(got.allowed_cpus(), _range(0, 3), "allowed")
    _same(got.compute_cpus(), _list(0, 2), "compute")
    _same(got.io_cpus(), _list(1, 3), "io")
    assert_equal(got.driver_cpu(), -1, "driver off the node is dropped")


def test_restrict_to_a_negative_node_is_the_identity() raises:
    var base = _two_node_machine()
    _same_topology(
        _restrict_to_node(base.copy(), _two_nodes(), -1), base, "node -1"
    )


def test_restrict_to_a_node_past_the_last_is_the_identity() raises:
    var base = _two_node_machine()
    _same_topology(
        _restrict_to_node(base.copy(), _two_nodes(), 2), base, "node 2 of 2"
    )


def test_restrict_to_a_node_with_no_compute_cpu_is_the_identity() raises:
    """A node that holds none of the compute lane would leave zero workers, so
    the topology comes back whole."""
    var nodes = _two_nodes()
    nodes.append(_list(100, 101))
    var base = _two_node_machine()
    _same_topology(_restrict_to_node(base.copy(), nodes, 2), base, "empty node")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
