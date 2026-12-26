# =============================================================================
# test_probe_edges.mojo — the memory-probe text parser and the THP report,
# asserted from literals.
# =============================================================================
#
# `_meminfo_available_bytes_in` is the pure half of the `MemAvailable` reader: it
# takes the text of `/proc/meminfo`, so each shape of that text (missing key,
# tabs, a number that ends the text, no digits) is asserted from a literal.
#
# `_thp_policy_report_of` is the pure half of the THP report: it takes one
# snapshot, so each branch of the line (process flag, compaction hazard, mode) is
# asserted for a snapshot built here, whatever this host's THP files say.
# =============================================================================

from std.testing import TestSuite, assert_equal

from host_probe.proc_probe import _meminfo_available_bytes_in
from host_probe.thp_policy import (
    THP_DEFRAG_DEFER,
    THP_DEFRAG_MADVISE,
    THP_DEFRAG_NEVER,
    THP_ENABLED_ALWAYS,
    THP_ENABLED_MADVISE,
    THP_PROCESS_AVAILABLE,
    THP_PROCESS_DISABLED,
    _ThpSnapshot,
    _thp_policy_report_of,
    parse_thp_process_enabled,
)


# -----------------------------------------------------------------------------
# proc_probe: MemAvailable out of the text of /proc/meminfo
# -----------------------------------------------------------------------------


def test_meminfo_without_the_key_reads_zero() raises:
    assert_equal(_meminfo_available_bytes_in(""), 0)
    assert_equal(_meminfo_available_bytes_in("MemTotal: 1 kB\n"), 0)
    assert_equal(
        _meminfo_available_bytes_in("MemFree: 5 kB\nBuffers: 9 kB\n"), 0
    )


def test_meminfo_scales_kibibytes_to_bytes() raises:
    assert_equal(
        _meminfo_available_bytes_in(
            "MemTotal:       16 kB\nMemAvailable:   2048 kB\nBuffers: 1 kB\n"
        ),
        2048 * 1024,
    )
    # Tabs separate the key from the number as well as spaces.
    assert_equal(
        _meminfo_available_bytes_in("MemAvailable:\t\t7 kB\n"), 7 * 1024
    )
    assert_equal(
        _meminfo_available_bytes_in("MemAvailable: \t 3 kB\n"), 3 * 1024
    )
    # No separator at all.
    assert_equal(
        _meminfo_available_bytes_in("MemAvailable:5 kB\n"), 5 * 1024
    )


def test_meminfo_number_may_end_the_text() raises:
    assert_equal(_meminfo_available_bytes_in("MemAvailable: 12"), 12 * 1024)


def test_meminfo_stops_at_the_first_byte_that_is_not_a_digit() raises:
    # ':' is the byte after '9' and '/' the byte before '0'.
    assert_equal(_meminfo_available_bytes_in("MemAvailable: 5:"), 5 * 1024)
    assert_equal(_meminfo_available_bytes_in("MemAvailable: 5/1"), 5 * 1024)
    assert_equal(_meminfo_available_bytes_in("MemAvailable: 42kB"), 42 * 1024)


def test_meminfo_with_no_usable_number_reads_zero() raises:
    # The key ends the text, only blanks follow it, a non-digit follows it, or
    # the number is zero: nothing is available to report.
    assert_equal(_meminfo_available_bytes_in("MemAvailable:"), 0)
    assert_equal(_meminfo_available_bytes_in("MemAvailable:   "), 0)
    assert_equal(_meminfo_available_bytes_in("MemAvailable: kB\n"), 0)
    assert_equal(_meminfo_available_bytes_in("MemAvailable: /\n"), 0)
    assert_equal(_meminfo_available_bytes_in("MemAvailable: 0 kB\n"), 0)


# -----------------------------------------------------------------------------
# thp_policy: THP_enabled followed by a byte that is not a digit
# -----------------------------------------------------------------------------


def test_process_enabled_with_a_non_digit_value_is_available() raises:
    # Present but unparseable is never read as disabled: 'x' and ':' sort
    # after '9', '/' sorts before '0'.
    assert_equal(
        parse_thp_process_enabled("THP_enabled:\tx\n"), THP_PROCESS_AVAILABLE
    )
    assert_equal(
        parse_thp_process_enabled("THP_enabled:\t:0\n"), THP_PROCESS_AVAILABLE
    )
    assert_equal(
        parse_thp_process_enabled("THP_enabled:\t/0\n"), THP_PROCESS_AVAILABLE
    )


# -----------------------------------------------------------------------------
# thp_policy: the report line of a snapshot
# -----------------------------------------------------------------------------


def test_report_of_a_madvise_host_without_a_compaction_hazard() raises:
    var s = _ThpSnapshot(
        THP_ENABLED_MADVISE, THP_DEFRAG_NEVER, THP_PROCESS_AVAILABLE
    )
    assert_equal(
        _thp_policy_report_of(s),
        "thp_policy: enabled=[madvise] defrag=[never] THP_enabled=1"
        " compaction_hazard=no -> auto=hugepage",
    )


def test_report_of_a_madvise_host_with_a_compaction_hazard() raises:
    var s = _ThpSnapshot(
        THP_ENABLED_MADVISE, THP_DEFRAG_MADVISE, THP_PROCESS_AVAILABLE
    )
    assert_equal(
        _thp_policy_report_of(s),
        "thp_policy: enabled=[madvise] defrag=[madvise] THP_enabled=1"
        " compaction_hazard=yes -> auto=hugepage",
    )


def test_report_of_a_process_with_thp_disabled_names_the_flag() raises:
    var s = _ThpSnapshot(
        THP_ENABLED_ALWAYS, THP_DEFRAG_DEFER, THP_PROCESS_DISABLED
    )
    assert_equal(
        _thp_policy_report_of(s),
        "thp_policy: enabled=[always] defrag=[defer]"
        " THP_enabled=0(PR_SET_THP_DISABLE) compaction_hazard=no -> auto=off",
    )


def test_report_of_the_fail_closed_snapshot() raises:
    assert_equal(
        _thp_policy_report_of(_ThpSnapshot.unknown()),
        "thp_policy: enabled=[unknown] defrag=[unknown] THP_enabled=1"
        " compaction_hazard=yes -> auto=off",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
