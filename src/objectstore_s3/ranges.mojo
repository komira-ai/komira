# =============================================================================
# objectstore_s3/ranges.mojo -- byte ranges, between the trait and S3
# =============================================================================
#
# objectstore speaks HALF-OPEN ranges: `get_range(path, start,
# length)` reads `[start, start + length)`, and `GetRange.bounded(start,
# end)` is `[start, end)`. HTTP's Range header (RFC 9110 section 14.1.2) and
# S3's Content-Range answer are CLOSED: `bytes=first-last` names the last
# byte itself. The conversion is done here, once, in `S3ByteRange`, and
# nowhere else in the package: a second spelling of `start + length - 1` is
# where an off-by-one hides.
#
# The answer is checked against the question. A 206 must carry a
# Content-Range whose first byte is the one asked for and whose last byte is
# the one asked for, or the object's last byte when the object ends first.
# Reading and checking a Content-Range is the same for every server, so it
# is http_client's (`parse_content_range`, `check_partial`); the `s3_`
# names here call it with the closed form of an `S3ByteRange`.
# A 200 is a server that ignored the Range header and sent the whole object
# (some S3-compatible servers do for a range covering all of it); the
# window asked for is then cut from that body.
# =============================================================================

from http_client import ContentRange, check_partial, parse_content_range


@fieldwise_init
struct S3ByteRange(Copyable, ImplicitlyCopyable, Movable, Deinitable):
    """The half-open byte window `[start, end)`, `end > start >= 0`."""

    var start: Int64
    var end: Int64

    @staticmethod
    def of_length(start: Int64, length: Int64) raises -> S3ByteRange:
        """`[start, start + length)`. Refuses a negative start, a length
        below 1 (S3 has no empty range) and an end past Int64."""
        if start < 0:
            raise Error(String("S3ByteRange: negative start ") + String(start))
        if length < 1:
            raise Error(
                String("S3ByteRange: a range holds at least one byte, got length ")
                + String(length)
            )
        if start > Int64.MAX - length:
            raise Error("S3ByteRange: start + length overflows")
        return S3ByteRange(start, start + length)

    def length(self) -> Int64:
        return self.end - self.start

    def last(self) -> Int64:
        """The closed form's last byte, `end - 1`: the ONE place the
        half-open window becomes inclusive."""
        return self.end - 1

    def header(self) -> String:
        """The Range header value, `bytes=<start>-<last>`."""
        return String("bytes=") + String(self.start) + "-" + String(self.last())


def s3_suffix_range_header(n: Int64) raises -> String:
    """`bytes=-<n>`: the last `n` bytes, whatever the object's size."""
    if n < 1:
        raise Error(String("a suffix range holds at least one byte, got ") + String(n))
    return String("bytes=-") + String(n)


def s3_offset_range_header(start: Int64) raises -> String:
    """`bytes=<start>-`: from `start` to the end of the object."""
    if start < 0:
        raise Error(String("an offset range starts at a negative byte ") + String(start))
    return String("bytes=") + String(start) + "-"


comptime S3ContentRange = ContentRange
"""A 206's `Content-Range: bytes first-last/total`, closed as sent: http_client's
`ContentRange` (`total` is -1 for an unknown length, `/*`)."""


def s3_parse_content_range(value: String) raises -> S3ContentRange:
    """The range of a 206's Content-Range: http_client's
    `parse_content_range`, which refuses any other form than
    `bytes first-last/total` (or `/*`), a last byte before the first, and a
    last byte at or past the total."""
    return parse_content_range(value)


def s3_check_partial(asked: S3ByteRange, got: S3ContentRange, body_len: Int) raises:
    """A 206 for `asked` answered `got` with `body_len` bytes: http_client's
    `check_partial` over the closed form of `asked`. Its first byte must be
    the one asked for, its last the one asked for or the object's last, and
    the body as long as the range it states."""
    check_partial(asked.start, asked.last(), got, body_len)
