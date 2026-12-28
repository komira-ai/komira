"""db_postgres.wire: PgCopyFrame, the binary COPY framing cursor, fed the
bytes a server sends for `COPY (...) TO STDOUT (FORMAT binary)`.

The fixtures are written here from typed values, one encoder per OID from
its `*send` layout, framed in CopyOutResponse, CopyData, CopyDone,
CommandComplete and ReadyForQuery. No socket is involved: the frame is
recv-source agnostic, and the op feeds it the same bytes off a TLS session
(test_pg_copy_op).

What each test holds:

  1. A row of every mapped type and a row of NULLs decode to their values;
     a notice and a parameter status inside the COPY are skipped; a getter
     of the wrong kind, a cell out of range and a NULL cell name the cell.
  2. The same answer fed one byte at a time, with the COPY stream cut into
     3-byte CopyData messages, decodes to the same rows.
  3. Five rows in batches of two arrive as two full batches, then the last
     row with ReadyForQuery; a batch size of 0 is read as 1. A COPY of
     about 100 KB in one CopyData, read past the point where the frame
     drops what it has read, gives every row.
  4. A header flag in bits 16 to 31 is refused by name, naming the lowest
     set bit; flags in bits 0 to 15 and a header extension are skipped.
  5. Malformed COPY bytes are refused as STORAGE_MALFORMED and end the frame
     fatally: a wrong signature, a negative extension length, a tuple with
     the wrong field count, a field length below -1, CopyDone before the
     trailer, data after the trailer.
  6. A CopyOutResponse that is too short, text-format, or for another column
     count is refused; a message the COPY flow does not have is refused.
  7. An ErrorResponse, before or during the COPY, reads on to ReadyForQuery
     and ends the frame with its SQLSTATE, not fatally.
  8. A value its column's type cannot hold is refused naming the column,
     fatally; a `require` site names its TLS mode; a transport failure
     reads "the connection ended mid-COPY".
  9. A `char(n)` (bpchar) value reads without its trailing spaces, as
     DuckDB's postgres extension reads it: spaces inside the value, a
     trailing tab and a non-ASCII letter stay, a value of spaces reads as
     the empty string, and a varchar or text value keeps its trailing spaces.
"""

from std.math import isnan
from std.testing import assert_equal, assert_false, assert_true

from db_postgres.wire.pg_binary import put_i64_be
from db_postgres.wire.pg_config import PgSite, PgTlsMode
from db_postgres.wire.pg_copy_frame import (
    PgCopyBatch,
    PgCopyFrame,
    PG_COPY_BATCH,
    PG_COPY_ERR,
    PG_COPY_PENDING,
    PG_COPY_READY,
)
from db_postgres.wire.pg_copy_types import I128, PgCopyColumn, pg_copy_columns
from db_postgres.wire.pgwire import ColumnDesc, put_i16_be, put_i32_be

comptime LOC = "postgres://db.example.com:5432/crm"


# -----------------------------------------------------------------------------
# Messages
# -----------------------------------------------------------------------------
def _ascii(mut out: List[UInt8], s: String):
    for c in s.as_bytes():
        out.append(c)


def _msg(mut out: List[UInt8], t: String, body: List[UInt8]):
    out.append(t.as_bytes()[0])
    put_i32_be(out, Int32(len(body) + 4))
    for b in body:
        out.append(b)


def _copy_out(mut out: List[UInt8], fmt: UInt8, ncols: Int):
    var b = List[UInt8]()
    b.append(fmt)
    put_i16_be(b, Int16(ncols))
    for _ in range(ncols):
        put_i16_be(b, Int16(Int(fmt)))
    _msg(out, "H", b)


def _cstr_body(s: String) -> List[UInt8]:
    var b = List[UInt8]()
    _ascii(b, s)
    b.append(0)
    return b^


def _tail(mut out: List[UInt8]):
    """CopyDone, CommandComplete, ReadyForQuery."""
    _msg(out, "c", List[UInt8]())
    _msg(out, "C", _cstr_body("COPY 1"))
    var z: List[UInt8] = [UInt8(ord("I"))]
    _msg(out, "Z", z)


def _error(mut out: List[UInt8], sqlstate: String):
    var b = List[UInt8]()
    b.append(UInt8(ord("S")))
    _ascii(b, "ERROR")
    b.append(0)
    b.append(UInt8(ord("C")))
    _ascii(b, sqlstate)
    b.append(0)
    b.append(UInt8(ord("M")))
    _ascii(b, "canceling statement due to user request")
    b.append(0)
    b.append(0)
    _msg(out, "E", b)


def _ready(mut out: List[UInt8]):
    var z: List[UInt8] = [UInt8(ord("I"))]
    _msg(out, "Z", z)


# -----------------------------------------------------------------------------
# The COPY stream
# -----------------------------------------------------------------------------
def _header(flags: UInt32, ext: Int) -> List[UInt8]:
    var b: List[UInt8] = [
        0x50, 0x47, 0x43, 0x4F, 0x50, 0x59, 0x0A, 0xFF, 0x0D, 0x0A, 0x00
    ]
    put_i32_be(b, Int32(Int(flags)))
    put_i32_be(b, Int32(ext))
    for i in range(max(ext, 0)):
        b.append(UInt8(i))
    return b^


def _tuple(mut out: List[UInt8], nfields: Int):
    put_i16_be(out, Int16(nfields))


def _null(mut out: List[UInt8]):
    put_i32_be(out, -1)


def _field(mut out: List[UInt8], body: List[UInt8]):
    put_i32_be(out, Int32(len(body)))
    for b in body:
        out.append(b)


def _trailer(mut out: List[UInt8]):
    put_i16_be(out, -1)


# One encoder per OID, from its `*send` layout.
def _enc_bool(v: Bool) -> List[UInt8]:
    var b: List[UInt8] = [UInt8(1) if v else UInt8(0)]
    return b^


def _enc_i16(v: Int16) -> List[UInt8]:
    var b = List[UInt8]()
    put_i16_be(b, v)
    return b^


def _enc_i32(v: Int32) -> List[UInt8]:
    var b = List[UInt8]()
    put_i32_be(b, v)
    return b^


def _enc_i64(v: Int64) -> List[UInt8]:
    var b = List[UInt8]()
    put_i64_be(b, v)
    return b^


def _enc_text(s: String) -> List[UInt8]:
    var b = List[UInt8]()
    for c in s.as_bytes():
        b.append(c)
    return b^


def _enc_numeric(sign: Int, weight: Int, dscale: Int, digits: List[Int]) -> List[UInt8]:
    var b = List[UInt8]()
    put_i16_be(b, Int16(len(digits)))
    put_i16_be(b, Int16(weight))
    put_i16_be(b, Int16(sign))
    put_i16_be(b, Int16(dscale))
    for d in digits:
        put_i16_be(b, Int16(d))
    return b^


def _site() -> PgSite:
    return PgSite.of(
        String("db.example.com"), UInt16(5432), String("crm"), PgTlsMode.verify_full()
    )


def _cols(oids: List[UInt32], typmods: List[Int32]) raises -> List[PgCopyColumn]:
    var d = List[ColumnDesc]()
    for i in range(len(oids)):
        d.append(ColumnDesc("c" + String(i), oids[i], Int16(1), typmods[i]))
    return pg_copy_columns(d, _site())


def _int4_cols(n: Int) raises -> List[PgCopyColumn]:
    var oids = List[UInt32]()
    var mods = List[Int32]()
    for _ in range(n):
        oids.append(23)
        mods.append(-1)
    return _cols(oids, mods)


def _copy_data(mut out: List[UInt8], stream: List[UInt8], chunk: Int):
    """The COPY stream in CopyData messages of at most `chunk` bytes."""
    var i = 0
    while i < len(stream):
        var b = List[UInt8]()
        for j in range(i, min(i + chunk, len(stream))):
            b.append(stream[j])
        _msg(out, "d", b)
        i += chunk


def _answer(stream: List[UInt8], ncols: Int) -> List[UInt8]:
    """A whole answer: CopyOutResponse, the stream in one CopyData, the
    tail."""
    var out = List[UInt8]()
    _copy_out(out, 1, ncols)
    _copy_data(out, stream, len(stream) + 1)
    _tail(out)
    return out^


def _drain_all(mut frame: PgCopyFrame, bytes: List[UInt8]) -> UInt8:
    frame.feed(bytes)
    return frame.drain()


def _int_rows(n: Int, ncols: Int) -> List[UInt8]:
    """A header, `n` tuples of `ncols` integers (row r, column c holds
    10 * r + c), the trailer."""
    var s = _header(0, 0)
    for r in range(n):
        _tuple(s, ncols)
        for c in range(ncols):
            _field(s, _enc_i32(Int32(10 * r + c)))
    _trailer(s)
    return s^


def _raised(var frame: PgCopyFrame, bytes: List[UInt8]) -> String:
    """Feed `bytes`; the frame must end in ERR. Returns its text, prefixed
    with "fatal " when the frame says the connection is done for."""
    var st = _drain_all(frame, bytes)
    if st != PG_COPY_ERR:
        return "state " + String(Int(st))
    var prefix = String("fatal ") if frame.is_fatal() else String("")
    return prefix + frame.err_text()


# =============================================================================
# 1. Every type, and a row of NULLs
# =============================================================================
def _every_type_cols() raises -> List[PgCopyColumn]:
    var oids: List[UInt32] = [
        16, 21, 23, 20, 700, 701, 1700, 1700, 25, 1043, 1042, 19, 17, 1082,
        1083, 1114, 1184,
    ]
    var mods: List[Int32] = [
        -1, -1, -1, -1, -1, -1, Int32(((10 << 16) | 2) + 4), -1, -1, -1, -1,
        -1, -1, -1, -1, -1, -1,
    ]
    return _cols(oids, mods)


def _every_type_stream() -> List[UInt8]:
    var s = _header(0, 0)
    _tuple(s, 17)
    _field(s, _enc_bool(True))
    _field(s, _enc_i16(-32768))
    _field(s, _enc_i32(Int32.MAX))
    _field(s, _enc_i64(Int64.MIN))
    _field(s, _enc_i32(0x3FC00000))  # real 1.5
    _field(s, _enc_i64(0x7FF8000000000000))  # double NaN
    _field(s, _enc_numeric(0x4000, 1, 2, [1, 2345, 6700]))  # -12345.67
    _field(s, _enc_numeric(0, 0, 1, [2, 5000]))  # 2.5
    _field(s, _enc_text("héllo"))
    _field(s, _enc_text(""))
    _field(s, _enc_text("ab  "))
    _field(s, _enc_text("pg_class"))
    var raw: List[UInt8] = [0, 255, 16]
    _field(s, raw)
    _field(s, _enc_i32(0))  # 2000-01-01
    _field(s, _enc_i64(3723000001))  # 01:02:03.000001
    _field(s, _enc_i64(1))  # 2000-01-01 00:00:00.000001
    _field(s, _enc_i64(-946684800000000))  # 1970-01-01 UTC
    _tuple(s, 17)
    for _ in range(17):
        _null(s)
    _trailer(s)
    return s^


def test_every_type_and_a_row_of_nulls() raises:
    var cols = _every_type_cols()
    var frame = PgCopyFrame(cols^, _site(), 100)
    var stream = _every_type_stream()
    var out = List[UInt8]()
    _msg(out, "N", _cstr_body("SNOTICE"))
    _copy_out(out, 1, 17)
    _msg(out, "S", _cstr_body("client_encoding"))
    _copy_data(out, stream, len(stream) + 1)
    _tail(out)
    assert_equal(_drain_all(frame, out), PG_COPY_READY)
    assert_equal(frame.drain(), PG_COPY_READY, "a done frame stays done")
    var b = frame.take_batch()
    assert_equal(b.row_count(), 2)
    assert_equal(b.column_count(), 17)
    assert_equal(b.get_int64(0, 0), 1)
    assert_equal(b.get_int64(0, 1), -32768)
    assert_equal(b.get_int64(0, 2), Int64(Int32.MAX))
    assert_equal(b.get_int64(0, 3), Int64.MIN)
    assert_equal(b.get_float64(0, 4), 1.5)
    assert_true(isnan(b.get_float64(0, 5)))
    assert_equal(b.get_decimal(0, 6), I128(-1234567))
    assert_equal(b.get_float64(0, 7), 2.5)
    assert_equal(b.get_text(0, 8), "héllo")
    assert_equal(b.get_text(0, 9), "")
    assert_equal(b.get_text(0, 10), "ab")
    assert_equal(b.get_text(0, 11), "pg_class")
    var got = b.get_bytes(0, 12)
    assert_equal(len(got), 3)
    assert_equal(got[1], 255)
    assert_equal(b.get_int64(0, 13), 10957)
    assert_equal(b.get_int64(0, 14), 3723000001)
    assert_equal(b.get_int64(0, 15), 946684800000001)
    assert_equal(b.get_int64(0, 16), 0)
    for c in range(17):
        assert_false(b.is_null(0, c))
        assert_true(b.is_null(1, c), "row 1 column " + String(c))

    var raised = String("")
    try:
        _ = b.get_int64(0, 4)
    except e:
        raised = String(e)
    assert_equal(raised, "PgCopyBatch: cell (0, 4) holds a float, not an integer")
    raised = String("")
    try:
        _ = b.get_float64(0, 6)
    except e:
        raised = String(e)
    assert_equal(raised, "PgCopyBatch: cell (0, 6) holds a decimal, not a float")
    raised = String("")
    try:
        _ = b.get_decimal(0, 8)
    except e:
        raised = String(e)
    assert_equal(raised, "PgCopyBatch: cell (0, 8) holds bytes, not a decimal")
    raised = String("")
    try:
        _ = b.get_bytes(1, 8)
    except e:
        raised = String(e)
    assert_equal(raised, "PgCopyBatch: cell (1, 8) holds NULL, not bytes")
    raised = String("")
    try:
        _ = b.get_text(0, 0)
    except e:
        raised = String(e)
    assert_equal(raised, "PgCopyBatch: cell (0, 0) holds an integer, not bytes")
    for rc in [(2, 0), (0, 17), (-1, 0), (0, -1)]:
        raised = String("")
        try:
            _ = b.is_null(rc[0], rc[1])
        except e:
            raised = String(e)
        assert_equal(
            raised,
            "PgCopyBatch: no cell ("
            + String(rc[0])
            + ", "
            + String(rc[1])
            + ") in 2 rows of 17 columns",
        )
    assert_equal(PgCopyBatch(0).row_count(), 0)
    print("  ok: every type and a row of NULLs")


# =============================================================================
# 2. One byte at a time
# =============================================================================
def test_one_byte_at_a_time() raises:
    var cols = _every_type_cols()
    var frame = PgCopyFrame(cols^, _site(), 100)
    var stream = _every_type_stream()
    var out = List[UInt8]()
    _copy_out(out, 1, 17)
    _copy_data(out, stream, 3)
    _tail(out)
    var st = PG_COPY_PENDING
    for i in range(len(out)):
        assert_equal(st, PG_COPY_PENDING, "pending before byte " + String(i))
        var one: List[UInt8] = [out[i]]
        frame.feed(one)
        st = frame.drain()
    assert_equal(st, PG_COPY_READY)
    var b = frame.take_batch()
    assert_equal(b.row_count(), 2)
    assert_equal(b.get_decimal(0, 6), I128(-1234567))
    assert_equal(b.get_text(0, 8), "héllo")
    assert_equal(b.get_int64(0, 16), 0)
    assert_true(b.is_null(1, 16))
    print("  ok: one byte at a time, the stream in 3-byte CopyData")


# =============================================================================
# 3. Batches
# =============================================================================
def test_batches_of_two() raises:
    var frame = PgCopyFrame(_int4_cols(2), _site(), 2)
    assert_equal(_drain_all(frame, _answer(_int_rows(5, 2), 2)), PG_COPY_BATCH)
    var b1 = frame.take_batch()
    assert_equal(b1.row_count(), 2)
    assert_equal(b1.get_int64(1, 1), 11)
    assert_equal(frame.drain(), PG_COPY_BATCH)
    var b2 = frame.take_batch()
    assert_equal(b2.get_int64(0, 0), 20)
    assert_equal(b2.get_int64(1, 1), 31)
    assert_equal(frame.drain(), PG_COPY_READY)
    var b3 = frame.take_batch()
    assert_equal(b3.row_count(), 1)
    assert_equal(b3.get_int64(0, 1), 41)

    var ones = PgCopyFrame(_int4_cols(1), _site(), 0)
    assert_equal(_drain_all(ones, _answer(_int_rows(2, 1), 1)), PG_COPY_BATCH)
    assert_equal(ones.take_batch().row_count(), 1)
    assert_equal(ones.drain(), PG_COPY_BATCH)
    assert_equal(ones.take_batch().get_int64(0, 0), 10)
    assert_equal(ones.drain(), PG_COPY_READY)
    assert_equal(ones.take_batch().row_count(), 0)
    print("  ok: batches of two, and a batch size of 0 read as 1")


def test_a_long_copy_reads_through() raises:
    # 10000 rows of one integer: one CopyData of about 100 KB, past the
    # point where the frame drops the bytes it has read from its buffers.
    var frame = PgCopyFrame(_int4_cols(1), _site(), 20000)
    assert_equal(_drain_all(frame, _answer(_int_rows(10000, 1), 1)), PG_COPY_READY)
    var b = frame.take_batch()
    assert_equal(b.row_count(), 10000)
    assert_equal(b.get_int64(0, 0), 0)
    assert_equal(b.get_int64(6600, 0), 66000)
    assert_equal(b.get_int64(9999, 0), 99990)
    print("  ok: a COPY of about 100 KB in one CopyData reads through")


# =============================================================================
# 4. Header flags and extension
# =============================================================================
def test_critical_header_flag_is_refused() raises:
    for bit in [16, 31]:
        var s = _header(UInt32(1) << UInt32(bit), 0)
        _trailer(s)
        assert_equal(
            _raised(PgCopyFrame(_int4_cols(1), _site(), 10), _answer(s, 1)),
            "fatal DATABASE_PROTOCOL_UNSUPPORTED: copy "
            + LOC
            + ": the COPY header sets critical flag bit "
            + String(bit),
        )
    var both = _header(UInt32(0x00030000), 0)
    assert_equal(
        _raised(PgCopyFrame(_int4_cols(1), _site(), 10), _answer(both, 1)),
        "fatal DATABASE_PROTOCOL_UNSUPPORTED: copy "
        + LOC
        + ": the COPY header sets critical flag bit 16",
    )
    print("  ok: a critical header flag is refused, naming its bit")


def test_low_flags_and_extension_are_skipped() raises:
    var s = _header(UInt32(0x0000FFFF), 5)
    _tuple(s, 1)
    _field(s, _enc_i32(7))
    _trailer(s)
    var frame = PgCopyFrame(_int4_cols(1), _site(), 10)
    assert_equal(_drain_all(frame, _answer(s, 1)), PG_COPY_READY)
    assert_equal(frame.take_batch().get_int64(0, 0), 7)
    # The same stream in 3-byte CopyData: the header waits for the whole
    # extension before the first tuple is read.
    var out = List[UInt8]()
    _copy_out(out, 1, 1)
    _copy_data(out, s, 3)
    _tail(out)
    var cut = PgCopyFrame(_int4_cols(1), _site(), 10)
    var st = PG_COPY_PENDING
    for i in range(len(out)):
        assert_equal(st, PG_COPY_PENDING, "pending before byte " + String(i))
        var one: List[UInt8] = [out[i]]
        cut.feed(one)
        st = cut.drain()
    assert_equal(st, PG_COPY_READY)
    assert_equal(cut.take_batch().get_int64(0, 0), 7)
    print("  ok: flags 0 to 15 and a header extension are skipped")


# =============================================================================
# 5. Malformed COPY bytes
# =============================================================================
def _malformed(reason: String) -> String:
    return "fatal STORAGE_MALFORMED: copy " + LOC + ": " + reason


def test_malformed_copy_bytes() raises:
    var sig = _header(0, 0)
    sig[6] = 0x0D
    _trailer(sig)
    assert_equal(
        _raised(PgCopyFrame(_int4_cols(1), _site(), 10), _answer(sig, 1)),
        _malformed("the COPY does not start with the binary COPY signature"),
    )

    var ext = _header(0, -3)
    _trailer(ext)
    assert_equal(
        _raised(PgCopyFrame(_int4_cols(1), _site(), 10), _answer(ext, 1)),
        _malformed("the COPY header extension length is -3"),
    )

    var count = _header(0, 0)
    _tuple(count, 3)
    for _ in range(3):
        _field(count, _enc_i32(1))
    _trailer(count)
    assert_equal(
        _raised(PgCopyFrame(_int4_cols(2), _site(), 10), _answer(count, 2)),
        _malformed("a tuple has 3 fields where the COPY has 2 columns"),
    )

    var flen = _header(0, 0)
    _tuple(flen, 1)
    put_i32_be(flen, -2)
    _trailer(flen)
    assert_equal(
        _raised(PgCopyFrame(_int4_cols(1), _site(), 10), _answer(flen, 1)),
        _malformed("a field length of -2"),
    )

    var no_trailer = _header(0, 0)
    assert_equal(
        _raised(PgCopyFrame(_int4_cols(1), _site(), 10), _answer(no_trailer, 1)),
        _malformed("the COPY ended without its trailer"),
    )

    var after = _header(0, 0)
    _trailer(after)
    after.append(0)
    assert_equal(
        _raised(PgCopyFrame(_int4_cols(1), _site(), 10), _answer(after, 1)),
        _malformed("data after the COPY trailer"),
    )
    print("  ok: malformed COPY bytes refused, fatally")


# =============================================================================
# 6. CopyOutResponse and the message flow
# =============================================================================
def test_copy_out_response_and_message_flow() raises:
    var short = List[UInt8]()
    var two: List[UInt8] = [1, 0]
    _msg(short, "H", two)
    assert_equal(
        _raised(PgCopyFrame(_int4_cols(1), _site(), 10), short),
        _malformed("a CopyOutResponse under 3 bytes"),
    )
    var text = List[UInt8]()
    _copy_out(text, 0, 1)
    assert_equal(
        _raised(PgCopyFrame(_int4_cols(1), _site(), 10), text),
        _malformed("the server answered a text-format COPY"),
    )
    var cols = List[UInt8]()
    _copy_out(cols, 1, 3)
    assert_equal(
        _raised(PgCopyFrame(_int4_cols(2), _site(), 10), cols),
        _malformed("the COPY has 3 columns where 2 were described"),
    )
    var row_desc = List[UInt8]()
    _msg(row_desc, "T", _enc_i16(0))
    assert_equal(
        _raised(PgCopyFrame(_int4_cols(1), _site(), 10), row_desc),
        _malformed("unexpected message 'T'"),
    )
    var early_ready = List[UInt8]()
    _copy_out(early_ready, 1, 1)
    _ready(early_ready)
    assert_equal(
        _raised(PgCopyFrame(_int4_cols(1), _site(), 10), early_ready),
        _malformed("unexpected message 'Z'"),
    )
    print("  ok: CopyOutResponse checked; a stray message refused")


# =============================================================================
# 7. ErrorResponse
# =============================================================================
def test_server_error_reads_to_ready() raises:
    var during = List[UInt8]()
    _copy_out(during, 1, 1)
    _copy_data(during, _header(0, 0), 100)
    _error(during, "57014")
    _msg(during, "d", _enc_i16(-1))
    _msg(during, "N", _cstr_body("SNOTICE"))
    var frame = PgCopyFrame(_int4_cols(1), _site(), 10)
    assert_equal(_drain_all(frame, during), PG_COPY_PENDING)
    var z = List[UInt8]()
    _ready(z)
    assert_equal(
        _raised(frame^, z),
        "DATABASE_SERVER_ERROR: copy " + LOC + " sqlstate=57014",
    )

    var before = List[UInt8]()
    _error(before, "42P01")
    _ready(before)
    assert_equal(
        _raised(PgCopyFrame(_int4_cols(1), _site(), 10), before),
        "DATABASE_SERVER_ERROR: copy " + LOC + " sqlstate=42P01",
    )
    print("  ok: an ErrorResponse reads on to ReadyForQuery, not fatally")


# =============================================================================
# 8. Value refusals, the TLS mode, transport failures
# =============================================================================
def test_value_refusal_names_the_column() raises:
    var oids: List[UInt32] = [23, 1082]
    var mods: List[Int32] = [-1, -1]
    var s = _header(0, 0)
    _tuple(s, 2)
    _field(s, _enc_i32(1))
    _field(s, _enc_i32(Int32.MAX))  # date infinity
    _trailer(s)
    assert_equal(
        _raised(PgCopyFrame(_cols(oids, mods), _site(), 10), _answer(s, 2)),
        "fatal DATABASE_VALUE_UNREPRESENTABLE: copy "
        + LOC
        + " column=c1: infinity in a date column",
    )
    var short = _header(0, 0)
    _tuple(short, 2)
    _field(short, _enc_i16(1))
    _null(short)
    _trailer(short)
    assert_equal(
        _raised(PgCopyFrame(_cols(oids, mods), _site(), 10), _answer(short, 2)),
        "fatal STORAGE_MALFORMED: copy "
        + LOC
        + " column=c0: an integer field holds 2 bytes, not 4",
    )
    var req = PgSite.of(
        String("192.0.2.10"), UInt16(6432), String("crm"), PgTlsMode.require()
    )
    var nan = _header(0, 0)
    _tuple(nan, 1)
    _field(nan, _enc_numeric(0xC000, 0, 0, List[Int]()))
    _trailer(nan)
    var num: List[UInt32] = [1700]
    var num_mod: List[Int32] = [Int32(((12 << 16) | 3) + 4)]
    var d = List[ColumnDesc]()
    d.append(ColumnDesc("amount", num[0], Int16(1), num_mod[0]))
    assert_equal(
        _raised(
            PgCopyFrame(pg_copy_columns(d, req), req.copy(), 10), _answer(nan, 1)
        ),
        "fatal DATABASE_VALUE_UNREPRESENTABLE: copy"
        + " postgres://192.0.2.10:6432/crm column=amount tls=require: NaN in a"
        + " numeric column read as DECIMAL(12, 3)",
    )
    var frame = PgCopyFrame(_int4_cols(1), _site(), 10)
    frame.fail_transport()
    assert_equal(frame.state(), PG_COPY_ERR)
    assert_true(frame.is_fatal())
    assert_equal(
        frame.err_text(),
        "DATABASE_TRANSPORT: copy " + LOC + ": the connection ended mid-COPY",
    )
    print("  ok: a value refusal names its column; tls=require; transport")


# =============================================================================
# 9. A char(n) value without its padding
# =============================================================================
def test_a_bpchar_value_reads_without_its_trailing_spaces() raises:
    # Five bpchar columns, then a varchar and a text column of the same bytes.
    var oids: List[UInt32] = [1042, 1042, 1042, 1042, 1042, 1043, 25]
    var mods: List[Int32] = [-1, -1, -1, -1, -1, -1, -1]
    var s = _header(0, 0)
    _tuple(s, 7)
    _field(s, _enc_text("ab  "))
    _field(s, _enc_text("   "))
    _field(s, _enc_text(" a b "))
    _field(s, _enc_text("ab\t "))
    _field(s, _enc_text("é  "))
    _field(s, _enc_text("ab  "))
    _field(s, _enc_text("ab  "))
    _trailer(s)
    var frame = PgCopyFrame(_cols(oids, mods), _site(), 10)
    assert_equal(_drain_all(frame, _answer(s, 7)), PG_COPY_READY)
    var b = frame.take_batch()
    assert_equal(b.row_count(), 1)
    assert_equal(b.get_text(0, 0), "ab")
    assert_equal(b.get_text(0, 1), "")
    assert_false(b.is_null(0, 1), "a value of spaces is the empty string")
    assert_equal(b.get_text(0, 2), " a b")
    assert_equal(b.get_text(0, 3), "ab\t")
    assert_equal(b.get_text(0, 4), "é")
    assert_equal(b.get_text(0, 5), "ab  ")
    assert_equal(b.get_text(0, 6), "ab  ")
    print("  ok: a char(n) value reads without its trailing spaces")


def main() raises:
    print("== db_postgres.wire PgCopyFrame ==")
    test_every_type_and_a_row_of_nulls()
    test_one_byte_at_a_time()
    test_batches_of_two()
    test_a_long_copy_reads_through()
    test_critical_header_flag_is_refused()
    test_low_flags_and_extension_are_skipped()
    test_malformed_copy_bytes()
    test_copy_out_response_and_message_flow()
    test_server_error_reads_to_ready()
    test_value_refusal_names_the_column()
    test_a_bpchar_value_reads_without_its_trailing_spaces()
    print("== PASSED ==")
