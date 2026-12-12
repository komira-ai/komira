# =============================================================================
# test_service_worker_count.mojo — the worker count of a runtime that shares
# its host: the logical CPUs the process may use, capped by the cgroup v2
# `cpu.max` quota rounded up, at least 1, and a configured count wins.
# =============================================================================
#
# The rule is asserted over the pure functions with literal inputs: an allowed
# logical-CPU count stands for an affinity mask, and `cpu.max` text stands for
# the cgroup file, so every case runs on every host. The probe itself is
# asserted for what holds on any host: at least 1, never above the allowed
# set, and unchanged by a thread that pins itself.
# =============================================================================

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from host_probe.cpu_max import cpu_max_quota_cores
from host_probe.cpu_topology import (
    _read_allowed_cpus,
    pin_current_thread_to,
    prime_cpu_topology,
    reset_current_thread_affinity_to_all,
)
from host_probe.service_workers import (
    _service_worker_count_from,
    derive_service_worker_count,
    service_worker_count,
)


# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------


def _count(
    logical_cpus: Int, cpu_max: String, worker_threads: Optional[Int] = None
) raises -> Int:
    """The derived count for `logical_cpus` allowed CPUs under a `cpu.max`
    file holding `cpu_max`; a refusal comes back as a plain `Error`."""
    try:
        return derive_service_worker_count(
            logical_cpus, cpu_max_quota_cores(cpu_max), worker_threads
        )
    except e:
        raise Error(String(e))


def _refusal(worker_threads: Int) -> String:
    """The message `derive_service_worker_count` refuses `worker_threads`
    with, or "accepted"."""
    try:
        _ = derive_service_worker_count(8, 0, worker_threads)
    except e:
        return String(e)
    return "accepted"


def _probe(worker_threads: Optional[Int] = None) raises -> Int:
    try:
        return service_worker_count(worker_threads)
    except e:
        raise Error(String(e))


# -----------------------------------------------------------------------------
# The rule, over literal masks and cpu.max values
# -----------------------------------------------------------------------------


def test_service_worker_count_logical_capped_by_quota() raises:
    """The count is the logical CPU count, capped by the rounded-up quota."""
    # No quota: every logical CPU of the mask, hyperthreads included.
    assert_equal(_count(8, "max 100000\n"), 8, "max is no cap")
    assert_equal(_count(28, "max 100000\n"), 28, "max is no cap, 28 CPUs")
    assert_equal(_count(8, ""), 8, "no cpu.max file is no cap")
    # A quota tighter than the mask caps it.
    assert_equal(_count(8, "200000 100000\n"), 2, "2 CPUs of quota")
    # A fractional quota rounds up, never down.
    assert_equal(_count(8, "150000 100000\n"), 2, "1.5 CPUs rounds up to 2")
    assert_equal(_count(8, "250001 100000\n"), 3, "2.00001 CPUs rounds up")
    assert_equal(_count(8, "50000 100000\n"), 1, "half a CPU rounds up to 1")
    assert_equal(_count(8, "1 100000\n"), 1, "a sliver of quota is 1")
    # A quota at or above the mask does not raise the count past the mask.
    assert_equal(_count(4, "400000 100000\n"), 4, "quota equal to the mask")
    assert_equal(_count(4, "800000 100000\n"), 4, "quota above the mask")


def test_service_worker_count_is_at_least_one() raises:
    """A probe that found no CPU still gives one worker."""
    assert_equal(_count(0, ""), 1, "an empty mask and no quota")
    assert_equal(_count(0, "200000 100000\n"), 1, "an empty mask and a quota")
    assert_equal(_count(1, "1 100000\n"), 1, "one CPU, a sliver of quota")


def test_service_worker_count_override_wins() raises:
    """A configured `worker_threads` is the count, whatever the host says."""
    assert_equal(_count(8, "max 100000\n", 3), 3, "below the mask")
    assert_equal(_count(8, "200000 100000\n", 12), 12, "above the quota")
    assert_equal(_count(0, "", 5), 5, "with an empty mask")
    assert_equal(_count(8, "max 100000\n", 1), 1, "one worker")


def test_service_worker_count_refuses_an_override_below_one() raises:
    """A configured count of 0 or less is refused by name, not raised to 1."""
    assert_equal(
        _refusal(0),
        "host_probe: worker_threads must be at least 1 (worker_threads=0)",
    )
    assert_equal(
        _refusal(-4),
        "host_probe: worker_threads must be at least 1 (worker_threads=-4)",
    )


def test_cpu_max_quota_cores_reads_cgroup_v2_text() raises:
    """`cpu.max` text to a core cap: ceil(quota / period); 0 is no cap."""
    assert_equal(cpu_max_quota_cores("max 100000\n"), 0, "max")
    assert_equal(cpu_max_quota_cores("max"), 0, "max with no period")
    assert_equal(cpu_max_quota_cores(""), 0, "an empty or missing file")
    assert_equal(cpu_max_quota_cores("\n"), 0, "a blank line")
    assert_equal(cpu_max_quota_cores("x 100000\n"), 0, "not a number")
    assert_equal(cpu_max_quota_cores("0 100000\n"), 0, "a zero quota")
    assert_equal(cpu_max_quota_cores("100000 0\n"), 0, "a zero period")
    assert_equal(cpu_max_quota_cores("100000\n"), 0, "no period")
    assert_equal(cpu_max_quota_cores("100000 100000\n"), 1, "one CPU")
    assert_equal(cpu_max_quota_cores("100000 100000"), 1, "no newline")
    assert_equal(cpu_max_quota_cores("150000 100000\n"), 2, "rounds up")
    assert_equal(cpu_max_quota_cores("1 100000\n"), 1, "a sliver")
    assert_equal(cpu_max_quota_cores("6400000 100000\n"), 64, "64 CPUs")
    assert_equal(cpu_max_quota_cores("20000 10000\n"), 2, "a short period")
    assert_equal(cpu_max_quota_cores("12abc 100000\n"), 0, "trailing letters")
    assert_equal(cpu_max_quota_cores(" 100000 100000\n"), 0, "a leading space")
    assert_equal(cpu_max_quota_cores("300000   100000\n"), 3, "several spaces")


def test_service_worker_count_falls_back_to_logical_cores_without_a_mask() raises:
    """The probe's composition: the mask's CPUs when it was read, the
    machine's logical cores when it was not (0, and off Linux), then the
    quota cap and the configured count as in the rule."""
    var none = Optional[Int](None)
    var got = List[Int]()
    try:
        got.append(_service_worker_count_from(6, 32, 0, none))
        got.append(_service_worker_count_from(0, 32, 0, none))
        got.append(_service_worker_count_from(0, 32, 4, none))
        got.append(_service_worker_count_from(6, 32, 4, 9))
        got.append(_service_worker_count_from(0, 0, 0, none))
    except e:
        raise Error(String(e))
    assert_equal(got[0], 6, "the mask's CPUs")
    assert_equal(got[1], 32, "no mask: the logical cores")
    assert_equal(got[2], 4, "no mask, capped by the quota")
    assert_equal(got[3], 9, "the configured count")
    assert_equal(got[4], 1, "nothing read: one worker")


# -----------------------------------------------------------------------------
# The probe on this host
# -----------------------------------------------------------------------------


def test_service_worker_count_on_this_host_is_within_the_allowed_set() raises:
    """At least 1, and never more than the allowed set (the quota only
    lowers it). Off Linux there is no mask, and the count is at least 1."""
    var n = _probe()
    assert_true(n >= 1, "at least one worker, got " + String(n))
    var allowed = prime_cpu_topology()
    if allowed > 0:
        assert_true(
            n <= allowed,
            "count " + String(n) + " above the allowed set " + String(allowed),
        )


def test_service_worker_count_override_wins_on_this_host() raises:
    assert_equal(_probe(3), 3)
    assert_equal(_probe(1), 1)


def test_service_worker_count_ignores_a_thread_pin() raises:
    """A thread that pins itself to one CPU does not shrink the count: the
    mask is the process's, taken once, not the calling thread's."""
    var before = _probe()
    comptime if CompilationTarget.is_linux():
        var allowed = _read_allowed_cpus()
        assert_true(len(allowed) > 0, "the allowed set on Linux")
        assert_true(pin_current_thread_to(allowed[0]), "pin to one CPU")
        var pinned = _probe()
        assert_true(reset_current_thread_affinity_to_all(), "unpin")
        assert_equal(pinned, before, "the count while pinned to one CPU")
    else:
        assert_equal(_probe(), before)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
