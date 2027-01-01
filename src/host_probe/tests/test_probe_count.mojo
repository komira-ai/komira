# =============================================================================
# test_probe_count.mojo — the process's probe counters in their one slot.
# =============================================================================
#
# `topology_probe_count()` and `thp_probe_count()` share one `_Global` slot
# (`_probe_count._probe_count_add`). This binary runs no probe, so both
# counters start where nothing else in this process has moved them, and the
# tests assert that a read stores nothing, that a bump returns the new value,
# and that each counter moves alone.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from host_probe._probe_count import PROBE_THP, PROBE_TOPOLOGY, _probe_count_add
from host_probe.cpu_topology import topology_probe_count
from host_probe.thp_policy import thp_probe_count


def test_the_two_counters_are_two_slots() raises:
    assert_true(PROBE_TOPOLOGY != PROBE_THP)


def test_a_read_stores_nothing() raises:
    var topology = _probe_count_add(PROBE_TOPOLOGY, 0)
    var thp = _probe_count_add(PROBE_THP, 0)
    assert_equal(_probe_count_add(PROBE_TOPOLOGY, 0), topology)
    assert_equal(_probe_count_add(PROBE_THP, 0), thp)
    assert_equal(topology_probe_count(), topology)
    assert_equal(thp_probe_count(), thp)


def test_a_bump_moves_its_counter_alone() raises:
    var topology = topology_probe_count()
    var thp = thp_probe_count()
    assert_equal(_probe_count_add(PROBE_TOPOLOGY, 1), topology + 1)
    assert_equal(topology_probe_count(), topology + 1)
    assert_equal(thp_probe_count(), thp, "the THP counter did not move")
    assert_equal(_probe_count_add(PROBE_THP, 1), thp + 1)
    assert_equal(thp_probe_count(), thp + 1)
    assert_equal(topology_probe_count(), topology + 1, "the topology counter did not move")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
