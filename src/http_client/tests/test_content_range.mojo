# =============================================================================
# src/http_client/tests/test_content_range.mojo — a 206's Content-Range
# =============================================================================
#
# parse_content_range reads `bytes first-last/total` (or `/*`) and refuses
# every other form with a message that names what is wrong; check_partial
# holds the parsed answer against the closed range the request asked for and
# the body that came with it. Each refusal is compared to its full message.

from std.testing import assert_equal

from http_client import ContentRange, check_partial, parse_content_range


def _refusal(value: String) raises -> String:
    """The message parse_content_range refuses `value` with."""
    try:
        _ = parse_content_range(value)
    except e:
        return String(e)
    return String("accepted: ") + value


def _partial_refusal(
    first: Int64, last: Int64, answer: String, body_len: Int
) raises -> String:
    """The message check_partial refuses the answer with."""
    try:
        check_partial(first, last, parse_content_range(answer), body_len)
    except e:
        return String(e)
    return String("accepted: ") + answer


def _assert_range(cr: ContentRange, first: Int64, last: Int64, total: Int64) raises:
    assert_equal(cr.first, first)
    assert_equal(cr.last, last)
    assert_equal(cr.total, total)


def test_content_range_forms() raises:
    # A range, as a 206 for `bytes=10-13` answers it.
    _assert_range(parse_content_range("bytes 10-13/100"), 10, 13, 100)
    # A suffix: the answer to `bytes=-8` on a 100-byte file names the
    # file's last eight bytes and its length.
    _assert_range(parse_content_range("bytes 92-99/100"), 92, 99, 100)
    # An unknown total, `*`, is -1.
    _assert_range(parse_content_range("bytes 0-0/*"), 0, 0, -1)
    _assert_range(parse_content_range("bytes 5-9/*"), 5, 9, -1)
    # The boundaries: the last byte of the file, one byte, and the widest
    # count (18 digits).
    _assert_range(parse_content_range("bytes 0-9/10"), 0, 9, 10)
    _assert_range(parse_content_range("bytes 7-7/8"), 7, 7, 8)
    _assert_range(
        parse_content_range("bytes 0-0/999999999999999999"),
        0,
        0,
        999999999999999999,
    )
    # Surrounding white space, and white space after the unit, are read past.
    _assert_range(parse_content_range("  bytes 10-13/100 "), 10, 13, 100)
    _assert_range(parse_content_range("bytes  10-13/100"), 10, 13, 100)

    # Each malformed form is refused, and the message names what is wrong.
    assert_equal(_refusal(""), "Content-Range '' is not a bytes range")
    assert_equal(_refusal("items 0-1/2"), "Content-Range 'items 0-1/2' is not a bytes range")
    assert_equal(_refusal("bytes=0-1/2"), "Content-Range 'bytes=0-1/2' is not a bytes range")
    assert_equal(_refusal("bytes 0-1"), "Content-Range 'bytes 0-1' has no '/length'")
    assert_equal(_refusal("bytes */100"), "Content-Range 'bytes */100' has no 'first-last'")
    assert_equal(_refusal("bytes 5/10"), "Content-Range 'bytes 5/10' has no 'first-last'")
    assert_equal(
        _refusal("bytes -4/10"),
        "Content-Range 'bytes -4/10': the first byte is not a byte count",
    )
    assert_equal(
        _refusal("bytes a-4/10"),
        "Content-Range 'bytes a-4/10': the first byte is not a byte count",
    )
    assert_equal(
        _refusal("bytes 0-/10"),
        "Content-Range 'bytes 0-/10': the last byte is not a byte count",
    )
    assert_equal(
        _refusal("bytes 1-2-3/10"),
        "Content-Range 'bytes 1-2-3/10': the last byte is not a byte count",
    )
    assert_equal(
        _refusal("bytes 0-1/"),
        "Content-Range 'bytes 0-1/': the length is not a byte count",
    )
    assert_equal(
        _refusal("bytes 0-1/1O"),
        "Content-Range 'bytes 0-1/1O': the length is not a byte count",
    )
    assert_equal(
        _refusal("bytes 0-1/1234567890123456789"),
        "Content-Range 'bytes 0-1/1234567890123456789': the length is not a byte count",
    )
    assert_equal(_refusal("bytes 5-4/10"), "Content-Range 'bytes 5-4/10' ends before it starts")
    assert_equal(_refusal("bytes 0-10/10"), "Content-Range 'bytes 0-10/10' ends past the object")
    assert_equal(_refusal("bytes 0-0/0"), "Content-Range 'bytes 0-0/0' ends past the object")


def test_check_partial() raises:
    # Asked for bytes 10..13 (closed), four bytes.
    check_partial(10, 13, parse_content_range("bytes 10-13/100"), 4)
    # The file ends first: the answer stops at the file's last byte.
    check_partial(10, 13, parse_content_range("bytes 10-11/12"), 2)
    # An unknown total: the answer must end where it was asked to.
    check_partial(10, 13, parse_content_range("bytes 10-13/*"), 4)
    assert_equal(
        _partial_refusal(10, 13, "bytes 10-11/*", 2),
        "the 206 ends at byte 11, not the 13 asked for",
    )
    assert_equal(
        _partial_refusal(10, 13, "bytes 9-12/100", 4),
        "the 206 starts at byte 9, not the 10 asked for",
    )
    assert_equal(
        _partial_refusal(10, 13, "bytes 10-12/100", 3),
        "the 206 ends at byte 12, not the 13 asked for",
    )
    # Ending past what was asked is refused even at the file's last byte.
    assert_equal(
        _partial_refusal(10, 13, "bytes 10-14/15", 5),
        "the 206 ends at byte 14, not the 13 asked for",
    )
    assert_equal(
        _partial_refusal(10, 13, "bytes 10-13/100", 3),
        "the 206 states 4 bytes and carries 3",
    )
    assert_equal(
        _partial_refusal(10, 13, "bytes 10-13/100", 5),
        "the 206 states 4 bytes and carries 5",
    )


def main() raises:
    test_content_range_forms()
    test_check_partial()
    print("OK: test_content_range")
