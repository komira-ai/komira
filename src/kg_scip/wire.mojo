# =============================================================================
# wire -- the field walk the SCIP message codecs share.
# =============================================================================
#
# A decoder walks a message that is already cut to its own bytes, so the end
# of the message is the end of the span and nothing reads past it. Each field
# comes back with the offset of its tag and of its end, which is what lets a
# decoder keep a field it does not know as the exact bytes it arrived as.
#
# Every refusal raises an Error whose text begins `SCIP_MALFORMED`, names the
# message and the field, and says what is wrong.

from protobuf import (
    PB_WIRE_FIXED32,
    PB_WIRE_FIXED64,
    PB_WIRE_LEN,
    PB_WIRE_VARINT,
    pb_read_varint,
    pb_wire_type_name,
)

comptime SCIP_MALFORMED: String = "ScipError.MALFORMED"
"""The token every SCIP decode refusal begins with."""


def scip_malformed(var what: String) -> Error:
    """An Error that reads `ScipError.MALFORMED: <what>`."""
    return Error(SCIP_MALFORMED + ": " + what^)


@fieldwise_init
struct WireField(Copyable, Movable, ImplicitlyCopyable):
    """One field of a message.

    Fields:
        number: The field number.
        wire_type: The wire type of its tag.
        value: The value of a VARINT field (0 for the other wire types).
        tag_start: The offset of the field's tag.
        start: The offset of the payload of a LEN field, or of the value.
        end: The offset just past the field.
    """

    var number: Int
    var wire_type: Int
    var value: UInt64
    var tag_start: Int
    var start: Int
    var end: Int


def _varint_at(b: Span[UInt8, _], pos: Int, where: String) raises -> Tuple[UInt64, Int]:
    try:
        var r = pb_read_varint(b, pos)
        return (r.value, r.new_pos)
    except e:
        raise scip_malformed(where + " at byte " + String(pos) + ": " + String(e))


def next_field(b: Span[UInt8, _], pos: Int, message: String) raises -> WireField:
    """The field that starts at `pos` of the message `b` (the whole span).

    Refuses a field number of 0 or above 2^29 - 1, the group wire types (3 and
    4) and the unassigned ones (6 and 7), and a value that runs past the end of
    the message.
    """
    var t = _varint_at(b, pos, message + ": a field tag")
    var key = t[0]
    var number_wide = key >> 3
    var wire_type = Int(key & 7)
    if number_wide == 0 or number_wide > 536870911:
        raise scip_malformed(
            message + ": field number " + String(number_wide) + " at byte " + String(pos) + " is not a field number"
        )
    var number = Int(number_wide)
    var where = message + " field " + String(number)
    var p = t[1]
    if wire_type == PB_WIRE_VARINT:
        var v = _varint_at(b, p, where)
        return WireField(number, wire_type, v[0], pos, p, v[1])
    if wire_type == PB_WIRE_LEN:
        var n = _varint_at(b, p, where + ": a length")
        var s = n[1]
        if n[0] > UInt64(len(b) - s):
            raise scip_malformed(where + ": a length of " + String(n[0]) + " runs past the end of its message")
        return WireField(number, wire_type, 0, pos, s, s + Int(n[0]))
    var width = 0
    if wire_type == PB_WIRE_FIXED64:
        width = 8
    elif wire_type == PB_WIRE_FIXED32:
        width = 4
    else:
        raise scip_malformed(where + ": wire type " + String(wire_type) + " is not one proto3 writes")
    if len(b) - p < width:
        raise scip_malformed(where + ": a fixed-width value runs past the end of its message")
    return WireField(number, wire_type, 0, pos, p, p + width)


def expect_wire(f: WireField, wire_type: Int, message: String) raises:
    """Refuse a known field that arrived with another wire type."""
    if f.wire_type != wire_type:
        raise scip_malformed(
            message
            + " field "
            + String(f.number)
            + " has wire type "
            + pb_wire_type_name(f.wire_type)
            + ", not "
            + pb_wire_type_name(wire_type)
        )


def keep_raw(b: Span[UInt8, _], f: WireField, mut unknown: List[UInt8]):
    """Append the field's bytes, tag included, exactly as they arrived."""
    for i in range(f.tag_start, f.end):
        unknown.append(b[i])


def int32_of(v: UInt64) -> Int32:
    """An `int32` field's value: the low 32 bits of the varint, signed."""
    var low = Int(v & 0xFFFFFFFF)
    if low >= 0x80000000:
        low -= 0x100000000
    return Int32(low)


def varint_of_int32(x: Int32) -> UInt64:
    """What protobuf writes for an `int32`: a negative value sign-extended to
    64 bits (a ten-byte varint), as every protobuf implementation writes it."""
    var i = Int(x)
    if i >= 0:
        return UInt64(i)
    return ~UInt64(-i - 1)


def read_string(b: Span[UInt8, _], f: WireField, message: String) raises -> String:
    """A `string` field's text, refused unless it is well-formed UTF-8."""
    expect_wire(f, PB_WIRE_LEN, message)
    var sub = b[f.start : f.end]
    if not utf8_ok(sub):
        raise scip_malformed(message + " field " + String(f.number) + " is not well-formed UTF-8")
    var buf = List[UInt8](capacity=len(sub))
    for i in range(len(sub)):
        buf.append(sub[i])
    return String(unsafe_from_utf8=Span(buf))


def read_int32s(b: Span[UInt8, _], f: WireField, mut out: List[Int32], message: String) raises:
    """Append a `repeated int32` field's values: a packed block (LEN) or one
    unpacked value (VARINT); a reader takes both, whichever the writer chose."""
    if f.wire_type == PB_WIRE_VARINT:
        out.append(int32_of(f.value))
        return
    expect_wire(f, PB_WIRE_LEN, message)
    var block = b[f.start : f.end]
    var p = 0
    while p < len(block):
        var v = _varint_at(block, p, message + " field " + String(f.number) + ": a packed value")
        out.append(int32_of(v[0]))
        p = v[1]


def utf8_ok(b: Span[UInt8, _]) -> Bool:
    """True iff `b` is well-formed UTF-8: shortest forms only, no surrogate
    (U+D800..U+DFFF), nothing above U+10FFFF."""
    var n = len(b)
    var i = 0
    while i < n:
        var c = Int(b[i])
        if c < 0x80:
            i += 1
            continue
        var need: Int
        var lo = 0x80
        var hi = 0xBF
        if c >= 0xC2 and c <= 0xDF:
            need = 1
        elif c >= 0xE0 and c <= 0xEF:
            need = 2
            if c == 0xE0:
                lo = 0xA0
            elif c == 0xED:
                hi = 0x9F
        elif c >= 0xF0 and c <= 0xF4:
            need = 3
            if c == 0xF0:
                lo = 0x90
            elif c == 0xF4:
                hi = 0x8F
        else:
            return False
        if i + need >= n:
            return False
        var c1 = Int(b[i + 1])
        if c1 < lo or c1 > hi:
            return False
        for k in range(2, need + 1):
            var ck = Int(b[i + k])
            if ck < 0x80 or ck > 0xBF:
                return False
        i += need + 1
    return True


def append_raw(mut out: List[UInt8], raw: List[UInt8]):
    """Append bytes kept verbatim (a message's unknown fields)."""
    for i in range(len(raw)):
        out.append(raw[i])
