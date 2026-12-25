# =============================================================================
# test_memory_events.mojo: the counters of memory.events
# =============================================================================
#
# Fixtures in the kernel's own text: a 6.8 kernel's file (with
# `oom_group_kill`), a 5.15 kernel's (without it), and a file with a key no
# kernel writes yet. Every counter lands in its own field. A missing required
# counter, or one that is not a number, is refused by name, by exact text.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from cgroup import CgroupError, CgroupErrorKind, parse_memory_events

# memory.events of a lease that reached its cap and was killed whole, as a
# 6.8 kernel writes it.
comptime KERNEL_6_8 = "low 0\nhigh 0\nmax 1771\noom 3\noom_kill 5\noom_group_kill 1\n"
# The same file on a 5.15 kernel, which has no oom_group_kill line.
comptime KERNEL_5_15 = "low 2\nhigh 7\nmax 0\noom 0\noom_kill 0\n"


def _error(text: String) -> CgroupError:
    try:
        _ = parse_memory_events(text, "/m/a/memory.events")
    except e:
        return e.copy()
    return CgroupError(CgroupErrorKind.READ, "", "no error was raised")


def test_a_6_8_kernel_file_parses_every_counter() raises:
    var e = parse_memory_events(KERNEL_6_8, "memory.events")
    assert_equal(e.low, UInt64(0))
    assert_equal(e.high, UInt64(0))
    assert_equal(e.max, UInt64(1771))
    assert_equal(e.oom, UInt64(3))
    assert_equal(e.oom_kill, UInt64(5))
    assert_true(Bool(e.oom_group_kill))
    assert_equal(e.oom_group_kill.value(), UInt64(1))


def test_a_5_15_kernel_file_has_no_group_kill() raises:
    var e = parse_memory_events(KERNEL_5_15, "memory.events")
    assert_equal(e.low, UInt64(2))
    assert_equal(e.high, UInt64(7))
    assert_equal(e.max, UInt64(0))
    assert_equal(e.oom, UInt64(0))
    assert_equal(e.oom_kill, UInt64(0))
    assert_false(Bool(e.oom_group_kill), "absent is not zero")


def test_unknown_keys_order_and_layout_do_not_matter() raises:
    # A key a later kernel may add, the lines in another order, a tab, no
    # final newline, a blank line and a line of three words.
    var text = (
        "oom_kill 9\nsock_throttled 4\nmax\t2\n\nlow 1\nhigh 3 x\nhigh 3\noom 8"
    )
    var e = parse_memory_events(text, "memory.events")
    assert_equal(e.low, UInt64(1))
    assert_equal(e.high, UInt64(3))
    assert_equal(e.max, UInt64(2))
    assert_equal(e.oom, UInt64(8))
    assert_equal(e.oom_kill, UInt64(9))
    # A key twice: the first line counts.
    var twice = parse_memory_events(KERNEL_5_15 + "max 99\n", "memory.events")
    assert_equal(twice.max, UInt64(0))
    # The largest count a UInt64 holds.
    var big = parse_memory_events(
        "low 0\nhigh 0\nmax 18446744073709551615\noom 0\noom_kill 0\n",
        "memory.events",
    )
    assert_equal(big.max, UInt64.MAX)


def test_a_missing_counter_is_refused_by_name() raises:
    var e = _error("low 0\nhigh 0\nmax 1\noom 0\n")
    assert_true(e.kind == CgroupErrorKind.PARSE, String(e))
    assert_equal(String(e), "parse /m/a/memory.events: no oom_kill count")
    assert_equal(String(_error("")), "parse /m/a/memory.events: no low count")
    assert_equal(
        String(_error("low 0\nmax 1\noom 0\noom_kill 0\n")),
        "parse /m/a/memory.events: no high count",
    )
    assert_equal(
        String(_error("low 0\nhigh 0\noom 0\noom_kill 0\n")),
        "parse /m/a/memory.events: no max count",
    )
    assert_equal(
        String(_error("low 0\nhigh 0\nmax 0\noom_kill 0\n")),
        "parse /m/a/memory.events: no oom count",
    )


def test_a_counter_that_is_no_number_is_refused_by_name() raises:
    assert_equal(
        String(_error("low 0\nhigh 0\nmax -1\noom 0\noom_kill 0\n")),
        "parse /m/a/memory.events: max is not a number: '-1'",
    )
    assert_equal(
        String(_error("low 0\nhigh 0\nmax 18446744073709551616\noom 0\noom_kill 0\n")),
        "parse /m/a/memory.events: max is not a number: '18446744073709551616'",
    )
    assert_equal(
        String(_error(KERNEL_5_15 + "oom_group_kill x\n")),
        "parse /m/a/memory.events: oom_group_kill is not a number: 'x'",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
