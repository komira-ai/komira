# =============================================================================
# test_engine_calls.mojo -- the engine-facing calls of `cpu_topology` that read
# this host (worker count, IO placement mode, NUMA spans and histogram, the
# driver pin, the NUMA confinement), the thread-affinity calls under them
# (`pin_current_thread_to`, `confine_current_thread_to`,
# `reset_current_thread_affinity_to_all`), and the text of the two `Writable`
# values (`CpuTopology`, `EnginePlacement`) with `EnginePlacement`'s equality.
# =============================================================================
#
# Two kinds of test share this file.
#
# The calls that only read the host are asserted against the documented
# composition of the pure derivations over `CpuTopology.detect()` and the NUMA
# files, so each answer is right on a one-node host and on a two-socket host.
#
# The calls that narrow the calling thread are asserted on the thread's LIVE
# mask (`_probe_allowed_cpus_uncached`, the uncached `sched_getaffinity` of the
# calling thread). Each such test reads the live mask first, narrows, reads it
# again, and puts the thread back with `confine_current_thread_to(original)`
# before it asserts anything, so a failed assertion leaves the thread as it
# found it and no test sees another's pin. Every CPU a test pins to is one the
# thread was already allowed.
# =============================================================================

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from host_probe.cpu_topology import (
    CpuTopology,
    IO_PLACEMENT_SIBLING,
    IO_PLACEMENT_UNSET,
    _at_least_one_worker,
    _confine_to_node_cpus,
    _numa_chosen_node_id,
    _numa_local_view,
    _numa_node_cpus_of_node,
    _probe_allowed_cpus_uncached,
    _read_numa_node_cpulists,
    _read_numa_node_ids,
    confine_current_thread_to,
    confine_thread_to_engine_numa_node,
    derive_driver_reservation,
    derive_io_placement,
    derive_numa_locality,
    derive_pools,
    engine_compute_cpus,
    engine_io_placement_mode,
    engine_numa_node_cpus,
    engine_numa_spanned_nodes,
    engine_pinned_worker_node_histogram,
    engine_worker_count,
    numa_nodes_spanned,
    numa_pin_node_histogram,
    numa_preferred_node,
    pin_current_thread_to,
    pin_driver_thread,
    reset_current_thread_affinity_to_all,
)
from host_probe.engine_placement import EnginePlacement


# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------


def _list(*xs: Int) -> List[Int]:
    var out = List[Int]()
    for i in range(len(xs)):
        out.append(xs[i])
    return out^


def _same(got: List[Int], want: List[Int], what: String) raises:
    assert_equal(len(got), len(want), what + ": length")
    for i in range(len(want)):
        assert_equal(got[i], want[i], what + ": index " + String(i))


def _sum(xs: List[Int]) -> Int:
    var total = 0
    for i in range(len(xs)):
        total += xs[i]
    return total


def _topology_text(t: CpuTopology) -> String:
    var out = String()
    t.write_to(out)
    return out^


def _placement_text(p: EnginePlacement) -> String:
    var out = String()
    p.write_to(out)
    return out^


def _live_mask() -> List[Int]:
    """The calling thread's own affinity mask right now, ascending."""
    return _probe_allowed_cpus_uncached()


def _restore(original: List[Int]) -> Bool:
    """Put the calling thread back on the mask it had."""
    return confine_current_thread_to(original)


def _placement_from_bits(bits: Int) -> EnginePlacement:
    """Bit 0 pin_workers, bit 1 io_lane, bit 2 numa_local, bit 3
    reserve_driver_cpu: all 16 policies, each exactly once."""
    return EnginePlacement(
        pin_workers=(bits & 1) != 0,
        io_lane=(bits & 2) != 0,
        numa_local=(bits & 4) != 0,
        reserve_driver_cpu=(bits & 8) != 0,
    )


def _node_cpulists() -> List[List[Int]]:
    return _read_numa_node_cpulists(_read_numa_node_ids())


def _oracle_topology(p: EnginePlacement) -> CpuTopology:
    """The documented composition of the three policies over the probe:
    NUMA restriction, then driver reservation, then IO placement."""
    var topo = CpuTopology.detect()
    if p.numa_local:
        topo = derive_numa_locality(topo^, _node_cpulists())
    if p.driver_reserved():
        topo = derive_driver_reservation(topo^)
    if p.io_lane:
        topo = derive_io_placement(topo^)
    return topo^


def _oracle_numa_cpus() -> List[Int]:
    """The allowed set of the NUMA restriction of the probe."""
    return derive_numa_locality(
        CpuTopology.detect(), _node_cpulists()
    ).allowed_cpus()


# -----------------------------------------------------------------------------
# EnginePlacement: equality and text
# -----------------------------------------------------------------------------


def test_placement_equality_holds_exactly_when_every_field_matches() raises:
    """Over all 16 x 16 pairs of policies, `==` is true iff the four flags
    agree, and `!=` is its negation, so a flag left out of the comparison (or
    compared to the wrong field) fails on the pair that differs only there."""
    for a in range(16):
        for b in range(16):
            var pa = _placement_from_bits(a)
            var pb = _placement_from_bits(b)
            assert_equal(
                pa == pb, a == b, "== of " + String(a) + ", " + String(b)
            )
            assert_equal(
                pa != pb, a != b, "!= of " + String(a) + ", " + String(b)
            )


def test_placement_text_names_every_flag() raises:
    assert_equal(
        _placement_text(EnginePlacement()),
        "EnginePlacement(pin_workers=False, io_lane=False, numa_local=False,"
        " reserve_driver_cpu=False)",
    )
    assert_equal(
        _placement_text(
            EnginePlacement(
                pin_workers=True,
                io_lane=False,
                numa_local=True,
                reserve_driver_cpu=False,
            )
        ),
        "EnginePlacement(pin_workers=True, io_lane=False, numa_local=True,"
        " reserve_driver_cpu=False)",
    )
    assert_equal(
        _placement_text(
            EnginePlacement(
                pin_workers=False,
                io_lane=True,
                numa_local=False,
                reserve_driver_cpu=True,
            )
        ),
        "EnginePlacement(pin_workers=False, io_lane=True, numa_local=False,"
        " reserve_driver_cpu=True)",
    )


# -----------------------------------------------------------------------------
# CpuTopology: text
# -----------------------------------------------------------------------------


def test_topology_text_counts_the_lanes_and_names_the_driver_and_mode() raises:
    assert_equal(
        _topology_text(CpuTopology(_list(0, 1, 2, 3), _list(0, 1), _list(2, 3))),
        "CpuTopology(physical_cores=2, allowed=4, io_lanes=2, driver_cpu=-1,"
        " io_mode=0)",
    )
    assert_equal(
        _topology_text(
            CpuTopology(
                _list(0, 1, 2, 3, 4),
                _list(0, 2),
                _list(1),
                3,
                IO_PLACEMENT_SIBLING,
            )
        ),
        "CpuTopology(physical_cores=2, allowed=5, io_lanes=1, driver_cpu=3,"
        " io_mode=2)",
    )
    assert_equal(
        _topology_text(CpuTopology(List[Int](), List[Int](), List[Int]())),
        "CpuTopology(physical_cores=0, allowed=0, io_lanes=0, driver_cpu=-1,"
        " io_mode=0)",
    )


def test_topology_text_of_a_derived_pool_counts_its_lanes() raises:
    """Two cores of two threads: two compute CPUs, two IO CPUs, no driver."""
    var allowed = _list(0, 1, 2, 3)
    var siblings = List[List[Int]]()
    siblings.append(_list(0, 1))
    siblings.append(_list(0, 1))
    siblings.append(_list(2, 3))
    siblings.append(_list(2, 3))
    assert_equal(
        _topology_text(derive_pools(allowed, siblings)),
        "CpuTopology(physical_cores=2, allowed=4, io_lanes=2, driver_cpu=-1,"
        " io_mode=0)",
    )


# -----------------------------------------------------------------------------
# Engine calls that read this host
# -----------------------------------------------------------------------------


def test_at_least_one_worker_floors_a_count_below_one() raises:
    assert_equal(_at_least_one_worker(0), 1, "zero")
    assert_equal(_at_least_one_worker(-5), 1, "negative")
    assert_equal(_at_least_one_worker(1), 1, "one")
    assert_equal(_at_least_one_worker(12), 12, "twelve")


def test_engine_worker_count_is_the_length_of_the_compute_lane() raises:
    """Under every one of the 16 policies the pool size is the compute lane the
    placement yields, and it is at least one."""
    for bits in range(16):
        var p = _placement_from_bits(bits)
        var n = engine_worker_count(p)
        assert_true(n >= 1, "at least one worker under policy " + String(bits))
        assert_equal(
            n,
            len(engine_compute_cpus(p)),
            "lane length under policy " + String(bits),
        )
        assert_equal(
            n,
            _oracle_topology(p).physical_core_count(),
            "documented composition under policy " + String(bits),
        )
    assert_equal(
        engine_worker_count(EnginePlacement()),
        len(CpuTopology.detect().compute_cpus()),
        "default: the probed physical cores",
    )


def test_engine_io_placement_mode_is_unset_without_the_io_lane() raises:
    """With `io_lane` off the policy does not run, whatever else is on; with it
    on the mode is the one the documented composition produces."""
    for bits in range(16):
        var p = _placement_from_bits(bits)
        var got = Int(engine_io_placement_mode(p))
        if p.io_lane:
            assert_equal(
                got,
                Int(_oracle_topology(p).io_placement_mode()),
                "mode under policy " + String(bits),
            )
            assert_true(
                got != Int(IO_PLACEMENT_UNSET),
                "a placed lane has a mode under policy " + String(bits),
            )
        else:
            assert_equal(
                got,
                Int(IO_PLACEMENT_UNSET),
                "no policy, no mode under policy " + String(bits),
            )


def test_engine_numa_spanned_nodes_counts_the_nodes_of_the_compute_lane() raises:
    var ids = _read_numa_node_ids()
    var want = numa_nodes_spanned(
        CpuTopology.detect().compute_cpus(), _node_cpulists()
    )
    var got = engine_numa_spanned_nodes()
    assert_equal(got, want, "the nodes of the probed compute lane")
    assert_true(got >= 0 and got <= len(ids), "within the online nodes")
    assert_equal(
        engine_numa_spanned_nodes(), got, "a second call answers the same"
    )


def test_engine_pinned_worker_node_histogram_matches_the_pure_histogram() raises:
    var lists = _node_cpulists()
    var compute = CpuTopology.detect().compute_cpus()
    var counts = _list(0, 1, 3, len(compute), len(compute) + 7)
    for i in range(len(counts)):
        var nw = counts[i]
        var got = engine_pinned_worker_node_histogram(nw)
        _same(
            got,
            numa_pin_node_histogram(compute, nw, lists),
            "histogram of " + String(nw) + " workers",
        )
        assert_equal(
            len(got), len(lists), "one bucket per online node, nw=" + String(nw)
        )
        assert_true(
            _sum(got) <= nw and _sum(got) <= len(compute),
            "no more pinned workers than workers or lane CPUs, nw="
            + String(nw),
        )
    var none = engine_pinned_worker_node_histogram(0)
    assert_equal(_sum(none), 0, "no workers, no pinned workers")


def test_engine_numa_node_cpus_is_empty_without_the_restriction() raises:
    assert_equal(
        len(engine_numa_node_cpus(EnginePlacement())),
        0,
        "numa_local off: no CPUs to confine to",
    )
    assert_equal(
        len(engine_numa_node_cpus(EnginePlacement(pin_workers=True))),
        0,
        "numa_local off with pins: still none",
    )


def test_engine_numa_node_cpus_with_the_restriction_is_the_chosen_nodes_set() raises:
    """With `numa_local` on the answer is the restricted allowed set when a node
    was chosen, and nothing when the host is one node or publishes none."""
    var p = EnginePlacement(numa_local=True)
    var got = engine_numa_node_cpus(p)
    var spanned = engine_numa_spanned_nodes()
    if spanned > 1:
        _same(got, _oracle_numa_cpus(), "the chosen node's allowed set")
        assert_true(len(got) > 0, "a chosen node has CPUs")
    else:
        assert_equal(len(got), 0, "one node or none: the no-op")


def test_numa_view_holds_what_the_snapshot_derived() raises:
    """The one read of the frozen NUMA slot hands back each field the
    snapshot derived from the probe and the node files: the nodes spanned, the
    kernel id of the preferred node, and the restricted topology, none swapped
    for another."""
    var detected = CpuTopology.detect()
    var ids = _read_numa_node_ids()
    var lists = _read_numa_node_cpulists(ids)
    var spanned = numa_nodes_spanned(detected.compute_cpus(), lists)
    var ordinal = numa_preferred_node(detected.compute_cpus(), lists)
    var view = _numa_local_view()
    assert_equal(view.spanned, spanned, "nodes spanned")
    assert_equal(view.node_id, _numa_chosen_node_id(spanned, ordinal, ids), "node id")
    var restricted = derive_numa_locality(detected^, lists)
    _same(view.topology.allowed_cpus(), restricted.allowed_cpus(), "allowed")
    _same(view.topology.compute_cpus(), restricted.compute_cpus(), "compute")
    _same(view.topology.io_cpus(), restricted.io_cpus(), "io")


def test_numa_node_cpus_of_a_chosen_node_is_the_restricted_allowed_set() raises:
    """A chosen node (any id >= 0) yields the restriction's allowed set; no
    chosen node (-1) yields nothing."""
    assert_equal(len(_numa_node_cpus_of_node(-1)), 0, "no node chosen")
    _same(
        _numa_node_cpus_of_node(0),
        _oracle_numa_cpus(),
        "a node chosen",
    )
    _same(
        _numa_node_cpus_of_node(7),
        _oracle_numa_cpus(),
        "the answer does not depend on which id was chosen",
    )


# -----------------------------------------------------------------------------
# Thread affinity: pin, confine, reset
# -----------------------------------------------------------------------------


def test_pin_to_a_cpu_outside_the_mask_range_is_refused() raises:
    """Negative ids and ids at or past 1024 return False and leave the thread's
    mask alone (the kernel is not asked)."""
    comptime if CompilationTarget.is_linux():
        var original = _live_mask()
        assert_true(len(original) > 0, "this thread has an allowed set")
        assert_false(pin_current_thread_to(-1), "below zero")
        assert_false(pin_current_thread_to(1024), "the first id past the mask")
        assert_false(pin_current_thread_to(1 << 30), "far past the mask")
        _same(_live_mask(), original, "the mask after the refused pins")
    else:
        assert_false(pin_current_thread_to(0), "no pinning off Linux")


def test_pin_to_an_allowed_cpu_narrows_the_live_mask_to_that_cpu() raises:
    comptime if CompilationTarget.is_linux():
        var original = _live_mask()
        assert_true(len(original) > 0, "this thread has an allowed set")
        var cpu = original[len(original) - 1]
        var pinned = pin_current_thread_to(cpu)
        var live = _live_mask()
        var restored = _restore(original)
        var after = _live_mask()
        assert_true(pinned, "the pin lands")
        _same(live, _list(cpu), "the live mask while pinned")
        assert_true(restored, "the thread is put back")
        _same(after, original, "the live mask once put back")
    else:
        assert_false(pin_current_thread_to(0), "no pinning off Linux")


def test_confine_to_the_whole_allowed_set_keeps_every_cpu() raises:
    """Every id of the set survives, including ids that share a mask byte."""
    comptime if CompilationTarget.is_linux():
        var original = _live_mask()
        assert_true(len(original) > 0, "this thread has an allowed set")
        var confined = confine_current_thread_to(original)
        var live = _live_mask()
        var restored = _restore(original)
        assert_true(confined, "the confinement lands")
        _same(live, original, "the live mask while confined to the whole set")
        assert_true(restored, "the thread is put back")
    else:
        assert_false(confine_current_thread_to(_list(0)), "off Linux")


def test_confine_to_the_first_two_allowed_cpus_keeps_both() raises:
    """Two ids confine the thread to exactly those two (one on a host that
    allows only one): a mask of several CPUs, not the last id written."""
    comptime if CompilationTarget.is_linux():
        var original = _live_mask()
        assert_true(len(original) > 0, "this thread has an allowed set")
        var want = List[Int]()
        for i in range(min(2, len(original))):
            want.append(original[i])
        var confined = confine_current_thread_to(want)
        var live = _live_mask()
        var restored = _restore(original)
        assert_true(confined, "the confinement lands")
        _same(live, want, "the live mask while confined to the pair")
        assert_true(restored, "the thread is put back")
    else:
        assert_false(confine_current_thread_to(_list(0, 1)), "off Linux")


def test_confine_drops_out_of_range_ids_and_repeats() raises:
    """Ids below zero or at or past 1024 are dropped, not an error; a repeated
    id is one bit."""
    comptime if CompilationTarget.is_linux():
        var original = _live_mask()
        assert_true(len(original) > 0, "this thread has an allowed set")
        var cpu = original[0]
        var ids = _list(-1, cpu, 1024, 70000, cpu, -300)
        var confined = confine_current_thread_to(ids)
        var live = _live_mask()
        var restored = _restore(original)
        assert_true(confined, "the one valid id is enough")
        _same(live, _list(cpu), "the live mask while confined")
        assert_true(restored, "the thread is put back")
    else:
        assert_false(confine_current_thread_to(_list(0, -1)), "off Linux")


def test_confine_refuses_a_mask_with_no_valid_id() raises:
    """An empty list, or one holding only out-of-range ids, is False and leaves
    the thread's mask as it was."""
    comptime if CompilationTarget.is_linux():
        var original = _live_mask()
        assert_true(len(original) > 0, "this thread has an allowed set")
        assert_false(confine_current_thread_to(List[Int]()), "empty list")
        assert_false(
            confine_current_thread_to(_list(-1, 1024, 5000)),
            "only out-of-range ids",
        )
        _same(_live_mask(), original, "the mask after the refused confinements")
    else:
        assert_false(confine_current_thread_to(List[Int]()), "off Linux")


def test_reset_hands_back_at_least_the_mask_the_thread_had() raises:
    """After a one-CPU pin, the reset leaves a mask holding every CPU the
    thread had before (the kernel clips the all-ones request to the cpuset)."""
    comptime if CompilationTarget.is_linux():
        var original = _live_mask()
        assert_true(len(original) > 0, "this thread has an allowed set")
        var pinned = pin_current_thread_to(original[0])
        var reset_ok = reset_current_thread_affinity_to_all()
        var after = _live_mask()
        var restored = _restore(original)
        assert_true(pinned, "the pin lands")
        assert_true(reset_ok, "the reset lands")
        assert_true(restored, "the thread is put back")
        assert_true(
            len(after) >= len(original),
            "the reset mask is no smaller than the original",
        )
        for i in range(len(original)):
            var held = False
            for j in range(len(after)):
                if after[j] == original[i]:
                    held = True
            assert_true(held, "cpu " + String(original[i]) + " is back")
    else:
        assert_false(reset_current_thread_affinity_to_all(), "off Linux")


# -----------------------------------------------------------------------------
# Thread affinity: the engine's driver pin and NUMA confinement
# -----------------------------------------------------------------------------


def test_pin_driver_thread_is_a_no_op_without_a_reservation() raises:
    """No `pin_workers`, or no `reserve_driver_cpu`: nothing is reserved, so the
    call is False and the thread's mask is untouched."""
    comptime if CompilationTarget.is_linux():
        var original = _live_mask()
        assert_true(len(original) > 0, "this thread has an allowed set")
        assert_false(pin_driver_thread(EnginePlacement()), "default placement")
        assert_false(
            pin_driver_thread(EnginePlacement(reserve_driver_cpu=True)),
            "a reservation without pinned workers reserves nothing",
        )
        assert_false(
            pin_driver_thread(EnginePlacement(pin_workers=True)),
            "pinned workers without a reservation",
        )
        _same(_live_mask(), original, "the mask after the no-op calls")
    else:
        assert_false(pin_driver_thread(EnginePlacement()), "off Linux")


def test_pin_driver_thread_pins_to_the_reserved_cpu_or_runs_unpinned() raises:
    """With a reservation the thread lands on exactly the CPU the reservation
    derives; on a host that derives none (-1) the call is False and the mask is
    untouched."""
    var p = EnginePlacement(pin_workers=True, reserve_driver_cpu=True)
    var want_cpu = derive_driver_reservation(CpuTopology.detect()).driver_cpu()
    comptime if CompilationTarget.is_linux():
        var original = _live_mask()
        assert_true(len(original) > 0, "this thread has an allowed set")
        var got = pin_driver_thread(p)
        var live = _live_mask()
        var restored = _restore(original)
        assert_true(restored, "the thread is put back")
        if want_cpu >= 0:
            assert_true(got, "the driver pin lands on cpu " + String(want_cpu))
            _same(live, _list(want_cpu), "the live mask while pinned")
        else:
            assert_false(got, "no driver CPU derivable: ran unpinned")
            _same(live, original, "the mask when nothing was reserved")
    else:
        assert_false(pin_driver_thread(p), "off Linux")


def test_confine_to_node_cpus_does_nothing_for_an_empty_list() raises:
    comptime if CompilationTarget.is_linux():
        var original = _live_mask()
        assert_true(len(original) > 0, "this thread has an allowed set")
        assert_false(_confine_to_node_cpus(List[Int]()), "no CPUs to confine to")
        _same(_live_mask(), original, "the mask after the no-op call")
    else:
        assert_false(_confine_to_node_cpus(List[Int]()), "off Linux")


def test_confine_to_node_cpus_narrows_the_live_mask_to_the_list() raises:
    comptime if CompilationTarget.is_linux():
        var original = _live_mask()
        assert_true(len(original) > 0, "this thread has an allowed set")
        var want = List[Int]()
        for i in range(min(2, len(original))):
            want.append(original[i])
        var confined = _confine_to_node_cpus(want)
        var live = _live_mask()
        var restored = _restore(original)
        assert_true(confined, "the confinement lands")
        _same(live, want, "the live mask while confined")
        assert_true(restored, "the thread is put back")
    else:
        assert_false(_confine_to_node_cpus(_list(0, 1)), "off Linux")


def test_confine_to_the_engine_numa_node_is_a_no_op_without_the_restriction() raises:
    comptime if CompilationTarget.is_linux():
        var original = _live_mask()
        assert_true(len(original) > 0, "this thread has an allowed set")
        assert_false(
            confine_thread_to_engine_numa_node(EnginePlacement()),
            "numa_local off",
        )
        assert_false(
            confine_thread_to_engine_numa_node(
                EnginePlacement(pin_workers=True, io_lane=True)
            ),
            "other policies, numa_local off",
        )
        _same(_live_mask(), original, "the mask after the no-op calls")
    else:
        assert_false(
            confine_thread_to_engine_numa_node(EnginePlacement()), "off Linux"
        )


def test_confine_to_the_engine_numa_node_narrows_to_the_nodes_cpus() raises:
    """With `numa_local` on, the thread is confined to the node's CPU set when
    the restriction chose a node, and left alone on a one-node host."""
    var p = EnginePlacement(numa_local=True)
    comptime if CompilationTarget.is_linux():
        var original = _live_mask()
        assert_true(len(original) > 0, "this thread has an allowed set")
        var node_cpus = engine_numa_node_cpus(p)
        var got = confine_thread_to_engine_numa_node(p)
        var live = _live_mask()
        var restored = _restore(original)
        assert_true(restored, "the thread is put back")
        if len(node_cpus) > 0:
            assert_true(got, "the confinement lands")
            _same(live, node_cpus, "the live mask while confined to the node")
        else:
            assert_false(got, "one node or none: ran unconfined")
            _same(live, original, "the mask on a one-node host")
    else:
        assert_false(confine_thread_to_engine_numa_node(p), "off Linux")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
