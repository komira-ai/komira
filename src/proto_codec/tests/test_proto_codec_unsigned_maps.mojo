# =============================================================================
# test_proto_codec_unsigned_maps.mojo — `map<string, uint64>` and
# `map<string, uint32>` on both backends.
# =============================================================================
#
# `Counters` below is written as the generator emits a message with those two
# map fields: its `encode` routes each entry through `write_u64_field` /
# `write_u32_field`, its `decode` through `read_into_string_u64_map` /
# `read_into_string_u32_map`.
#
#   U1  both maps round-trip on the binary and the proto3-JSON wire, with
#       0, 2^53 + 1 and the type's maximum among the values.
#   U2  proto3 JSON writes a uint64 map value as quoted decimal text and a
#       uint32 one as a bare number, and reads either form of both.
#   U3  an empty map: omitted from JSON, absent from the binary bytes, and
#       `{}` or no entry at all decodes to an empty map.
#   U4  a key repeated: the last value wins, on both wires (the binary
#       entries are written from the encoding spec, not by `PbEncoder`).
#   U5  an entry missing its key or value decodes to the default; an
#       unknown field inside an entry is skipped.
#   U6  refusals: a JSON uint32 past 2^32 - 1, a negative or non-numeric
#       JSON value, a JSON value that is not an object, and a binary map
#       field that is not length-delimited.
# =============================================================================

from std.testing import assert_equal

from proto_codec import (
    JsonDecoder,
    PbDecoder,
    Serializable,
    WireDecoder,
    WireEncoder,
    decode_json,
    decode_proto,
    encode_json,
    encode_proto,
)


@fieldwise_init
struct Counters(Serializable):
    """`message Counters { map<string, uint64> totals = 1;
    map<string, uint32> sizes = 2; }`."""

    var totals: Dict[String, UInt64]
    var sizes: Dict[String, UInt32]

    def encode[E: WireEncoder](self, mut enc: E) raises:
        enc.begin_map_field(1, "totals")
        for entry in self.totals.items():
            enc.begin_map_entry()
            enc.write_string_field(1, "key", entry.key)
            enc.write_u64_field(2, "value", entry.value)
            enc.end_map_entry()
        enc.end_map_field()
        enc.begin_map_field(2, "sizes")
        for entry in self.sizes.items():
            enc.begin_map_entry()
            enc.write_string_field(1, "key", entry.key)
            enc.write_u32_field(2, "value", entry.value)
            enc.end_map_entry()
        enc.end_map_field()

    @staticmethod
    def decode[D: WireDecoder](mut dec: D) raises -> Self:
        var totals = Dict[String, UInt64]()
        var sizes = Dict[String, UInt32]()
        while True:
            var key = dec.next_field()
            if key.end:
                break
            if key.field_no == 1 or key.json_name == "totals":
                dec.read_into_string_u64_map(totals)
            elif key.field_no == 2 or key.json_name == "sizes":
                dec.read_into_string_u32_map(sizes)
            else:
                dec.skip()
        return Counters(totals^, sizes^)


def _counters() -> Counters:
    var totals = Dict[String, UInt64]()
    totals[String("zero")] = UInt64(0)
    totals[String("past53")] = UInt64(9007199254740993)
    totals[String("max")] = UInt64.MAX
    var sizes = Dict[String, UInt32]()
    sizes[String("zero")] = UInt32(0)
    sizes[String("seven")] = UInt32(7)
    sizes[String("max")] = UInt32.MAX
    return Counters(totals^, sizes^)


def _check_counters(c: Counters, wire: String) raises:
    assert_equal(len(c.totals), 3, wire + ": 3 totals")
    assert_equal(c.totals[String("zero")], UInt64(0), wire + ": zero")
    assert_equal(
        c.totals[String("past53")], UInt64(9007199254740993), wire + ": 2^53+1"
    )
    assert_equal(c.totals[String("max")], UInt64.MAX, wire + ": u64 max")
    assert_equal(len(c.sizes), 3, wire + ": 3 sizes")
    assert_equal(c.sizes[String("zero")], UInt32(0), wire + ": zero")
    assert_equal(c.sizes[String("seven")], UInt32(7), wire + ": seven")
    assert_equal(c.sizes[String("max")], UInt32.MAX, wire + ": u32 max")


# =============================================================================
# Binary entries from the encoding spec.
# =============================================================================


def _varint(n: UInt64) -> List[UInt8]:
    var out = List[UInt8]()
    var x = n
    while x >= 0x80:
        out.append(UInt8((x & 0x7F) | 0x80))
        x >>= 7
    out.append(UInt8(x))
    return out^


def _len_rec(field: Int, payload: List[UInt8]) -> List[UInt8]:
    """Field `field` as a LEN record holding `payload`."""
    var out = _varint(UInt64(field * 8 + 2))
    out.extend(_varint(UInt64(len(payload))))
    out.extend(Span(payload))
    return out^


def _key(text: String) -> List[UInt8]:
    """An entry's field 1, the string key."""
    var payload = List[UInt8]()
    payload.extend(text.as_bytes())
    return _len_rec(1, payload^)


def _val(v: UInt64) -> List[UInt8]:
    """An entry's field 2, a varint value."""
    var out = _varint(UInt64(2 * 8 + 0))
    out.extend(_varint(v))
    return out^


def _entry(field: Int, key: List[UInt8], value: List[UInt8]) -> List[UInt8]:
    var body = List[UInt8]()
    body.extend(Span(key))
    body.extend(Span(value))
    return _len_rec(field, body^)


# =============================================================================
# U1 .. U5
# =============================================================================


def test_u1_unsigned_maps_round_trip() raises:
    var orig = _counters()
    _check_counters(decode_proto[Counters](encode_proto(orig)), "pb")
    _check_counters(decode_json[Counters](encode_json(orig)), "json")
    print("  test_u1_unsigned_maps_round_trip: PASS")


def test_u2_json_value_forms() raises:
    # One entry per map, so the bytes have no key order to depend on.
    var totals = Dict[String, UInt64]()
    totals[String("big")] = UInt64.MAX
    var sizes = Dict[String, UInt32]()
    sizes[String("n")] = UInt32.MAX
    assert_equal(
        encode_json(Counters(totals^, sizes^)),
        String(
            '{"totals":{"big":"18446744073709551615"},'
            + '"sizes":{"n":4294967295}}'
        ),
        "a uint64 map value is quoted, a uint32 one is a number",
    )

    var c = decode_json[Counters](
        String(
            '{"totals":{"q":"9007199254740993","b":9007199254740993},'
            + '"sizes":{"q":"4294967295","b":3}}'
        )
    )
    assert_equal(c.totals[String("q")], UInt64(9007199254740993), "quoted u64")
    assert_equal(
        c.totals[String("b")], UInt64(9007199254740993), "bare u64 past 2^53"
    )
    assert_equal(c.sizes[String("q")], UInt32.MAX, "quoted u32")
    assert_equal(c.sizes[String("b")], UInt32(3), "bare u32")
    print("  test_u2_json_value_forms: PASS")


def test_u3_empty_maps() raises:
    var empty = Counters(Dict[String, UInt64](), Dict[String, UInt32]())
    assert_equal(encode_json(empty), String("{}"), "empty maps are omitted")
    assert_equal(len(encode_proto(empty)), 0, "empty maps write no bytes")

    var jb = decode_json[Counters](String("{}"))
    assert_equal(len(jb.totals), 0, "json: no totals key")
    assert_equal(len(jb.sizes), 0, "json: no sizes key")
    jb = decode_json[Counters](String('{"totals":{},"sizes":{}}'))
    assert_equal(len(jb.totals), 0, "json: {} totals")
    assert_equal(len(jb.sizes), 0, "json: {} sizes")
    var pb = decode_proto[Counters](List[UInt8]())
    assert_equal(len(pb.totals), 0, "pb: no totals entry")
    assert_equal(len(pb.sizes), 0, "pb: no sizes entry")
    print("  test_u3_empty_maps: PASS")


def test_u4_repeated_key_last_wins() raises:
    var buf = _entry(1, _key("a"), _val(1))
    buf.extend(_entry(1, _key("b"), _val(2)))
    buf.extend(_entry(1, _key("a"), _val(UInt64.MAX)))
    buf.extend(_entry(2, _key("s"), _val(5)))
    buf.extend(_entry(2, _key("s"), _val(6)))
    var pb = decode_proto[Counters](buf^)
    assert_equal(len(pb.totals), 2, "pb: two distinct keys")
    assert_equal(pb.totals[String("a")], UInt64.MAX, "pb: the last a wins")
    assert_equal(pb.totals[String("b")], UInt64(2), "pb: b")
    assert_equal(len(pb.sizes), 1, "pb: one distinct size key")
    assert_equal(pb.sizes[String("s")], UInt32(6), "pb: the last s wins")

    var jb = decode_json[Counters](
        String(
            '{"totals":{"a":"1","b":"2","a":"18446744073709551615"},'
            + '"sizes":{"s":5,"s":6}}'
        )
    )
    assert_equal(len(jb.totals), 2, "json: two distinct keys")
    assert_equal(jb.totals[String("a")], UInt64.MAX, "json: the last a wins")
    assert_equal(jb.totals[String("b")], UInt64(2), "json: b")
    assert_equal(len(jb.sizes), 1, "json: one distinct size key")
    assert_equal(jb.sizes[String("s")], UInt32(6), "json: the last s wins")
    print("  test_u4_repeated_key_last_wins: PASS")


def test_u5_partial_entries_and_unknown_fields() raises:
    # Value then key, a missing value, a missing key, and an unknown field 3
    # (a varint) inside an entry.
    var unknown = _varint(UInt64(3 * 8 + 0))
    unknown.extend(_varint(UInt64(99)))
    var with_unknown = _key("u")
    with_unknown.extend(Span(unknown))
    var size_with_unknown = _key("u")
    size_with_unknown.extend(Span(unknown))
    var buf = _entry(1, _val(8), _key("k"))
    buf.extend(_entry(1, _key("novalue"), List[UInt8]()))
    buf.extend(_entry(1, List[UInt8](), _val(4)))
    buf.extend(_entry(1, with_unknown^, _val(9)))
    buf.extend(_entry(2, _key("novalue"), List[UInt8]()))
    buf.extend(_entry(2, List[UInt8](), _val(4294967295)))
    buf.extend(_entry(2, size_with_unknown^, _val(3)))
    var pb = decode_proto[Counters](buf^)
    assert_equal(len(pb.totals), 4, "pb: four totals")
    assert_equal(pb.totals[String("k")], UInt64(8), "value before key")
    assert_equal(pb.totals[String("novalue")], UInt64(0), "a missing value")
    assert_equal(pb.totals[String("")], UInt64(4), "a missing key")
    assert_equal(pb.totals[String("u")], UInt64(9), "an unknown field skipped")
    assert_equal(len(pb.sizes), 3, "pb: three sizes")
    assert_equal(pb.sizes[String("novalue")], UInt32(0), "a missing value")
    assert_equal(pb.sizes[String("")], UInt32.MAX, "a missing key")
    assert_equal(pb.sizes[String("u")], UInt32(3), "an unknown field skipped")
    print("  test_u5_partial_entries_and_unknown_fields: PASS")


# =============================================================================
# U6
# =============================================================================


def _json_refusal(text: String, u32: Bool) -> String:
    """The error reading the first field of `text` as a uint32 map (`u32`)
    or a uint64 map, or "" when it reads."""
    try:
        var d = JsonDecoder.from_text(text)
        _ = d.next_field()
        if u32:
            var m = Dict[String, UInt32]()
            d.read_into_string_u32_map(m)
        else:
            var m = Dict[String, UInt64]()
            d.read_into_string_u64_map(m)
    except e:
        return String(e)
    return String("")


def _pb_refusal(var bytes: List[UInt8], u32: Bool) -> String:
    try:
        var d = PbDecoder(bytes^)
        _ = d.next_field()
        if u32:
            var m = Dict[String, UInt32]()
            d.read_into_string_u32_map(m)
        else:
            var m = Dict[String, UInt64]()
            d.read_into_string_u64_map(m)
    except e:
        return String(e)
    return String("")


def test_u6_refusals() raises:
    assert_equal(
        _json_refusal('{"m":{"a":4294967296}}', True),
        String("JsonError: value out of uint32 range: 4294967296"),
        "a uint32 one past its maximum",
    )
    assert_equal(
        _json_refusal('{"m":{"a":"4294967296"}}', True),
        String("JsonError: value out of uint32 range: 4294967296"),
        "a quoted uint32 one past its maximum",
    )
    assert_equal(
        _json_refusal('{"m":{"a":4294967295}}', True),
        String(""),
        "the uint32 maximum itself reads",
    )
    assert_equal(
        _json_refusal('{"m":{"a":"18446744073709551616"}}', False),
        String("JsonError: integer text out of range"),
        "a uint64 one past its maximum",
    )
    for i in range(2):
        var u32 = i == 0
        assert_equal(
            _json_refusal('{"m":{"a":"-1"}}', u32),
            String("JsonError: non-digit in integer text"),
            "a negative value",
        )
        assert_equal(
            _json_refusal('{"m":{"a":true}}', u32),
            String("JsonError: as_uint64() on a non-numeric value"),
            "a value that is not a number",
        )
        assert_equal(
            _json_refusal('{"m":[1]}', u32),
            String("JsonError: expected a JSON object for map field"),
            "a map that is not an object",
        )
        # Field 1 as a varint (tag 0x08), not a length-delimited entry.
        var varint_field = List[UInt8]()
        varint_field.append(0x08)
        varint_field.append(0x01)
        assert_equal(
            _pb_refusal(varint_field^, u32),
            String("ProtobufError.WIRE_MISMATCH: expected LEN (map entry)"),
            "a binary map field that is not length-delimited",
        )
        # An entry whose value is length-delimited, not a varint.
        var wrong_value = _entry(1, _key("a"), _len_rec(2, List[UInt8]()))
        assert_equal(
            _pb_refusal(wrong_value^, u32),
            String("ProtobufError.WIRE_MISMATCH: expected VARINT"),
            "an entry value that is not a varint",
        )
    print("  test_u6_refusals: PASS")


def main() raises:
    print("test_proto_codec_unsigned_maps")
    test_u1_unsigned_maps_round_trip()
    test_u2_json_value_forms()
    test_u3_empty_maps()
    test_u4_repeated_key_last_wins()
    test_u5_partial_entries_and_unknown_fields()
    test_u6_refusals()
    print("test_proto_codec_unsigned_maps: ALL PASS")
