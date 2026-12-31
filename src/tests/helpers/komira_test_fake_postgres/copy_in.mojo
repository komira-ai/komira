# =============================================================================
# komira_test_fake_postgres/copy_in.mojo -- the COPY FROM STDIN half of the fake
# =============================================================================
#
# A `COPY ... FROM STDIN (FORMAT binary)` that the script holds (a
# `FakePgCopyIn`) is answered CopyInResponse, and then the client's CopyData,
# CopyDone and CopyFail messages go through `CopyInRun`, one frame at a time:
#
#   * The CopyData bodies are one stream, cut anywhere: the first 19 bytes are
#     the binary header (the signature `PGCOPY\n\377\r\n\0`, Int32 flags 0,
#     Int32 header extension length 0); a header that differs is ErrorResponse
#     22P03.
#   * Then tuples: an Int16 field count (the COPY's column count; another
#     count is 22P04), and per field an Int32 length (-1 for NULL) and that
#     many bytes. Each complete tuple is handed back to the server to log, its
#     bytes exactly as `FakePgRow.tuple_bytes` spells them.
#   * The trailer is an Int16 -1. Bytes after it are 22P03, and a CopyDone
#     before it is 22P03. CopyDone after it is CommandComplete `COPY <rows>`.
#   * CopyFail is ErrorResponse 57014.
#   * A `FakePgCopyIn.fail_at` COPY answers ErrorResponse (its SQLSTATE, with
#     the constraint and column fields when it names them) when it has read
#     the scripted tuple, without logging that tuple.
#
# Any message other than CopyDone and CopyFail is read as CopyData. The server
# sends ReadyForQuery after every ending; after an ErrorResponse it drops the
# frames the client still sends for that COPY (the simple-Query protocol).
# =============================================================================

from .script import FakePgCopyIn

# What a frame did to the COPY.
comptime COPY_IN_MORE: UInt8 = 0  # the COPY goes on
comptime COPY_IN_DONE: UInt8 = 1  # CommandComplete was written
comptime COPY_IN_FAILED: UInt8 = 2  # an ErrorResponse was written
comptime COPY_IN_CANCELLED: UInt8 = 3  # the client sent CopyFail

comptime _HEADER_BYTES: Int = 19


def _put_i16(mut b: List[UInt8], v: Int):
    var u = UInt16(v & 0xFFFF)
    b.append(UInt8(u >> 8))
    b.append(UInt8(u & 0xFF))


def _put_i32(mut b: List[UInt8], v: Int):
    var u = UInt32(v & 0xFFFFFFFF)
    b.append(UInt8((u >> 24) & 0xFF))
    b.append(UInt8((u >> 16) & 0xFF))
    b.append(UInt8((u >> 8) & 0xFF))
    b.append(UInt8(u & 0xFF))


def _put_field(mut body: List[UInt8], tag: String, value: String):
    body.append(tag.as_bytes()[0])
    for c in value.as_bytes():
        body.append(c)
    body.append(0)


def _frame(mut out: List[UInt8], kind: String, body: List[UInt8]):
    out.append(kind.as_bytes()[0])
    _put_i32(out, len(body) + 4)
    for c in body:
        out.append(c)


def copy_in_response(mut out: List[UInt8], columns: Int):
    """Append CopyInResponse: overall binary, `columns` binary columns."""
    var body = List[UInt8]()
    body.append(1)
    _put_i16(body, columns)
    for _ in range(columns):
        _put_i16(body, 1)
    _frame(out, "G", body)


def _error(
    mut out: List[UInt8],
    sqlstate: String,
    text: String,
    constraint: String = "",
    column: String = "",
):
    var body = List[UInt8]()
    _put_field(body, "S", "ERROR")
    _put_field(body, "V", "ERROR")
    _put_field(body, "C", sqlstate)
    _put_field(body, "M", text)
    if len(constraint.as_bytes()) > 0:
        _put_field(body, "n", constraint)
    if len(column.as_bytes()) > 0:
        _put_field(body, "c", column)
    body.append(0)
    _frame(out, "E", body)


def _expected_header() -> List[UInt8]:
    var h = List[UInt8]()
    for c in String("PGCOPY\n").as_bytes():
        h.append(c)
    h.append(0xFF)
    h.append(UInt8(ord("\r")))
    h.append(UInt8(ord("\n")))
    h.append(0)
    _put_i32(h, 0)  # flags
    _put_i32(h, 0)  # no header extension
    return h^


def _i16(b: List[UInt8], off: Int) -> Int:
    return Int(Int16(UInt16((UInt16(b[off]) << 8) | UInt16(b[off + 1]))))


def _i32(b: List[UInt8], off: Int) -> Int:
    var u = (
        (UInt32(b[off]) << 24)
        | (UInt32(b[off + 1]) << 16)
        | (UInt32(b[off + 2]) << 8)
        | UInt32(b[off + 3])
    )
    return Int(Int32(u))


struct CopyInRun(Movable):
    """One COPY in flight: the bytes of the data stream not yet parsed, and
    where the stream stands."""

    var columns: Int
    var fail_row: Int
    var sqlstate: String
    var constraint: String
    var column: String
    var pending: List[UInt8]
    var header_done: Bool
    var trailer_seen: Bool
    var rows: Int

    def __init__(out self):
        self.columns = 0
        self.fail_row = 0
        self.sqlstate = String("")
        self.constraint = String("")
        self.column = String("")
        self.pending = List[UInt8]()
        self.header_done = False
        self.trailer_seen = False
        self.rows = 0

    def __init__(out self, copy_in: FakePgCopyIn):
        self.columns = copy_in.columns
        self.fail_row = copy_in.fail_row
        self.sqlstate = copy_in.sqlstate
        self.constraint = copy_in.constraint
        self.column = copy_in.column
        self.pending = List[UInt8]()
        self.header_done = False
        self.trailer_seen = False
        self.rows = 0

    def feed(
        mut self,
        kind: UInt8,
        body: List[UInt8],
        mut out: List[UInt8],
        mut tuples: List[List[UInt8]],
    ) -> UInt8:
        """Take one frontend message of the COPY: append what the fake
        answers to `out` and the tuples it completed to `tuples`, and say what
        became of the COPY (`COPY_IN_*`)."""
        if kind == UInt8(ord("f")):
            _error(out, "57014", "COPY from stdin failed")
            return COPY_IN_CANCELLED
        if kind == UInt8(ord("c")):
            if not self.trailer_seen:
                _error(out, "22P03", "COPY ended before its trailer")
                return COPY_IN_FAILED
            var tag = List[UInt8]()
            var text = "COPY " + String(self.rows)
            for c in text.as_bytes():
                tag.append(c)
            tag.append(0)
            _frame(out, "C", tag)
            return COPY_IN_DONE
        for c in body:
            self.pending.append(c)
        var at = 0
        var verdict = COPY_IN_MORE
        while verdict == COPY_IN_MORE:
            var left = len(self.pending) - at
            if left == 0:
                break
            if not self.header_done:
                if left < _HEADER_BYTES:
                    break
                var want = _expected_header()
                for i in range(_HEADER_BYTES):
                    if self.pending[at + i] != want[i]:
                        verdict = COPY_IN_FAILED
                if verdict == COPY_IN_FAILED:
                    _error(out, "22P03", "COPY header is not binary")
                    break
                self.header_done = True
                at += _HEADER_BYTES
            elif self.trailer_seen:
                _error(out, "22P03", "COPY data after its trailer")
                verdict = COPY_IN_FAILED
            else:
                if left < 2:
                    break
                var count = _i16(self.pending, at)
                if count == -1:
                    self.trailer_seen = True
                    at += 2
                    continue
                if count != self.columns:
                    _error(out, "22P04", "COPY row has the wrong field count")
                    verdict = COPY_IN_FAILED
                    break
                var end = at + 2
                var whole = True
                for _ in range(count):
                    if end + 4 > len(self.pending):
                        whole = False
                        break
                    var length = _i32(self.pending, end)
                    end += 4
                    if length > 0:
                        end += length
                if not whole or end > len(self.pending):
                    break
                self.rows += 1
                if self.rows == self.fail_row:
                    _error(
                        out,
                        self.sqlstate,
                        "scripted",
                        self.constraint,
                        self.column,
                    )
                    verdict = COPY_IN_FAILED
                    break
                var tuple = List[UInt8](capacity=end - at)
                for i in range(at, end):
                    tuple.append(self.pending[i])
                tuples.append(tuple^)
                at = end
        var rest = List[UInt8]()
        for i in range(at, len(self.pending)):
            rest.append(self.pending[i])
        self.pending = rest^
        return verdict
