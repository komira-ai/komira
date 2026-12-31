# =============================================================================
# http_client/content_range.mojo -- a 206's Content-Range, for any server
# =============================================================================
#
# A ranged GET asks with `Range: bytes=first-last` (RFC 9110 section
# 14.1.2) and a 206 answers with `Content-Range: bytes first-last/total`
# (section 14.4). Both are CLOSED: `last` is the last byte itself. A total
# of `*` is a length the server does not know.
#
# The answer is checked against the question before its body is used. Its
# first byte must be the one asked for; its last byte the one asked for, or
# the resource's last byte when the resource ends first; and the body as
# long as the range it states. The rules do not depend on which server
# answered, so every client of http_client that sends a Range reads the
# answer here.
# =============================================================================


@fieldwise_init
struct ContentRange(Copyable, ImplicitlyCopyable, Movable, Deinitable):
    """A 206's `Content-Range: bytes first-last/total`, closed as sent.
    `total` is -1 for an unknown length (`/*`)."""

    var first: Int64
    var last: Int64
    var total: Int64


def _digits(s: String, what: String, value: String) raises -> Int64:
    var b = s.as_bytes()
    if len(b) == 0 or len(b) > 18:
        raise Error("Content-Range '" + value + "': " + what + " is not a byte count")
    var n = Int64(0)
    for i in range(len(b)):
        var c = Int(b[i])
        if c < 48 or c > 57:
            raise Error("Content-Range '" + value + "': " + what + " is not a byte count")
        n = n * 10 + Int64(c - 48)
    return n


def _sub(s: String, i: Int, j: Int) -> String:
    return String(StringSlice(unsafe_from_utf8=s.as_bytes()[i:j]))


def parse_content_range(value: String) raises -> ContentRange:
    """The range of a 206's Content-Range. Refuses any other form than
    `bytes first-last/total` (or `/*`), a last byte before the first, and a
    last byte at or past the total."""
    var v = String(value.strip())
    if not v.startswith("bytes "):
        raise Error("Content-Range '" + value + "' is not a bytes range")
    var rest = String(_sub(v, 6, v.byte_length()).strip())
    var slash = rest.find("/").or_else(-1)
    if slash < 0:
        raise Error("Content-Range '" + value + "' has no '/length'")
    var span = _sub(rest, 0, slash)
    var total_text = _sub(rest, slash + 1, rest.byte_length())
    var dash = span.find("-").or_else(-1)
    if dash < 0:
        raise Error("Content-Range '" + value + "' has no 'first-last'")
    var first = _digits(_sub(span, 0, dash), "the first byte", value)
    var last = _digits(_sub(span, dash + 1, span.byte_length()), "the last byte", value)
    if last < first:
        raise Error("Content-Range '" + value + "' ends before it starts")
    var total = Int64(-1)
    if total_text != "*":
        total = _digits(total_text, "the length", value)
        if last >= total:
            raise Error("Content-Range '" + value + "' ends past the object")
    return ContentRange(first, last, total)


def check_partial(first: Int64, last: Int64, got: ContentRange, body_len: Int) raises:
    """A 206 for the closed range `bytes=first-last` answered `got` with
    `body_len` bytes: its first byte must be the one asked for, its last the
    one asked for or the resource's last, and the body as long as the range
    it states."""
    if got.first != first:
        raise Error(
            String("the 206 starts at byte ")
            + String(got.first)
            + ", not the "
            + String(first)
            + " asked for"
        )
    var short = got.total >= 0 and got.last == got.total - 1
    if got.last != last and not (short and got.last < last):
        raise Error(
            String("the 206 ends at byte ")
            + String(got.last)
            + ", not the "
            + String(last)
            + " asked for"
        )
    if Int64(body_len) != got.last - got.first + 1:
        raise Error(
            String("the 206 states ")
            + String(got.last - got.first + 1)
            + " bytes and carries "
            + String(body_len)
        )
