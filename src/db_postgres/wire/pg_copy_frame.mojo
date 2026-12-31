# =============================================================================
# db_postgres/wire/pg_copy_frame.mojo — the binary COPY framing cursor
# =============================================================================
#
# `COPY (...) TO STDOUT (FORMAT binary)` answers with CopyOutResponse, then
# CopyData messages carrying the COPY stream, CopyDone, CommandComplete and
# ReadyForQuery. `PgCopyFrame` reads those messages from fed bytes, like
# `PgReadFrame` reads a query's, and decodes the COPY stream into
# `PgCopyBatch`es of at most `batch_rows` rows, so a reader never holds the
# whole result.
#
# The COPY stream is read as one byte stream, whatever CopyData boundaries
# split it (Postgres sends the header, each tuple and the trailer in a
# CopyData of its own, but the frame does not rely on it):
#
#   signature   11 bytes, `PGCOPY\n\377\r\n\0`
#   flags       Int32. Bits 16 to 31 are critical: one set is refused
#               (`DATABASE_PROTOCOL_UNSUPPORTED`), since its meaning is
#               unknown. Bits 0 to 15 are ignored, as the format says.
#   extension   Int32 length, then that many bytes, skipped.
#   tuples      Int16 field count, equal to the column count; per field an
#               Int32 length (-1 for NULL) and that many bytes.
#   trailer     Int16 -1.
#
# Any other byte is `STORAGE_MALFORMED`, and so is a message the COPY flow
# does not have. Those, a critical flag and a value the column's type cannot
# hold end the frame FATALLY: the server is mid-stream, so the connection
# cannot be reused. An ErrorResponse is not fatal: the frame reads on to
# ReadyForQuery, and the connection is ready for its next statement.
#
# PgCopyBatch is flat, one level of heap lists: each cell has a tag and a
# slot in the pool of its kind (Int64, Float64, Int128 or bytes).
# =============================================================================

from db_postgres.wire.pg_config import (
    PgSite,
    DATABASE_PROTOCOL_UNSUPPORTED,
    DATABASE_SERVER_ERROR,
    DATABASE_TRANSPORT,
    STORAGE_MALFORMED,
)
from db_postgres.wire.pg_copy_types import (
    I128,
    PgCopyColumn,
    OID_BPCHAR,
    OID_NUMERIC,
    PG_COL_BOOLEAN,
    PG_COL_SMALLINT,
    PG_COL_INTEGER,
    PG_COL_BIGINT,
    PG_COL_FLOAT,
    PG_COL_DOUBLE,
    PG_COL_DECIMAL,
    PG_COL_DATE,
    PG_COL_TIME,
    PG_COL_TIMESTAMP,
    PG_COL_TIMESTAMPTZ,
    decode_bool_copy,
    decode_date_copy,
    decode_float4_copy,
    decode_float8_copy,
    decode_int2_copy,
    decode_int4_copy,
    decode_int8_copy,
    decode_numeric_decimal,
    decode_numeric_double,
    decode_time_copy,
    decode_timestamp_copy,
)
from db_postgres.wire.pgwire import (
    BackendMessage,
    first_message_byte_len,
    parse_error_fields,
    parse_one_message,
    read_i16_be,
    read_i32_be,
    MSG_CMD_COMPLETE,
    MSG_COPY_DATA,
    MSG_COPY_DONE,
    MSG_COPY_OUT,
    MSG_ERROR,
    MSG_NOTICE,
    MSG_PARAM_STATUS,
    MSG_READY,
)

# What a frame's `drain` (and the op's `start` / `poll`) returns.
comptime PG_COPY_PENDING: UInt8 = 0  # needs more bytes
comptime PG_COPY_READY: UInt8 = 1  # ReadyForQuery after the COPY: done
comptime PG_COPY_ERR: UInt8 = 2  # refused; err_text says why
comptime PG_COPY_BATCH: UInt8 = 3  # a full batch waits for take_batch

# The cell tags of a PgCopyBatch.
comptime _CELL_NULL: UInt8 = 0
comptime _CELL_INT: UInt8 = 1
comptime _CELL_FLOAT: UInt8 = 2
comptime _CELL_DECIMAL: UInt8 = 3
comptime _CELL_BYTES: UInt8 = 4

# Where the frame is in the COPY flow.
comptime _AWAIT_COPY_OUT: UInt8 = 0
comptime _AWAIT_HEADER: UInt8 = 1
comptime _IN_TUPLES: UInt8 = 2
comptime _AFTER_TRAILER: UInt8 = 3
comptime _AFTER_COPY_DONE: UInt8 = 4
comptime _AFTER_SERVER_ERROR: UInt8 = 5

comptime _SIGNATURE_LEN: Int = 11
comptime _HEADER_FIXED_LEN: Int = 19  # signature, flags, extension length
# A buffer's consumed prefix is dropped once it passes this many bytes, so a
# long COPY never keeps what it has read (as PgReadFrame does).
comptime _COMPACT_AT: Int = 65536


def _tail(buf: List[UInt8], pos: Int) -> List[UInt8]:
    """The bytes of `buf` from `pos` on."""
    var out = List[UInt8](capacity=len(buf) - pos)
    for i in range(pos, len(buf)):
        out.append(buf[i])
    return out^


def _signature() -> List[UInt8]:
    var sig: List[UInt8] = [
        0x50, 0x47, 0x43, 0x4F, 0x50, 0x59, 0x0A, 0xFF, 0x0D, 0x0A, 0x00
    ]
    return sig^


# =============================================================================
# PgCopyBatch
# =============================================================================
struct PgCopyBatch(Movable):
    """Decoded rows of a COPY, row by row. A cell is NULL or holds one value:
    an Int64 (BOOLEAN as 0 or 1, SMALLINT, INTEGER, BIGINT, DATE as days and
    TIME, TIMESTAMP and TIMESTAMPTZ as microseconds from 1970-01-01 or
    midnight), a Float64 (FLOAT, widened exactly, and DOUBLE), an Int128
    (DECIMAL's unscaled value) or bytes (VARCHAR as UTF-8, BLOB)."""

    var _ncols: Int
    var _tags: List[UInt8]
    var _slots: List[Int]
    var _ints: List[Int64]
    var _floats: List[Float64]
    var _decimals: List[I128]
    var _bytes: List[UInt8]
    var _ends: List[Int]

    def __init__(out self, ncols: Int):
        self._ncols = ncols
        self._tags = List[UInt8]()
        self._slots = List[Int]()
        self._ints = List[Int64]()
        self._floats = List[Float64]()
        self._decimals = List[I128]()
        self._bytes = List[UInt8]()
        self._ends = List[Int]()

    def column_count(self) -> Int:
        return self._ncols

    def row_count(self) -> Int:
        if self._ncols == 0:
            return 0
        return len(self._tags) // self._ncols

    def _index(self, row: Int, col: Int) raises -> Int:
        """Where cell (row, col) is in the cell lists."""
        if row < 0 or row >= self.row_count() or col < 0 or col >= self._ncols:
            raise Error(
                "PgCopyBatch: no cell ("
                + String(row)
                + ", "
                + String(col)
                + ") in "
                + String(self.row_count())
                + " rows of "
                + String(self._ncols)
                + " columns"
            )
        return row * self._ncols + col

    def _cell(self, row: Int, col: Int, tag: UInt8) raises -> Int:
        """The slot of cell (row, col), which must hold `tag`."""
        var i = self._index(row, col)
        if self._tags[i] != tag:
            raise Error(
                "PgCopyBatch: cell ("
                + String(row)
                + ", "
                + String(col)
                + ") holds "
                + _tag_name(self._tags[i])
                + ", not "
                + _tag_name(tag)
            )
        return self._slots[i]

    def is_null(self, row: Int, col: Int) raises -> Bool:
        return self._tags[self._index(row, col)] == _CELL_NULL

    def get_int64(self, row: Int, col: Int) raises -> Int64:
        return self._ints[self._cell(row, col, _CELL_INT)]

    def get_float64(self, row: Int, col: Int) raises -> Float64:
        return self._floats[self._cell(row, col, _CELL_FLOAT)]

    def get_decimal(self, row: Int, col: Int) raises -> I128:
        """A DECIMAL cell's unscaled value (the number times 10^scale)."""
        return self._decimals[self._cell(row, col, _CELL_DECIMAL)]

    def get_bytes(self, row: Int, col: Int) raises -> List[UInt8]:
        var slot = self._cell(row, col, _CELL_BYTES)
        var start = Int(0) if slot == 0 else self._ends[slot - 1]
        var out = List[UInt8]()
        for i in range(start, self._ends[slot]):
            out.append(self._bytes[i])
        return out^

    def get_text(self, row: Int, col: Int) raises -> String:
        """A VARCHAR cell (the session's client encoding is UTF-8)."""
        var b = self.get_bytes(row, col)
        return String(StringSlice(unsafe_from_utf8=Span(b)))

    def _push(mut self, tag: UInt8, slot: Int):
        self._tags.append(tag)
        self._slots.append(slot)

    def push_null(mut self):
        self._push(_CELL_NULL, -1)

    def push_int(mut self, v: Int64):
        self._push(_CELL_INT, len(self._ints))
        self._ints.append(v)

    def push_float(mut self, v: Float64):
        self._push(_CELL_FLOAT, len(self._floats))
        self._floats.append(v)

    def push_decimal(mut self, v: I128):
        self._push(_CELL_DECIMAL, len(self._decimals))
        self._decimals.append(v)

    def push_bytes(mut self, b: Span[UInt8, _]):
        self._push(_CELL_BYTES, len(self._ends))
        for x in b:
            self._bytes.append(x)
        self._ends.append(len(self._bytes))


def _tag_name(tag: UInt8) -> String:
    if tag == _CELL_NULL:
        return String("NULL")
    if tag == _CELL_INT:
        return String("an integer")
    if tag == _CELL_FLOAT:
        return String("a float")
    if tag == _CELL_DECIMAL:
        return String("a decimal")
    return String("bytes")


def _split_code(text: String) -> Tuple[String, String]:
    """`<CODE>: <reason>` from a decoder, as (code, reason)."""
    var b = text.as_bytes()
    var i = text.find(": ").or_else(-1)
    return (
        String(StringSlice(unsafe_from_utf8=b[0:i])),
        String(StringSlice(unsafe_from_utf8=b[i + 2 : len(b)])),
    )


def _type_char(t: UInt8) -> String:
    return "'" + chr(Int(t)) + "'"


# =============================================================================
# PgCopyFrame
# =============================================================================
struct PgCopyFrame(Movable):
    """The recv-source-agnostic reader of one COPY's answer: `feed` it bytes,
    `drain` it for its state. Owns its read buffer, the COPY stream bytes not
    yet decoded, and the batch being filled, as plain value fields."""

    var _rbuf: List[UInt8]
    var _rpos: Int
    var _cbuf: List[UInt8]
    var _cpos: Int
    var _state: UInt8
    var _phase: UInt8
    var _fatal: Bool
    var _err_text: String
    var _columns: List[PgCopyColumn]
    var _site: PgSite
    var _batch_rows: Int
    var _batch: PgCopyBatch

    def __init__(
        out self, var columns: List[PgCopyColumn], var site: PgSite, batch_rows: Int
    ):
        """A frame for a COPY of `columns` (from `pg_copy_columns`), filling
        batches of at most `batch_rows` rows (at least one)."""
        self._rbuf = List[UInt8]()
        self._rpos = 0
        self._cbuf = List[UInt8]()
        self._cpos = 0
        self._state = PG_COPY_PENDING
        self._phase = _AWAIT_COPY_OUT
        self._fatal = False
        self._err_text = String("")
        var n = len(columns)
        self._columns = columns^
        self._site = site^
        self._batch_rows = batch_rows if batch_rows > 0 else Int(1)
        self._batch = PgCopyBatch(n)

    def state(self) -> UInt8:
        return self._state

    def is_fatal(self) -> Bool:
        """True when the frame ended in a way that leaves the connection
        mid-stream: it must be closed, not reused."""
        return self._fatal

    def err_text(self) -> String:
        return self._err_text

    def feed(mut self, bytes: List[UInt8]):
        for i in range(len(bytes)):
            self._rbuf.append(bytes[i])

    def take_batch(mut self) -> PgCopyBatch:
        """The rows decoded so far; the frame goes on with an empty batch."""
        var b = self._batch^
        self._batch = PgCopyBatch(len(self._columns))
        return b^

    def fail(mut self, msg: String):
        """End the frame fatally with `msg` (a transport failure the op
        saw)."""
        self._state = PG_COPY_ERR
        self._fatal = True
        self._err_text = msg

    def fail_transport(mut self):
        """The connection ended (EOF, a reset, a TLS failure) before
        ReadyForQuery."""
        self.fail(
            self._site.message(
                DATABASE_TRANSPORT, "copy", reason="the connection ended mid-COPY"
            )
        )

    def _malformed(self, reason: String) -> Error:
        return Error(self._site.message(STORAGE_MALFORMED, "copy", reason=reason))

    def drain(mut self) -> UInt8:
        """Read every whole message buffered, decoding COPY tuples into the
        batch. Returns PG_COPY_BATCH when the batch is full (take it, then
        drain again: bytes may still be buffered), PG_COPY_PENDING when the
        buffer holds no whole message, or the terminal PG_COPY_READY or
        PG_COPY_ERR."""
        if self._state != PG_COPY_PENDING:
            return self._state
        try:
            return self._drain_messages()
        except e:
            self.fail(String(e))
            return PG_COPY_ERR

    def _drain_messages(mut self) raises -> UInt8:
        var more = True
        while more and self._state == PG_COPY_PENDING:
            if self._decode_tuples():
                return PG_COPY_BATCH
            var consumed = first_message_byte_len(
                Span[UInt8](self._rbuf)[self._rpos : len(self._rbuf)]
            )
            more = consumed > 0
            if more:
                var m = parse_one_message(
                    Span[UInt8](self._rbuf)[self._rpos : len(self._rbuf)]
                )
                self._rpos += consumed
                if self._rpos == len(self._rbuf):
                    self._rbuf = List[UInt8]()
                    self._rpos = 0
                elif self._rpos > _COMPACT_AT:
                    self._rbuf = _tail(self._rbuf, self._rpos)
                    self._rpos = 0
                self._on_message(m)
        return self._state

    def _on_message(mut self, m: BackendMessage) raises:
        var t = m.msg_type
        if t == MSG_NOTICE or t == MSG_PARAM_STATUS:
            return
        if self._phase == _AFTER_SERVER_ERROR:
            if t == MSG_READY:
                self._state = PG_COPY_ERR
            return
        if t == MSG_ERROR:
            var ef = parse_error_fields(m)
            self._err_text = self._site.message(
                DATABASE_SERVER_ERROR, "copy", "sqlstate=" + ef.sqlstate
            )
            self._phase = _AFTER_SERVER_ERROR
            return
        if t == MSG_COPY_OUT and self._phase == _AWAIT_COPY_OUT:
            self._on_copy_out(m)
            return
        var in_copy = (
            self._phase == _AWAIT_HEADER
            or self._phase == _IN_TUPLES
            or self._phase == _AFTER_TRAILER
        )
        if t == MSG_COPY_DATA and in_copy:
            for b in m.body:
                self._cbuf.append(b)
            return
        if t == MSG_COPY_DONE and in_copy:
            if self._phase != _AFTER_TRAILER:
                raise self._malformed("the COPY ended without its trailer")
            self._phase = _AFTER_COPY_DONE
            return
        if t == MSG_CMD_COMPLETE and self._phase == _AFTER_COPY_DONE:
            return
        if t == MSG_READY and self._phase == _AFTER_COPY_DONE:
            self._state = PG_COPY_READY
            return
        raise self._malformed("unexpected message " + _type_char(t))

    def _on_copy_out(mut self, m: BackendMessage) raises:
        """CopyOutResponse: Int8 overall format (1 is binary), Int16 column
        count, an Int16 format per column."""
        var b = Span[UInt8](m.body)
        if len(b) < 3:
            raise self._malformed("a CopyOutResponse under 3 bytes")
        if b[0] != 1:
            raise self._malformed("the server answered a text-format COPY")
        var n = Int(read_i16_be(b, 1))
        if n != len(self._columns):
            raise self._malformed(
                "the COPY has "
                + String(n)
                + " columns where "
                + String(len(self._columns))
                + " were described"
            )
        self._phase = _AWAIT_HEADER

    def _decode_tuples(mut self) raises -> Bool:
        """Decode whole tuples from the COPY bytes into the batch. Returns
        True when the batch is full, False when the bytes buffered hold no
        more whole tuple."""
        var progress = True
        while progress:
            if self._batch.row_count() >= self._batch_rows:
                return True
            var avail = len(self._cbuf) - self._cpos
            if self._phase == _AWAIT_HEADER:
                progress = self._take_header()
            elif self._phase == _IN_TUPLES and avail >= 2:
                var count = Int(read_i16_be(Span[UInt8](self._cbuf), self._cpos))
                if count == -1:
                    self._cpos += 2
                    self._phase = _AFTER_TRAILER
                elif count != len(self._columns):
                    raise self._malformed(
                        "a tuple has "
                        + String(count)
                        + " fields where the COPY has "
                        + String(len(self._columns))
                        + " columns"
                    )
                else:
                    progress = self._take_tuple()
            else:
                if self._phase == _AFTER_TRAILER and avail > 0:
                    raise self._malformed("data after the COPY trailer")
                progress = False
        return False

    def _take_header(mut self) raises -> Bool:
        """Check and skip the header once it is all buffered."""
        var avail = len(self._cbuf) - self._cpos
        if avail < _HEADER_FIXED_LEN:
            return False
        var sig = _signature()
        for i in range(_SIGNATURE_LEN):
            if self._cbuf[self._cpos + i] != sig[i]:
                raise self._malformed(
                    "the COPY does not start with the binary COPY signature"
                )
        var c = Span[UInt8](self._cbuf)
        var flags = UInt32(read_i32_be(c, self._cpos + 11))
        for bit in range(16, 32):
            if ((flags >> UInt32(bit)) & 1) == 1:
                raise Error(
                    self._site.message(
                        DATABASE_PROTOCOL_UNSUPPORTED,
                        "copy",
                        reason="the COPY header sets critical flag bit "
                        + String(bit),
                    )
                )
        var ext = Int(read_i32_be(c, self._cpos + 15))
        if ext < 0:
            raise self._malformed(
                "the COPY header extension length is " + String(ext)
            )
        if avail < _HEADER_FIXED_LEN + ext:
            return False
        self._cpos += _HEADER_FIXED_LEN + ext
        self._phase = _IN_TUPLES
        return True

    def _take_tuple(mut self) raises -> Bool:
        """Decode one tuple once it is all buffered (its field count is
        already checked). Returns False when part of it is still to come."""
        var c = Span[UInt8](self._cbuf)
        var n = len(self._cbuf)
        var off = self._cpos + 2
        var starts = List[Int]()
        var lens = List[Int]()
        for _ in range(len(self._columns)):
            if n - off < 4:
                return False
            var flen = Int(read_i32_be(c, off))
            off += 4
            if flen < -1:
                raise self._malformed("a field length of " + String(flen))
            starts.append(off)
            lens.append(flen)
            if flen > 0:
                if n - off < flen:
                    return False
                off += flen
        for i in range(len(self._columns)):
            if lens[i] == -1:
                self._batch.push_null()
            else:
                # A copy of the field: decoding mutates the frame, so no
                # span of `_cbuf` is held across it.
                var field = List[UInt8](capacity=lens[i])
                for j in range(starts[i], starts[i] + lens[i]):
                    field.append(self._cbuf[j])
                self._decode_field(i, Span[UInt8](field))
        self._cpos = off
        if self._cpos == n:
            self._cbuf = List[UInt8]()
            self._cpos = 0
        elif self._cpos > _COMPACT_AT:
            self._cbuf = _tail(self._cbuf, self._cpos)
            self._cpos = 0
        return True

    def _decode_field(mut self, i: Int, b: Span[UInt8, _]) raises:
        """Decode field `i` by its column's type into the batch, refusing it
        with the column named."""
        var k = self._columns[i].kind
        var oid = self._columns[i].oid
        var precision = self._columns[i].precision
        var scale = self._columns[i].scale
        try:
            if k == PG_COL_BOOLEAN:
                self._batch.push_int(Int64(1) if decode_bool_copy(b) else Int64(0))
            elif k == PG_COL_SMALLINT:
                self._batch.push_int(Int64(decode_int2_copy(b)))
            elif k == PG_COL_INTEGER:
                self._batch.push_int(Int64(decode_int4_copy(b)))
            elif k == PG_COL_BIGINT:
                self._batch.push_int(decode_int8_copy(b))
            elif k == PG_COL_FLOAT:
                self._batch.push_float(Float64(decode_float4_copy(b)))
            elif k == PG_COL_DOUBLE and oid == OID_NUMERIC:
                self._batch.push_float(decode_numeric_double(b))
            elif k == PG_COL_DOUBLE:
                self._batch.push_float(decode_float8_copy(b))
            elif k == PG_COL_DECIMAL:
                self._batch.push_decimal(
                    decode_numeric_decimal(b, precision, scale)
                )
            elif k == PG_COL_DATE:
                self._batch.push_int(Int64(decode_date_copy(b)))
            elif k == PG_COL_TIME:
                self._batch.push_int(decode_time_copy(b))
            elif k == PG_COL_TIMESTAMP:
                self._batch.push_int(decode_timestamp_copy(b, "timestamp"))
            elif k == PG_COL_TIMESTAMPTZ:
                self._batch.push_int(decode_timestamp_copy(b, "timestamptz"))
            elif oid == OID_BPCHAR:
                # A char(n) value without its blank padding, as DuckDB's
                # postgres extension reads it: only the trailing spaces go.
                var n = len(b)
                while n > 0 and b[n - 1] == 0x20:
                    n -= 1
                self._batch.push_bytes(b[:n])
            else:
                self._batch.push_bytes(b)  # VARCHAR, BLOB
        except e:
            var parts = _split_code(String(e))
            raise Error(
                self._site.message(
                    parts[0], "copy", "column=" + self._columns[i].name, parts[1]
                )
            )
