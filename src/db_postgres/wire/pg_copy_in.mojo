# =============================================================================
# db_postgres/wire/pg_copy_in.mojo — the binary COPY input
# =============================================================================
#
# A table write is one statement, `COPY "s"."t" ("a", "b") FROM STDIN (FORMAT
# binary)`, followed by the rows as CopyData messages (docs/design/
# database_table_write.md, "How each engine writes"). Two pieces serve it:
#
#   * `PgCopyRows` gathers tuples in the layout of Postgres's binary COPY
#     format: each tuple is an Int16 field count, then per field an Int32
#     length (-1 for NULL) and that many bytes, all big-endian. Its encoders
#     are the `send` functions of the types a writer sends (bool, int2, int4,
#     int8, float4, float8, text, jsonb, bytea, numeric, date, time,
#     timestamp, timestamptz, uuid, interval).
#   * `pg_copy_in_start`, `pg_copy_in_send`, `pg_copy_in_finish` and
#     `pg_copy_in_abort` run the statement on a PgConnection: the simple
#     Query, the 19-byte header, the tuples, the trailer with CopyDone, or a
#     CopyFail. Each reads on to ReadyForQuery before it returns or raises,
#     so the connection is ready for its next statement (inside a
#     transaction a refused COPY leaves it in the failed state, for the
#     caller's ROLLBACK).
#
# A server's ErrorResponse is raised as `pg_refusal_text`: the severity, the
# SQLSTATE, and the constraint and column names when the server sent them,
# never the message, detail, hint or context text, which can hold a row's
# values.
#
# Encapsulation: no UnsafePointer in any signature; the reactor is threaded
# per call.
# =============================================================================

from std.memory import bitcast

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from db_postgres.wire.connection import PgConnection
from db_postgres.wire.pg_binary import put_i64_be, uuid_hex_to_bytes
from db_postgres.wire.pg_config import STORAGE_MALFORMED
from db_postgres.wire.pgwire import (
    BackendMessage,
    command_tag,
    encode_query,
    parse_error_fields,
    put_cstr,
    put_i16_be,
    put_i32_be,
    rows_affected_from_tag,
    owned_utf8_string,
    MSG_CMD_COMPLETE,
    MSG_COPY_IN,
    MSG_ERROR,
    MSG_NOTICE,
    MSG_PARAM_STATUS,
    MSG_READY,
)

# The bytes of tuples a writer gathers before it sends them as one CopyData.
comptime PG_COPY_IN_FLUSH_BYTES: Int = 65536

comptime _I128 = Scalar[DType.int128]

# Days and microseconds between the unix epoch (1970-01-01) and the Postgres
# epoch (2000-01-01).
comptime _PG_EPOCH_DAYS: Int64 = 10957
comptime _PG_EPOCH_MICROS: Int64 = 946684800000000

comptime _NUMERIC_NEG: Int16 = 0x4000
comptime _MAX_MESSAGES: Int = 4096


# =============================================================================
# PgCopyRows
# =============================================================================
struct PgCopyRows(Movable):
    """Binary COPY tuples being built, in the layout of Postgres's binary COPY
    format: each tuple is an Int16 field count, then per field an Int32 length
    (-1 for NULL) and that many bytes. Big-endian throughout. `begin_row`
    starts a tuple and the field encoders that follow it fill the tuple, one
    call per field."""

    var _buf: List[UInt8]
    var _rows: Int

    def __init__(out self):
        self._buf = List[UInt8]()
        self._rows = 0

    def begin_row(mut self, fields: Int):
        """Start a tuple of `fields` fields and count it."""
        put_i16_be(self._buf, Int16(fields))
        self._rows += 1

    def null(mut self):
        put_i32_be(self._buf, -1)

    def boolean(mut self, v: Bool):
        put_i32_be(self._buf, 1)
        self._buf.append(UInt8(1) if v else UInt8(0))

    def int2(mut self, v: Int16):
        put_i32_be(self._buf, 2)
        put_i16_be(self._buf, v)

    def int4(mut self, v: Int32):
        put_i32_be(self._buf, 4)
        put_i32_be(self._buf, v)

    def int8(mut self, v: Int64):
        put_i32_be(self._buf, 8)
        put_i64_be(self._buf, v)

    def float4(mut self, v: Float32):
        """The IEEE 754 bits, big-endian."""
        put_i32_be(self._buf, 4)
        put_i32_be(self._buf, Int32(bitcast[DType.uint32](v)))

    def float8(mut self, v: Float64):
        put_i32_be(self._buf, 8)
        put_i64_be(self._buf, Int64(bitcast[DType.uint64](v)))

    def text(mut self, v: String):
        """The UTF-8 bytes (text, varchar, bpchar and json)."""
        var b = v.as_bytes()
        put_i32_be(self._buf, Int32(len(b)))
        for c in b:
            self._buf.append(c)

    def jsonb(mut self, v: String):
        """The version byte 1, then the UTF-8 bytes."""
        var b = v.as_bytes()
        put_i32_be(self._buf, Int32(len(b) + 1))
        self._buf.append(UInt8(1))
        for c in b:
            self._buf.append(c)

    def bytea(mut self, v: Span[UInt8, _]):
        put_i32_be(self._buf, Int32(len(v)))
        for c in v:
            self._buf.append(c)

    def numeric(
        mut self, unscaled: Scalar[DType.int128], scale: Int
    ) raises:
        """The value `unscaled` * 10^-`scale`, `scale` from 0 to 38 (raises
        otherwise), as Postgres's numeric send layout: Int16 ndigits, Int16
        weight, Int16 sign (0x0000 or 0x4000), Int16 dscale (`scale`), then
        the base-10000 digits with no leading or trailing zero digit group.
        Zero is ndigits 0, weight 0, sign 0."""
        if scale < 0 or scale > 38:
            raise Error("PgCopyRows.numeric: scale must be from 0 to 38")
        var negative = unscaled < _I128(0)
        var mag = UInt128(unscaled)
        if negative:
            mag = UInt128(0) - mag
        # The decimal digits of the magnitude, least significant first, then
        # most significant first in `d`.
        var rev = List[UInt8]()
        while mag > UInt128(0):
            rev.append(UInt8(mag % UInt128(10)))
            mag = mag // UInt128(10)
        var d = List[UInt8]()
        for i in range(len(rev)):
            d.append(rev[len(rev) - 1 - i])
        var total = len(d)
        var nint = total - scale if total > scale else 0
        # The digits after the point, `scale` of them.
        var pad = scale - (total - nint)
        var frac = List[UInt8]()
        for i in range(scale):
            if i < pad:
                frac.append(UInt8(0))
            else:
                frac.append(d[nint + i - pad])
        # Groups of four digits: the integer part from the point leftwards,
        # the fraction from the point rightwards.
        var groups = List[Int]()
        var int_groups = (nint + 3) // 4
        var lead = int_groups * 4 - nint
        for g in range(int_groups):
            var val = 0
            for k in range(4):
                var pos = g * 4 + k - lead
                var digit = 0
                if pos >= 0:
                    digit = Int(d[pos])
                val = val * 10 + digit
            groups.append(val)
        var frac_groups = (scale + 3) // 4
        for g in range(frac_groups):
            var val = 0
            for k in range(4):
                var pos = g * 4 + k
                var digit = 0
                if pos < scale:
                    digit = Int(frac[pos])
                val = val * 10 + digit
            groups.append(val)
        var weight = int_groups - 1
        var start = 0
        while start < len(groups) and groups[start] == 0:
            start += 1
            weight -= 1
        var end = len(groups)
        while end > start and groups[end - 1] == 0:
            end -= 1
        var count = end - start
        if count == 0:
            weight = 0
        put_i32_be(self._buf, Int32(8 + 2 * count))
        put_i16_be(self._buf, Int16(count))
        put_i16_be(self._buf, Int16(weight))
        put_i16_be(self._buf, _NUMERIC_NEG if negative else Int16(0))
        put_i16_be(self._buf, Int16(scale))
        for i in range(start, end):
            put_i16_be(self._buf, Int16(groups[i]))

    def date(mut self, unix_days: Int32):
        """Days from 1970-01-01, sent as days from 2000-01-01. `Int32.MAX`
        and `-Int32.MAX` (DuckDB's infinite dates) are Postgres's infinity
        (`Int32.MAX`) and -infinity (`Int32.MIN`)."""
        put_i32_be(self._buf, 4)
        if unix_days == Int32.MAX:
            put_i32_be(self._buf, Int32.MAX)
        elif unix_days == -Int32.MAX:
            put_i32_be(self._buf, Int32.MIN)
        else:
            put_i32_be(self._buf, Int32(Int64(unix_days) - _PG_EPOCH_DAYS))

    def time(mut self, micros: Int64):
        """Microseconds from midnight."""
        put_i32_be(self._buf, 8)
        put_i64_be(self._buf, micros)

    def timestamp(mut self, unix_micros: Int64):
        """Microseconds from 1970-01-01, sent as microseconds from
        2000-01-01. `Int64.MAX` and `-Int64.MAX` are infinity (`Int64.MAX`)
        and -infinity (`Int64.MIN`)."""
        put_i32_be(self._buf, 8)
        if unix_micros == Int64.MAX:
            put_i64_be(self._buf, Int64.MAX)
        elif unix_micros == -Int64.MAX:
            put_i64_be(self._buf, Int64.MIN)
        else:
            put_i64_be(self._buf, unix_micros - _PG_EPOCH_MICROS)

    def timestamptz(mut self, unix_micros: Int64):
        """The same layout as `timestamp`."""
        self.timestamp(unix_micros)

    def uuid(mut self, text: String) raises:
        """A 36-character UUID text (8-4-4-4-12 hexadecimal digits) as its 16
        bytes. Raises on any other text."""
        var b = text.as_bytes()
        if len(b) != 36:
            raise Error("PgCopyRows.uuid: a UUID is 36 characters")
        for i in range(36):
            var c = b[i]
            if i == 8 or i == 13 or i == 18 or i == 23:
                if c != UInt8(ord("-")):
                    raise Error("PgCopyRows.uuid: a hyphen is missing")
            elif not _is_hex(c):
                raise Error("PgCopyRows.uuid: a character is not hexadecimal")
        var raw = uuid_hex_to_bytes(text)
        put_i32_be(self._buf, 16)
        for i in range(16):
            self._buf.append(raw[i])

    def interval(mut self, micros: Int64, days: Int32, months: Int32):
        put_i32_be(self._buf, 16)
        put_i64_be(self._buf, micros)
        put_i32_be(self._buf, days)
        put_i32_be(self._buf, months)

    def rows(self) -> Int:
        """The tuples begun since construction."""
        return self._rows

    def byte_length(self) -> Int:
        """The bytes not yet taken."""
        return len(self._buf)

    def take(mut self) -> List[UInt8]:
        """The bytes gathered; the buffer is emptied."""
        var out = self._buf^
        self._buf = List[UInt8]()
        return out^


def _is_hex(c: UInt8) -> Bool:
    return (
        (c >= UInt8(ord("0")) and c <= UInt8(ord("9")))
        or (c >= UInt8(ord("a")) and c <= UInt8(ord("f")))
        or (c >= UInt8(ord("A")) and c <= UInt8(ord("F")))
    )


# =============================================================================
# Frontend messages of the COPY input
# =============================================================================
def _copy_data(body: Span[UInt8, _]) -> List[UInt8]:
    """A CopyData ('d') message holding `body`."""
    var out = List[UInt8]()
    out.append(UInt8(ord("d")))
    put_i32_be(out, Int32(len(body) + 4))
    for b in body:
        out.append(b)
    return out^


def _copy_header() -> List[UInt8]:
    """The 19 bytes that open a binary COPY."""
    var b: List[UInt8] = [
        0x50, 0x47, 0x43, 0x4F, 0x50, 0x59, 0x0A, 0xFF, 0x0D, 0x0A, 0x00
    ]
    put_i32_be(b, 0)
    put_i32_be(b, 0)
    return b^


def _copy_fail(reason: String) -> List[UInt8]:
    """A CopyFail ('f') message carrying `reason`."""
    var body = List[UInt8]()
    put_cstr(body, reason)
    var out = List[UInt8]()
    out.append(UInt8(ord("f")))
    put_i32_be(out, Int32(len(body) + 4))
    for b in body:
        out.append(b)
    return out^


# =============================================================================
# Errors
# =============================================================================
def _error_field(msg: BackendMessage, key: UInt8) -> String:
    """The value of the ErrorResponse field `key`, "" when it is not there."""
    var b = Span[UInt8](msg.body)
    var n = len(b)
    var off = 0
    while off < n:
        var field_type = b[off]
        off += 1
        if field_type == UInt8(0):
            break
        var val = List[UInt8]()
        while off < n and b[off] != UInt8(0):
            val.append(b[off])
            off += 1
        off += 1
        if field_type == key:
            return owned_utf8_string(val)
    return String("")


def pg_refusal_text(msg: BackendMessage) -> String:
    """The text a server's ErrorResponse is raised as on the COPY path:
    `PgError[<severity> <sqlstate>]`, then ` constraint=<n>` when the `n`
    field is set and ` column=<c>` when the `c` field is set. Never the `M`,
    `D`, `H` or `W` fields, which can hold a row's values."""
    var ef = parse_error_fields(msg)
    var s = String("PgError[") + ef.severity + " " + ef.sqlstate + "]"
    var constraint = _error_field(msg, UInt8(ord("n")))
    if len(constraint.as_bytes()) > 0:
        s += " constraint=" + constraint
    var column = _error_field(msg, UInt8(ord("c")))
    if len(column.as_bytes()) > 0:
        s += " column=" + column
    return s^


# =============================================================================
# The session
# =============================================================================
def _read_to_ready[
    RT: Runtime,
](
    mut conn: PgConnection,
    mut reactor: Reactor[RT.Sink],
    mut refusal: String,
    mut tag: String,
) raises:
    """Read messages up to ReadyForQuery. The text of the first ErrorResponse
    goes in `refusal` and the tag of the last CommandComplete in `tag`; every
    other message is dropped."""
    for _ in range(_MAX_MESSAGES):
        var m = conn.read_message[RT](reactor)
        if m.msg_type == MSG_READY:
            return
        if m.msg_type == MSG_ERROR:
            if len(refusal.as_bytes()) == 0:
                refusal = pg_refusal_text(m)
        elif m.msg_type == MSG_CMD_COMPLETE:
            tag = command_tag(m)
    raise Error("PgConnection: did not reach ReadyForQuery")


def pg_copy_in_start[
    RT: Runtime,
](
    mut conn: PgConnection, mut reactor: Reactor[RT.Sink], sql: String
) raises:
    """Send `sql`, a `COPY ... FROM STDIN (FORMAT binary)`, as a simple Query
    and read the answer. A CopyInResponse in binary format is answered with
    the 19-byte binary COPY header as one CopyData, and the COPY is open. A
    CopyInResponse in text format is `STORAGE_MALFORMED`, after a CopyFail and
    ReadyForQuery. An ErrorResponse is raised as `pg_refusal_text`, after
    ReadyForQuery. Any other answer (rows, CommandComplete) is
    `STORAGE_MALFORMED` ("the server did not start a COPY"), after
    ReadyForQuery."""
    var query = encode_query(sql)
    conn.send_bytes[RT](reactor, Span[UInt8](query))
    for _ in range(_MAX_MESSAGES):
        var m = conn.read_message[RT](reactor)
        if m.msg_type == MSG_NOTICE or m.msg_type == MSG_PARAM_STATUS:
            continue
        var refusal = String("")
        var tag = String("")
        if m.msg_type == MSG_COPY_IN:
            if len(m.body) > 0 and m.body[0] == UInt8(1):
                var header = _copy_header()
                var framed = _copy_data(Span[UInt8](header))
                conn.send_bytes[RT](reactor, Span[UInt8](framed))
                return
            var fail = _copy_fail(String("komira writes binary COPY only"))
            conn.send_bytes[RT](reactor, Span[UInt8](fail))
            _read_to_ready[RT](conn, reactor, refusal, tag)
            raise Error(
                conn.site().message(
                    STORAGE_MALFORMED,
                    "write",
                    "",
                    "the server answered the COPY in text format",
                )
            )
        if m.msg_type == MSG_ERROR:
            refusal = pg_refusal_text(m)
            var rest = String("")
            _read_to_ready[RT](conn, reactor, rest, tag)
            raise Error(refusal)
        _read_to_ready[RT](conn, reactor, refusal, tag)
        raise Error(
            conn.site().message(
                STORAGE_MALFORMED,
                "write",
                "",
                "the server did not start a COPY",
            )
        )
    raise Error("PgConnection: did not reach ReadyForQuery")


def pg_copy_in_send[
    RT: Runtime,
](
    mut conn: PgConnection,
    mut reactor: Reactor[RT.Sink],
    mut rows: PgCopyRows,
) raises:
    """Send the tuples of `rows` (`take`n out of it) as one CopyData; nothing
    when there are none."""
    if rows.byte_length() == 0:
        return
    var data = rows.take()
    var framed = _copy_data(Span[UInt8](data))
    conn.send_bytes[RT](reactor, Span[UInt8](framed))


def pg_copy_in_finish[
    RT: Runtime,
](mut conn: PgConnection, mut reactor: Reactor[RT.Sink]) raises -> Int:
    """Send the trailer (Int16 -1) as a CopyData and CopyDone, then read on to
    ReadyForQuery. CommandComplete `COPY <n>` gives `n`. An ErrorResponse is
    raised as `pg_refusal_text`, after ReadyForQuery."""
    var trailer = List[UInt8]()
    put_i16_be(trailer, -1)
    var msg = _copy_data(Span[UInt8](trailer))
    msg.append(UInt8(ord("c")))
    put_i32_be(msg, 4)
    conn.send_bytes[RT](reactor, Span[UInt8](msg))
    var refusal = String("")
    var tag = String("")
    _read_to_ready[RT](conn, reactor, refusal, tag)
    if len(refusal.as_bytes()) > 0:
        raise Error(refusal)
    return Int(rows_affected_from_tag(tag))


def pg_copy_in_abort[
    RT: Runtime,
](
    mut conn: PgConnection, mut reactor: Reactor[RT.Sink], reason: String
) raises:
    """Send CopyFail with `reason` (komira's own text, never a row value) and
    read on to ReadyForQuery, dropping the ErrorResponse the server answers
    it with."""
    var fail = _copy_fail(reason)
    conn.send_bytes[RT](reactor, Span[UInt8](fail))
    var refusal = String("")
    var tag = String("")
    _read_to_ready[RT](conn, reactor, refusal, tag)
