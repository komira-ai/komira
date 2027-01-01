# =============================================================================
# test_topology_sysfs.mojo — the decisions `cpu_topology` makes on what it
# reads from the kernel, asserted on values and scratch files so every arm runs
# on any host: the cpu-list parser at a character that ends a number, the NUMA
# node-id file, the node the NUMA restriction picks, the `sched_getaffinity`
# result, the frozen allowed set, and the frozen core count.
# =============================================================================
#
# The host a test runs on is one machine: a single NUMA node, a mask whose
# every set byte is full, a probe that works. So each decision is also a pure
# function of what it was handed (a path, a return value and a mask, a count),
# and the tests hand it the shapes a host does not have.
# =============================================================================

from std.sys import num_physical_cores
from std.sys.info import CompilationTarget
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal

from host_probe.cpu_topology import (
    _affinity_cpus,
    _allowed_or_live,
    _cores_or_live,
    _numa_chosen_node_id,
    _numa_node_ids_at,
    _parse_cpu_list,
    _probe_allowed_cpus_uncached,
)


def _list(*xs: Int) -> List[Int]:
    var out = List[Int]()
    for i in range(len(xs)):
        out.append(xs[i])
    return out^


def _same(got: List[Int], want: List[Int], what: String) raises:
    assert_equal(len(got), len(want), what + ": length")
    for i in range(len(want)):
        assert_equal(got[i], want[i], what + ": index " + String(i))


def _scratch(name: String) raises -> String:
    # A fresh directory of this call's own, so two runs never share a path.
    return mkdtemp(prefix="komira_host_") + String("/") + name


def _write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write_bytes(text.as_bytes())


def _mask(*xs: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(len(xs)):
        out.append(UInt8(xs[i]))
    return out^


# -----------------------------------------------------------------------------
# _parse_cpu_list: a character above '9' ends a number
# -----------------------------------------------------------------------------


def test_cpu_list_number_ends_at_a_character_above_nine() raises:
    # ';' (0x3B) and 'x' are above '9', so they end the number the way a
    # comma does, and are skipped as separators.
    _same(_parse_cpu_list("7;9"), _list(7, 9), "single, ';', single")
    _same(_parse_cpu_list("7x"), _list(7), "single, then a letter")
    _same(_parse_cpu_list("1-3;7"), _list(1, 2, 3, 7), "range, ';', single")
    _same(_parse_cpu_list("1-3x"), _list(1, 2, 3), "range, then a letter")


# -----------------------------------------------------------------------------
# _numa_node_ids_at: the online-node file
# -----------------------------------------------------------------------------


def test_numa_node_ids_of_a_missing_or_empty_file_are_none() raises:
    _same(_numa_node_ids_at(_scratch("absent")), List[Int](), "missing file")
    var empty = _scratch("empty")
    _write(empty, "")
    _same(_numa_node_ids_at(empty), List[Int](), "empty file")
    var blank = _scratch("blank")
    _write(blank, "\n")
    _same(_numa_node_ids_at(blank), List[Int](), "no id in the file")


def test_numa_node_ids_are_the_cpu_list_in_the_file() raises:
    var range_form = _scratch("range")
    _write(range_form, "0-1\n")
    var comma_form = _scratch("comma")
    _write(comma_form, "0,2\n")
    comptime if CompilationTarget.is_linux():
        _same(_numa_node_ids_at(range_form), _list(0, 1), "range form")
        _same(_numa_node_ids_at(comma_form), _list(0, 2), "comma form")
    else:
        _same(_numa_node_ids_at(range_form), List[Int](), "off Linux: none")


# -----------------------------------------------------------------------------
# _numa_chosen_node_id: the kernel id of the preferred node
# -----------------------------------------------------------------------------


def test_numa_chosen_node_is_the_kernel_id_of_the_ordinal() raises:
    # Ordinal 1 of the online ids {0, 2} is kernel node 2, not node 1.
    assert_equal(_numa_chosen_node_id(2, 1, _list(0, 2)), 2, "kernel id")
    assert_equal(_numa_chosen_node_id(2, 0, _list(0, 2)), 0, "first ordinal")
    assert_equal(_numa_chosen_node_id(3, 2, _list(0, 1, 5)), 5, "last ordinal")


def test_numa_chosen_node_is_none_unless_a_node_was_picked() raises:
    var ids = _list(0, 2)
    assert_equal(_numa_chosen_node_id(1, 0, ids), -1, "one node spanned")
    assert_equal(_numa_chosen_node_id(0, 0, ids), -1, "no node information")
    assert_equal(_numa_chosen_node_id(2, -1, ids), -1, "no preferred node")
    assert_equal(_numa_chosen_node_id(2, 2, ids), -1, "ordinal past the ids")
    assert_equal(_numa_chosen_node_id(2, 0, List[Int]()), -1, "no ids")


# -----------------------------------------------------------------------------
# _affinity_cpus: the result of sched_getaffinity
# -----------------------------------------------------------------------------


def test_affinity_failure_is_no_cpus_whatever_the_buffer_holds() raises:
    _same(_affinity_cpus(-1, _mask(255, 255)), List[Int](), "errno return")
    _same(_affinity_cpus(-22, _mask(1)), List[Int](), "EINVAL return")


def test_affinity_success_decodes_every_set_bit() raises:
    # byte 0 = 0b101 (cpus 0 and 2: bit 1 is clear), byte 1 empty, byte 2 =
    # 0b10000000 (cpu 23), byte 3 full (cpus 24 to 31).
    var want = _list(0, 2, 23, 24, 25, 26, 27, 28, 29, 30, 31)
    var mask = _mask(5, 0, 128, 255)
    _same(_affinity_cpus(0, mask), want, "glibc wrapper: 0")
    _same(_affinity_cpus(8, mask), want, "raw syscall: a byte count")


def test_affinity_success_with_an_empty_mask_is_no_cpus() raises:
    _same(_affinity_cpus(0, _mask(0, 0, 0)), List[Int](), "all clear")
    _same(_affinity_cpus(0, List[UInt8]()), List[Int](), "no bytes")


# -----------------------------------------------------------------------------
# _allowed_or_live: the frozen allowed set, else a live probe
# -----------------------------------------------------------------------------


def test_allowed_set_keeps_a_non_empty_snapshot() raises:
    _same(_allowed_or_live(_list(4, 9, 17)), _list(4, 9, 17), "snapshot kept")


def test_allowed_set_falls_back_to_a_live_probe_on_an_empty_snapshot() raises:
    # Nothing in this process pins a thread, so the live probe is stable
    # across the two calls.
    _same(
        _allowed_or_live(List[Int]()),
        _probe_allowed_cpus_uncached(),
        "empty snapshot: the live probe",
    )


# -----------------------------------------------------------------------------
# _cores_or_live: the frozen core count, else a live count
# -----------------------------------------------------------------------------


def test_core_count_keeps_a_positive_snapshot() raises:
    assert_equal(_cores_or_live(6), 6, "snapshot kept")
    assert_equal(_cores_or_live(1), 1, "one core is a count")


def test_core_count_falls_back_to_a_live_count_on_an_unread_snapshot() raises:
    var live = num_physical_cores()
    assert_equal(_cores_or_live(0), live, "0: the live count")
    assert_equal(_cores_or_live(-3), live, "negative: the live count")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
