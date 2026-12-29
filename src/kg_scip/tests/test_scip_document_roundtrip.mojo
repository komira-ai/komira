# =============================================================================
# test_scip_document_roundtrip.mojo -- a SCIP document encodes to the protobuf
#   wire bytes and decodes back to what was encoded.
# =============================================================================
#
#   roundtrip   a document with every modelled field set encodes to the bytes
#               an independent protobuf encoder writes for it (the golden
#               below), decodes to the same values, and encodes again to the
#               same bytes.
#   layout      an occurrence is its fields in number order, the range packed;
#               a field at its proto3 default is not written; a negative int32
#               is ten bytes and comes back.
#   reading     an unpacked range reads as the packed one; the last value of a
#               singular field wins.
#   roles       the SymbolRole bits are scip.proto's.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from kg_scip import (
    SCIP_ROLE_DEFINITION,
    SCIP_ROLE_FORWARD_DEFINITION,
    SCIP_ROLE_GENERATED,
    SCIP_ROLE_IMPORT,
    SCIP_ROLE_READ_ACCESS,
    SCIP_ROLE_TEST,
    SCIP_ROLE_WRITE_ACCESS,
    ScipDocument,
    ScipOccurrence,
    ScipRelationship,
    ScipSymbolInformation,
)

comptime _POINT = "scip-mojo . . . app/Point#"
comptime _SHAPE = "scip-mojo . . . app/Shape#"

# The document of `_document()`, as an encoder written apart from this
# package lays it out (field by field from scip.proto).
comptime _GOLDEN = (
    "0a0e6170702f706f696e742e6d6f6a6f12290a0300070c121a736369702d6d6f6a6f202e"
    "202e202e206170702f506f696e742318013a040000030112100a0302040912076c6f6361"
    "6c203018081a4f0a1a736369702d6d6f6a6f202e202e202e206170702f506f696e74231a"
    "084120706f696e742e221e0a1a736369702d6d6f6a6f202e202e202e206170702f536861"
    "706523180128313205506f696e7422046d6f6a6f3001"
)


def _digit(v: Int) -> String:
    return chr(v + 48) if v < 10 else chr(v + 87)


def _hex(b: List[UInt8]) -> String:
    var out = String()
    for i in range(len(b)):
        var v = Int(b[i])
        out += _digit(v >> 4)
        out += _digit(v & 15)
    return out^


def _bytes(xs: List[Int]) -> List[UInt8]:
    var out = List[UInt8]()
    for x in xs:
        out.append(UInt8(x))
    return out^


def _document() -> ScipDocument:
    var d = ScipDocument("app/point.mojo", "mojo")
    d.position_encoding = 1
    var o1 = ScipOccurrence([Int32(0), 7, 12], _POINT, SCIP_ROLE_DEFINITION)
    o1.enclosing_range = [Int32(0), 0, 3, 1]
    d.occurrences.append(o1^)
    d.occurrences.append(ScipOccurrence([Int32(2), 4, 9], "local 0", SCIP_ROLE_READ_ACCESS))
    var s = ScipSymbolInformation(_POINT, 49, "Point")
    s.documentation.append("A point.")
    s.relationships.append(ScipRelationship(_SHAPE, is_implementation=True))
    d.symbols.append(s^)
    return d^


def test_scip_document_roundtrip() raises:
    var bytes = _document().encode()
    assert_equal(_hex(bytes), _GOLDEN)
    var d = ScipDocument.decode(Span(bytes))
    assert_equal(d.relative_path, "app/point.mojo")
    assert_equal(d.language, "mojo")
    assert_equal(d.position_encoding, 1)
    assert_equal(len(d.occurrences), 2)
    assert_equal(d.occurrences[0].range, [Int32(0), 7, 12])
    assert_equal(d.occurrences[0].symbol, _POINT)
    assert_equal(d.occurrences[0].symbol_roles, SCIP_ROLE_DEFINITION)
    assert_equal(d.occurrences[0].enclosing_range, [Int32(0), 0, 3, 1])
    assert_equal(d.occurrences[1].range, [Int32(2), 4, 9])
    assert_equal(d.occurrences[1].symbol, "local 0")
    assert_equal(d.occurrences[1].symbol_roles, SCIP_ROLE_READ_ACCESS)
    assert_equal(len(d.occurrences[1].enclosing_range), 0)
    assert_equal(len(d.symbols), 1)
    ref s = d.symbols[0]
    assert_equal(s.symbol, _POINT)
    assert_equal(s.kind, 49)
    assert_equal(s.display_name, "Point")
    assert_equal(s.enclosing_symbol, "")
    assert_equal(s.documentation, ["A point."])
    assert_equal(len(s.relationships), 1)
    assert_equal(s.relationships[0].symbol, _SHAPE)
    assert_true(s.relationships[0].is_implementation)
    assert_true(not s.relationships[0].is_reference)
    assert_true(not s.relationships[0].is_type_definition)
    assert_true(not s.relationships[0].is_definition)
    assert_equal(len(d.unknown_fields), 0)
    assert_equal(_hex(d.encode()), _GOLDEN)


def test_every_relationship_flag_and_the_enclosing_symbol_round_trip() raises:
    var s = ScipSymbolInformation("local 1", 61, "x")
    s.enclosing_symbol = _POINT
    s.relationships.append(
        ScipRelationship("a", is_reference=True, is_implementation=True, is_type_definition=True, is_definition=True)
    )
    var bytes = s.encode()
    var back = ScipSymbolInformation.decode(Span(bytes))
    assert_equal(back.enclosing_symbol, _POINT)
    assert_true(back.relationships[0].is_reference)
    assert_true(back.relationships[0].is_implementation)
    assert_true(back.relationships[0].is_type_definition)
    assert_true(back.relationships[0].is_definition)
    assert_equal(_hex(back.encode()), _hex(bytes))


def test_an_occurrence_is_its_fields_in_number_order_with_the_range_packed() raises:
    var o = ScipOccurrence([Int32(1), 2, 5], "a", SCIP_ROLE_DEFINITION)
    assert_equal(_hex(o.encode()), "0a030102051201611801")


def test_a_field_at_its_default_is_not_written() raises:
    assert_equal(len(ScipDocument().encode()), 0)
    assert_equal(len(ScipOccurrence().encode()), 0)
    assert_equal(len(ScipSymbolInformation().encode()), 0)
    assert_equal(len(ScipRelationship().encode()), 0)
    assert_equal(_hex(ScipRelationship("x").encode()), "0a0178")
    var empty = ScipDocument.decode(Span(List[UInt8]()))
    assert_equal(empty.relative_path, "")
    assert_equal(len(empty.occurrences), 0)


def test_a_negative_int32_is_ten_bytes_and_comes_back() raises:
    var o = ScipOccurrence([Int32(-1), Int32(-2147483648), 2147483647], "")
    o.symbol_roles = -1
    var bytes = o.encode()
    assert_equal(
        _hex(bytes),
        "0a19ffffffffffffffffff01"  # range, 25 bytes: -1
        + "80808080f8ffffffff01"  # -2^31
        + "ffffffff07"  # 2^31 - 1
        + "18ffffffffffffffffff01",  # symbol_roles -1
    )
    var back = ScipOccurrence.decode(Span(bytes))
    assert_equal(back.range, [Int32(-1), Int32(-2147483648), 2147483647])
    assert_equal(back.symbol_roles, -1)


def test_an_unpacked_range_reads_as_the_packed_one() raises:
    var o = ScipOccurrence.decode(Span(_bytes([0x08, 0x01, 0x08, 0x02, 0x0A, 0x01, 0x05])))
    assert_equal(o.range, [Int32(1), 2, 5])
    assert_equal(_hex(o.encode()), "0a03010205")


def test_the_last_value_of_a_singular_field_wins() raises:
    # symbol "a", then symbol "b"; roles 1, then roles 8
    var o = ScipOccurrence.decode(
        Span(_bytes([0x12, 0x01, 0x61, 0x18, 0x01, 0x12, 0x01, 0x62, 0x18, 0x08]))
    )
    assert_equal(o.symbol, "b")
    assert_equal(o.symbol_roles, SCIP_ROLE_READ_ACCESS)


def test_the_last_value_wins_in_every_message() raises:
    # language "a" then "b"; position_encoding 1 then 2
    var d = ScipDocument.decode(Span(_bytes([0x22, 0x01, 0x61, 0x30, 0x01, 0x22, 0x01, 0x62, 0x30, 0x02])))
    assert_equal(d.language, "b")
    assert_equal(d.position_encoding, 2)
    # kind 5 then 7
    var s = ScipSymbolInformation.decode(Span(_bytes([0x28, 0x05, 0x28, 0x07])))
    assert_equal(s.kind, 7)
    # is_reference 1 then 0; is_definition written as 2
    var r = ScipRelationship.decode(Span(_bytes([0x10, 0x01, 0x10, 0x00, 0x28, 0x02])))
    assert_true(not r.is_reference)
    assert_true(r.is_definition)
    assert_equal(_hex(r.encode()), "2801")


def test_an_int32_takes_the_low_32_bits_of_its_varint() raises:
    # -1 as a five-byte varint, and 2^32 + 5.
    var o = ScipOccurrence.decode(Span(_bytes([0x18, 0xFF, 0xFF, 0xFF, 0xFF, 0x0F])))
    assert_equal(o.symbol_roles, -1)
    var p = ScipOccurrence.decode(Span(_bytes([0x18, 0x85, 0x80, 0x80, 0x80, 0x10])))
    assert_equal(p.symbol_roles, 5)


def test_empty_and_repeated_fields_keep_their_shape() raises:
    # An empty occurrence is one default occurrence and is written back.
    var d = ScipDocument.decode(Span(_bytes([0x12, 0x00, 0x12, 0x00])))
    assert_equal(len(d.occurrences), 2)
    assert_equal(_hex(d.encode()), "12001200")
    # An empty packed range is no range; an unpacked enclosing range reads.
    var o = ScipOccurrence.decode(Span(_bytes([0x0A, 0x00, 0x38, 0x01, 0x38, 0x02])))
    assert_equal(len(o.range), 0)
    assert_equal(o.enclosing_range, [Int32(1), 2])
    assert_equal(_hex(o.encode()), "3a020102")
    # Documentation strings keep their order, an empty one included.
    var s = ScipSymbolInformation.decode(Span(_bytes([0x1A, 0x01, 0x62, 0x1A, 0x00, 0x1A, 0x01, 0x61])))
    assert_equal(s.documentation, ["b", "", "a"])
    assert_equal(_hex(s.encode()), "1a01621a001a0161")


def test_text_that_is_not_ascii_round_trips() raises:
    var d = ScipDocument("src/é/ü.py", "python")
    var bytes = d.encode()
    var back = ScipDocument.decode(Span(bytes))
    assert_equal(back.relative_path, "src/é/ü.py")


def test_the_symbol_role_bits_are_scip_protos() raises:
    assert_equal(SCIP_ROLE_DEFINITION, 0x1)
    assert_equal(SCIP_ROLE_IMPORT, 0x2)
    assert_equal(SCIP_ROLE_WRITE_ACCESS, 0x4)
    assert_equal(SCIP_ROLE_READ_ACCESS, 0x8)
    assert_equal(SCIP_ROLE_GENERATED, 0x10)
    assert_equal(SCIP_ROLE_TEST, 0x20)
    assert_equal(SCIP_ROLE_FORWARD_DEFINITION, 0x40)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
