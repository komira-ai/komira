# =============================================================================
# src/http_server/src/http_server/file_body.mojo — a response body read from a file
# =============================================================================
#
# `FileBody` is an open file and the bytes of it that a response sends after
# its head. A streamed handler (`StreamedRequestDispatcher`,
# dispatch_streamed.mojo) opens one, makes the response head with `answer`,
# and hands the body to the serving round through `take_file_body`. The
# round sends the head, then reads the file in pieces of at most
# `FILE_BODY_CHUNK_BYTES` as the socket takes them, so a file of any size
# goes out through one piece of memory: the file is never held whole.
#
# `answer` reads the request's `Range` and `If-Range` headers and makes the
# head of a whole or a ranged answer (RFC 9110 §14):
#   * no `Range`, or one this module does not understand, or one that comes
#     with an `If-Range` that is not the file's entity tag: 200, the whole
#     file;
#   * `bytes=<first>-<last>`, `bytes=<first>-` or `bytes=-<count>` (one
#     range, decimal numbers, no space) with a byte in the file: 206,
#     `Content-Range: bytes <first>-<last>/<size>`, exactly those bytes; a
#     `<last>` past the end is taken as the last byte;
#   * a range that starts at or past the end of the file, a suffix of no
#     bytes, and any range of an empty file: 416,
#     `Content-Range: bytes */<size>`, no body.
# A `Range` that is not understood (several ranges, a unit other than
# `bytes`, a first position past the last, text that is not a range) is
# ignored, as RFC 9110 §14.2 lets a server do. 200 and 206 carry
# `Accept-Ranges: bytes`, the entity tag, the content type and the
# Content-Length of what is sent.
#
# A file that ends before the bytes `answer` promised (it shrank after it
# was opened), or whose read fails, fails `_read_next`; the round then drops
# the connection, so the client sees a body shorter than its Content-Length.
#
# pointer-free: the file is a `std.io.FileHandle` the body owns (closed
# when the body is dropped); pieces are `List[UInt8]` values.
# =============================================================================

from std.io import FileHandle

from http_core.codec.types import HttpRequest, HttpResponse


comptime FILE_BODY_CHUNK_BYTES: Int = 64 * 1024
"""The most bytes of a file the round reads, and holds, at a time."""

comptime _SPEC_NONE: UInt8 = 0
"""`_RangeSpec`: no range this module understands."""
comptime _SPEC_FROM: UInt8 = 1
"""`bytes=<first>-`: from `first` to the end."""
comptime _SPEC_BETWEEN: UInt8 = 2
"""`bytes=<first>-<last>`."""
comptime _SPEC_SUFFIX: UInt8 = 3
"""`bytes=-<count>`: the last `count` bytes."""

comptime _ASKED_WHOLE: UInt8 = 0
comptime _ASKED_PART: UInt8 = 1
comptime _ASKED_UNSATISFIABLE: UInt8 = 2


@fieldwise_init
struct _RangeSpec(ImplicitlyCopyable, Movable):
    """What a `Range` header asks: a kind, and its one or two numbers."""

    var kind: UInt8
    var a: Int
    var b: Int


@fieldwise_init
struct _Asked(ImplicitlyCopyable, Movable):
    """What a file of a known size is answered: the whole file, the bytes
    `first` to `last` (both included), or none."""

    var kind: UInt8
    var first: Int
    var last: Int


def _number(text: Span[UInt8, _], start: Int, end: Int) -> Optional[Int]:
    """`text[start:end]` as a decimal number: none for an empty text, a byte
    that is not a decimal digit, or a number larger than `Int.MAX`."""
    if start >= end:
        return None
    var value = 0
    for i in range(start, end):
        var digit = Int(text[i]) - ord("0")
        if digit < 0 or digit > 9:
            return None
        if value > (Int.MAX - digit) // 10:
            return None
        value = value * 10 + digit
    return value


comptime _UNIT = "bytes="


def _parse_range(text: String) -> _RangeSpec:
    """The range `text` (a `Range` header's value) names: `_SPEC_NONE` unless
    it is `bytes=` and exactly one of `<first>-`, `<first>-<last>` with
    `first` not past `last`, and `-<count>`. Read byte by byte: the value
    may hold any bytes the client sent."""
    var none = _RangeSpec(_SPEC_NONE, 0, 0)
    var bytes = text.as_bytes()
    var unit = StringSlice(_UNIT).as_bytes()
    var n = len(bytes)
    if n < len(unit):
        return none
    for i in range(len(unit)):
        if bytes[i] != unit[i]:
            return none
    var dash = -1
    for i in range(len(unit), n):
        if bytes[i] == UInt8(ord("-")):
            dash = i
            break
    if dash < 0:
        return none
    var first = _number(bytes, len(unit), dash)
    var last = _number(bytes, dash + 1, n)
    var first_empty = dash == len(unit)
    var last_empty = dash + 1 == n
    if first and last_empty:
        return _RangeSpec(_SPEC_FROM, first.value(), 0)
    if first and last and first.value() <= last.value():
        return _RangeSpec(_SPEC_BETWEEN, first.value(), last.value())
    if first_empty and last:
        return _RangeSpec(_SPEC_SUFFIX, last.value(), 0)
    return none


def _resolve(spec: _RangeSpec, size: Int) -> _Asked:
    """What `spec` (not `_SPEC_NONE`) asks of a file of `size` bytes."""
    var unsatisfiable = _Asked(_ASKED_UNSATISFIABLE, 0, 0)
    if size == 0:
        return unsatisfiable
    var end = size - 1
    if spec.kind == _SPEC_FROM and spec.a <= end:
        return _Asked(_ASKED_PART, spec.a, end)
    if spec.kind == _SPEC_BETWEEN and spec.a <= end:
        return _Asked(_ASKED_PART, spec.a, min(spec.b, end))
    if spec.kind == _SPEC_SUFFIX and spec.a > 0:
        return _Asked(_ASKED_PART, max(size - spec.a, 0), end)
    return unsatisfiable


def _asked(req: HttpRequest, etag: String, size: Int) -> _Asked:
    """What `req` asks of a file of `size` bytes whose entity tag is `etag`:
    the whole file unless its `Range` is understood and no `If-Range` names
    another tag. Several `Range` lines reach the request as one value joined
    by ", ", which is not understood."""
    var whole = _Asked(_ASKED_WHOLE, 0, 0)
    var if_range = req.headers.find(String("if-range"))
    if if_range and (etag.byte_length() == 0 or if_range.value() != etag):
        return whole
    var range = req.headers.find(String("range"))
    if not range:
        return whole
    var spec = _parse_range(range.value())
    if spec.kind == _SPEC_NONE:
        return whole
    return _resolve(spec, size)


struct FileBody(Movable):
    """An open file and the bytes of it a response sends after its head.

    Make one with `open` (the whole file), then `answer` a request: it
    returns the response head and narrows the body to the bytes that head
    promises. Hand the body to the round from `take_file_body`
    (dispatch_streamed.mojo); the round reads and sends it a piece at a time.
    """

    var _file: FileHandle
    var _size: Int
    var _next: Int
    var _left: Int
    var _positioned: Bool

    def __init__(out self, var file: FileHandle, size: Int):
        """Use `open`: `file` must be open for reading and `size` bytes."""
        self._file = file^
        self._size = size
        self._next = 0
        self._left = size
        self._positioned = False

    @staticmethod
    def open(path: String) raises -> FileBody:
        """The whole file at `path`, its size measured now. Raises when the
        file cannot be opened for reading or its size cannot be read."""
        var file = FileHandle(path, "r")
        var size = Int(file.seek(0, 2))  # SEEK_END: the position is the size
        return FileBody(file^, size)

    def size(self) -> Int:
        """The file's size in bytes, as `open` measured it."""
        return self._size

    def remaining(self) -> Int:
        """The bytes still to send: the whole file after `open`, what the
        head promised after `answer`, then fewer as the round sends them."""
        return self._left

    def answer(
        mut self, req: HttpRequest, etag: String, content_type: String
    ) -> HttpResponse:
        """The response head for `req` (see this module's header): 200 with
        the whole file, 206 with the range `req` asks for, or 416. This body
        is narrowed to the bytes the head promises: none for a 416.

        `etag` is the file's entity tag as it goes on the wire (quoted, as
        `"<digest>"`); an `If-Range` that is not exactly it has the whole
        file answered, and an empty `etag` is sent as no tag and matches no
        `If-Range`. `content_type` is the `Content-Type` of 200 and 206."""
        var asked = _asked(req, etag, self._size)
        if asked.kind == _ASKED_UNSATISFIABLE:
            self._left = 0
            var refused = HttpResponse(status=Int32(416))
            refused.headers[String("content-range")] = (
                String("bytes */") + String(self._size)
            )
            refused.headers[String("content-length")] = String("0")
            return refused^
        var response = HttpResponse(status=Int32(200))
        var first = 0
        var length = self._size
        if asked.kind == _ASKED_PART:
            response.status = Int32(206)
            first = asked.first
            length = asked.last - asked.first + 1
            response.headers[String("content-range")] = (
                String("bytes ")
                + String(asked.first)
                + "-"
                + String(asked.last)
                + "/"
                + String(self._size)
            )
        self._next = first
        self._left = length
        self._positioned = False
        response.headers[String("accept-ranges")] = String("bytes")
        if etag.byte_length() > 0:
            response.headers[String("etag")] = etag
        response.headers[String("content-type")] = content_type
        response.headers[String("content-length")] = String(length)
        return response^

    def _read_next(mut self) raises -> List[UInt8]:
        """The body's next bytes, at most `FILE_BODY_CHUNK_BYTES`, read from
        the file. Raises when the file ends before the bytes the body still
        promises, or the read fails; the round then drops the connection."""
        if not self._positioned:
            _ = self._file.seek(self._next, 0)  # SEEK_SET
            self._positioned = True
        var piece = self._file.read_bytes(min(self._left, FILE_BODY_CHUNK_BYTES))
        if len(piece) == 0:
            raise Error(
                "FileBody: the file ended "
                + String(self._left)
                + " bytes before the end of the answer"
            )
        self._next += len(piece)
        self._left -= len(piece)
        return piece^
