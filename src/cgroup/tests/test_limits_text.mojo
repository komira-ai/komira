# =============================================================================
# test_limits_text.mojo: cpu.max, the memory limits and single counts as text
# =============================================================================
#
# Pure, from literals: `parse_cpu_max` takes exactly `<quota> <period>` or
# `max <period>` (the shapes the kernel writes) and refuses every other,
# `format_cpu_max` writes what it reads back; `parse_limit` takes a number of
# bytes or `max`; `parse_count` takes one number and names the file it
# refuses, by exact text.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from cgroup import (
    CgroupError,
    CgroupErrorKind,
    CpuMax,
    format_cpu_max,
    format_limit,
    parse_count,
    parse_cpu_max,
    parse_limit,
)


def _cpu_max(text: String) -> String:
    """What `parse_cpu_max` gives for `text`, written as `None`,
    `max/<period>` or `<quota>/<period>`."""
    var got = parse_cpu_max(text)
    if not got:
        return "None"
    var quota = String("max")
    if got.value().quota_us:
        quota = String(got.value().quota_us.value())
    return quota + "/" + String(got.value().period_us)


def _limit(text: String) raises -> String:
    var got = parse_limit(text, "memory.max")
    if got:
        return String(got.value())
    return "max"


def _limit_error(text: String) -> CgroupError:
    try:
        _ = parse_limit(text, "/m/a/memory.max")
    except e:
        return e.copy()
    return CgroupError(CgroupErrorKind.READ, "", "no error was raised")


def _count_error(text: String) -> CgroupError:
    try:
        _ = parse_count(text, "/m/a/memory.peak")
    except e:
        return e.copy()
    return CgroupError(CgroupErrorKind.READ, "", "no error was raised")


def test_cpu_max_reads_the_shapes_the_kernel_writes() raises:
    assert_equal(_cpu_max("max 100000\n"), "max/100000")
    assert_equal(_cpu_max("150000 100000\n"), "150000/100000")
    assert_equal(_cpu_max("150000 100000"), "150000/100000", "no newline")
    assert_equal(_cpu_max("0 100000\n"), "0/100000", "a zero quota is a value")
    assert_equal(_cpu_max("300000   100000\n"), "300000/100000", "several spaces")
    assert_equal(_cpu_max("1\t100000\n"), "1/100000", "a tab")
    assert_equal(
        _cpu_max("18446744073709551615 1\n"),
        "18446744073709551615/1",
        "the largest quota",
    )


def test_cpu_max_refuses_every_other_shape() raises:
    assert_equal(_cpu_max(""), "None", "empty")
    assert_equal(_cpu_max("\n"), "None", "a blank line")
    assert_equal(_cpu_max("max"), "None", "no period")
    assert_equal(_cpu_max("100000\n"), "None", "a number alone")
    assert_equal(_cpu_max("x 100000\n"), "None", "not a number")
    assert_equal(_cpu_max("12abc 100000\n"), "None", "trailing letters")
    assert_equal(_cpu_max("100000 0\n"), "None", "a zero period")
    assert_equal(_cpu_max("100000 max\n"), "None", "a period of max")
    assert_equal(_cpu_max(" 100000 100000\n"), "None", "a leading space")
    assert_equal(_cpu_max("\t100000 100000\n"), "None", "a leading tab")
    assert_equal(_cpu_max("1 2 3\n"), "None", "three words")
    assert_equal(_cpu_max("1 100000\n\n"), "None", "a second newline")
    assert_equal(
        _cpu_max("18446744073709551616 100000\n"), "None", "a quota past UInt64"
    )
    assert_equal(_cpu_max("-1 100000\n"), "None", "a sign")


def test_cpu_max_writes_what_it_reads() raises:
    assert_equal(format_cpu_max(CpuMax(None, 100000)), "max 100000")
    assert_equal(format_cpu_max(CpuMax(UInt64(250000), 100000)), "250000 100000")
    var back = parse_cpu_max(format_cpu_max(CpuMax(UInt64(50000), 20000)))
    assert_true(Bool(back))
    assert_equal(back.value().quota_us.value(), 50000)
    assert_equal(back.value().period_us, 20000)


def test_memory_limits_are_bytes_or_max() raises:
    assert_equal(_limit("max\n"), "max")
    assert_equal(_limit("max"), "max")
    assert_equal(_limit("17179869184\n"), "17179869184")
    assert_equal(_limit("0\n"), "0")
    assert_equal(format_limit(None), "max")
    assert_equal(format_limit(UInt64(536870912)), "536870912")


def test_memory_limit_refuses_other_text_by_name() raises:
    var e = _limit_error("16G\n")
    assert_true(e.kind == CgroupErrorKind.PARSE, String(e))
    assert_equal(String(e), "parse /m/a/memory.max: not a number: '16G\n'")
    assert_true(_limit_error("").kind == CgroupErrorKind.PARSE)
    assert_true(_limit_error("max max\n").kind == CgroupErrorKind.PARSE)
    assert_true(_limit_error(" 5\n").kind == CgroupErrorKind.PARSE)


def test_count_is_one_number() raises:
    assert_equal(parse_count("4096\n", "memory.current"), 4096)
    assert_equal(parse_count("0", "memory.current"), 0)
    var e = _count_error("max\n")
    assert_true(e.kind == CgroupErrorKind.PARSE, String(e))
    assert_equal(String(e), "parse /m/a/memory.peak: not a number: 'max\n'")
    assert_true(_count_error("").kind == CgroupErrorKind.PARSE)
    assert_true(_count_error("1 2\n").kind == CgroupErrorKind.PARSE)
    assert_false(_count_error("7\n").kind == CgroupErrorKind.PARSE)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
