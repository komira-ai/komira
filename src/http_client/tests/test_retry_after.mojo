# =============================================================================
# test_retry_after.mojo — Retry-After in whole seconds
# =============================================================================
#
# `parse_retry_after_seconds` and `retry_after_seconds` (retry_after.mojo)
# read the seconds form of Retry-After, as the jobscheduler client reads it:
# the value trimmed and read as an unsigned 64-bit decimal number. The date
# form and every value that is not whole seconds read as absent.
#
# The cases:
#   * whole seconds, surrounded by spaces and tabs, and with a leading `+`;
#   * the largest value, 2^64 - 1, and one past it, which reads as absent;
#   * absent: the date form, a negative and a fractional number, a sign
#     alone, an empty and a blank value, a sign after spaces followed by a
#     space, digits around a letter;
#   * from a header map: the first Retry-After header, matched in any case;
#     none when the response has none.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from http_client.header_map import HeaderMap
from http_client.retry_after import (
    parse_retry_after_seconds,
    retry_after_seconds,
)


def _seconds(value: String) raises -> UInt64:
    var got = parse_retry_after_seconds(value)
    assert_true(Bool(got), "expected seconds in '" + value + "'")
    return got.value()


def _absent(value: String) raises:
    assert_false(
        Bool(parse_retry_after_seconds(value)),
        "expected no seconds in '" + value + "'",
    )


def test_whole_seconds_are_read() raises:
    assert_equal(_seconds("0"), UInt64(0))
    assert_equal(_seconds("120"), UInt64(120))
    assert_equal(_seconds("007"), UInt64(7))


def test_spaces_and_tabs_around_the_value_are_trimmed() raises:
    assert_equal(_seconds(" 5"), UInt64(5))
    assert_equal(_seconds("\t5"), UInt64(5))
    assert_equal(_seconds("5 "), UInt64(5))
    assert_equal(_seconds("5\t"), UInt64(5))
    assert_equal(_seconds(" \t 30 \t "), UInt64(30))


def test_a_leading_plus_is_read_as_the_number() raises:
    assert_equal(_seconds("+5"), UInt64(5))
    assert_equal(_seconds(" +60"), UInt64(60))


def test_the_largest_value_is_read_and_one_past_it_is_absent() raises:
    assert_equal(
        _seconds("18446744073709551615"), UInt64(0xFFFF_FFFF_FFFF_FFFF)
    )
    _absent("18446744073709551616")
    _absent("99999999999999999999")


def test_what_is_not_whole_seconds_is_absent() raises:
    _absent("Wed, 21 Oct 2026 07:28:00 GMT")
    _absent("-1")
    _absent("1.5")
    _absent("+")
    _absent("")
    _absent("   ")
    _absent(" + 5")
    _absent("1a2")
    _absent("1/2")
    _absent("++5")


def test_the_first_header_is_read_in_any_case() raises:
    var headers = HeaderMap()
    headers.append("Retry-After", "17")
    headers.append("retry-after", "99")
    var got = retry_after_seconds(headers)
    assert_true(Bool(got))
    assert_equal(got.value(), UInt64(17))


def test_a_header_that_is_not_seconds_reads_as_absent() raises:
    var headers = HeaderMap()
    headers.append("RETRY-AFTER", "Fri, 01 Jan 2027 00:00:00 GMT")
    assert_false(Bool(retry_after_seconds(headers)))


def test_no_header_reads_as_absent() raises:
    var headers = HeaderMap()
    headers.append("content-length", "0")
    assert_false(Bool(retry_after_seconds(headers)))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
