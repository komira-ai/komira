# =============================================================================
# test_scip_malformed.mojo -- bytes that are not a SCIP message are refused,
#   by name, and never read past their message.
# =============================================================================
#
#   truncated   every proper prefix of a document either decodes (it ends on
#               a field boundary) or is refused with SCIP_MALFORMED; a cut
#               inside the last field is refused.
#   lengths     a length that runs past its message, at the top and inside a
#               nested message, is refused; so is a fixed-width value cut off.
#   tags        field number 0, a field number above 2^29 - 1, a group (wire
#               types 3 and 4) and an unassigned wire type are refused, and a
#               varint longer than ten bytes.
#   wire types  a known field that arrives with another wire type is refused,
#               naming both.
#   text        a string field that is not well-formed UTF-8 is refused, in
#               each message.
#   packed      a packed range whose last varint is cut off is refused.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from kg_scip import (
    SCIP_MALFORMED,
    SCIP_ROLE_DEFINITION,
    ScipDocument,
    ScipOccurrence,
    ScipRelationship,
    ScipSymbolInformation,
)


def _b(xs: List[Int]) -> List[UInt8]:
    var out = List[UInt8]()
    for x in xs:
        out.append(UInt8(x))
    return out^


def _doc_error(bytes: List[UInt8]) -> String:
    try:
        _ = ScipDocument.decode(Span(bytes))
    except e:
        return String(e)
    return "accepted"


def _occ_error(bytes: List[UInt8]) -> String:
    try:
        _ = ScipOccurrence.decode(Span(bytes))
    except e:
        return String(e)
    return "accepted"


def _sym_error(bytes: List[UInt8]) -> String:
    try:
        _ = ScipSymbolInformation.decode(Span(bytes))
    except e:
        return String(e)
    return "accepted"


def _rel_error(bytes: List[UInt8]) -> String:
    try:
        _ = ScipRelationship.decode(Span(bytes))
    except e:
        return String(e)
    return "accepted"


def _document() -> ScipDocument:
    var d = ScipDocument("a.py", "python")
    d.position_encoding = 1
    var o = ScipOccurrence([Int32(3), 1, 4], "local 0", SCIP_ROLE_DEFINITION)
    o.enclosing_range = [Int32(3), 0, 9, 2]
    d.occurrences.append(o^)
    var s = ScipSymbolInformation("local 0", 61, "x")
    s.documentation.append("doc")
    s.relationships.append(ScipRelationship("local 1", is_reference=True))
    d.symbols.append(s^)
    return d^


def test_every_prefix_decodes_or_is_refused_by_name() raises:
    var full = _document().encode()
    var refused = 0
    for n in range(len(full)):
        var cut = List[UInt8](capacity=n)
        for i in range(n):
            cut.append(full[i])
        var e = _doc_error(cut)
        if e != "accepted":
            assert_true(e.startswith(SCIP_MALFORMED + ": "), "a cut to " + String(n) + " bytes: " + e)
            refused += 1
    assert_true(refused > 0)
    var last = List[UInt8](capacity=len(full) - 1)
    for i in range(len(full) - 1):
        last.append(full[i])
    assert_equal(
        _doc_error(last),
        "ScipError.MALFORMED: Document field 6 at byte "
        + String(len(full) - 1)
        + ": ProtobufError.MALFORMED: varint runs past buffer end",
    )


def test_a_length_past_the_end_of_its_message_is_refused() raises:
    assert_equal(
        _doc_error(_b([0x12, 0x05, 0x00])),
        "ScipError.MALFORMED: Document field 2: a length of 5 runs past the end of its message",
    )
    # An occurrence of 2 bytes whose symbol claims 3: the bytes after the
    # occurrence are its parent's, and are not read.
    assert_equal(
        _doc_error(_b([0x12, 0x02, 0x12, 0x03, 0x22, 0x01, 0x61])),
        "ScipError.MALFORMED: Occurrence field 2: a length of 3 runs past the end of its message",
    )
    assert_equal(
        _doc_error(_b([0xA5, 0x01, 0x00, 0x00])),
        "ScipError.MALFORMED: Document field 20: a fixed-width value runs past the end of its message",
    )
    assert_equal(
        _doc_error(_b([0xA9, 0x01, 0x00])),
        "ScipError.MALFORMED: Document field 21: a fixed-width value runs past the end of its message",
    )


def test_an_illegal_tag_is_refused() raises:
    assert_equal(
        _doc_error(_b([0x00, 0x00])),
        "ScipError.MALFORMED: Document: field number 0 at byte 0 is not a field number",
    )
    # (2^29 << 3) | 0 = 2^32, one past the largest field number.
    assert_equal(
        _doc_error(_b([0x80, 0x80, 0x80, 0x80, 0x10, 0x00])),
        "ScipError.MALFORMED: Document: field number 536870912 at byte 0 is not a field number",
    )
    assert_equal(
        _doc_error(_b([0x0B])),
        "ScipError.MALFORMED: Document field 1: wire type 3 is not one proto3 writes",
    )
    assert_equal(
        _doc_error(_b([0x0C])),
        "ScipError.MALFORMED: Document field 1: wire type 4 is not one proto3 writes",
    )
    assert_equal(
        _doc_error(_b([0x0E])),
        "ScipError.MALFORMED: Document field 1: wire type 6 is not one proto3 writes",
    )
    var long = List[UInt8]()
    for _ in range(11):
        long.append(0x80)
    assert_equal(
        _doc_error(long),
        "ScipError.MALFORMED: Document: a field tag at byte 0: ProtobufError.MALFORMED: varint exceeds 10 bytes",
    )
    assert_equal(
        _doc_error(_b([0x08, 0x80])),
        "ScipError.MALFORMED: Document field 1 at byte 1: ProtobufError.MALFORMED: varint runs past buffer end",
    )
    assert_equal(
        _doc_error(_b([0x0A])),
        "ScipError.MALFORMED: Document field 1: a length at byte 1: ProtobufError.MALFORMED: varint runs past"
        " buffer end",
    )


def test_a_known_field_with_another_wire_type_is_refused() raises:
    assert_equal(
        _doc_error(_b([0x08, 0x01])),
        "ScipError.MALFORMED: Document field 1 has wire type VARINT, not LEN",
    )
    assert_equal(
        _doc_error(_b([0x10, 0x01])),
        "ScipError.MALFORMED: Document field 2 has wire type VARINT, not LEN",
    )
    assert_equal(
        _doc_error(_b([0x18, 0x01])),
        "ScipError.MALFORMED: Document field 3 has wire type VARINT, not LEN",
    )
    assert_equal(
        _doc_error(_b([0x32, 0x00])),
        "ScipError.MALFORMED: Document field 6 has wire type LEN, not VARINT",
    )
    assert_equal(
        _occ_error(_b([0x1A, 0x00])),
        "ScipError.MALFORMED: Occurrence field 3 has wire type LEN, not VARINT",
    )
    assert_equal(
        _occ_error(_b([0x0D, 0x00, 0x00, 0x00, 0x00])),
        "ScipError.MALFORMED: Occurrence field 1 has wire type FIXED32, not LEN",
    )
    assert_equal(
        _sym_error(_b([0x20, 0x01])),
        "ScipError.MALFORMED: SymbolInformation field 4 has wire type VARINT, not LEN",
    )
    assert_equal(
        _sym_error(_b([0x2A, 0x00])),
        "ScipError.MALFORMED: SymbolInformation field 5 has wire type LEN, not VARINT",
    )
    assert_equal(
        _rel_error(_b([0x12, 0x00])),
        "ScipError.MALFORMED: Relationship field 2 has wire type LEN, not VARINT",
    )
    assert_equal(
        _rel_error(_b([0x2A, 0x00])),
        "ScipError.MALFORMED: Relationship field 5 has wire type LEN, not VARINT",
    )


def test_text_that_is_not_utf8_is_refused_in_each_message() raises:
    assert_equal(_doc_error(_b([0x0A, 0x01, 0xFF])), "ScipError.MALFORMED: Document field 1 is not well-formed UTF-8")
    assert_equal(_doc_error(_b([0x22, 0x01, 0xC3])), "ScipError.MALFORMED: Document field 4 is not well-formed UTF-8")
    assert_equal(
        _occ_error(_b([0x12, 0x02, 0xC0, 0x80])), "ScipError.MALFORMED: Occurrence field 2 is not well-formed UTF-8"
    )
    assert_equal(
        _sym_error(_b([0x0A, 0x03, 0xED, 0xA0, 0x80])),
        "ScipError.MALFORMED: SymbolInformation field 1 is not well-formed UTF-8",
    )
    assert_equal(
        _sym_error(_b([0x1A, 0x04, 0xF4, 0x90, 0x80, 0x80])),
        "ScipError.MALFORMED: SymbolInformation field 3 is not well-formed UTF-8",
    )
    assert_equal(
        _sym_error(_b([0x32, 0x02, 0xE2, 0x82])),
        "ScipError.MALFORMED: SymbolInformation field 6 is not well-formed UTF-8",
    )
    assert_equal(
        _sym_error(_b([0x42, 0x01, 0x80])),
        "ScipError.MALFORMED: SymbolInformation field 8 is not well-formed UTF-8",
    )
    assert_equal(
        _rel_error(_b([0x0A, 0x02, 0xF0, 0x80])),
        "ScipError.MALFORMED: Relationship field 1 is not well-formed UTF-8",
    )
    # A relationship's refusal reaches the caller of the document.
    assert_equal(
        _doc_error(_b([0x1A, 0x05, 0x22, 0x03, 0x0A, 0x01, 0xF5])),
        "ScipError.MALFORMED: Relationship field 1 is not well-formed UTF-8",
    )


def test_well_formed_text_of_every_width_is_accepted() raises:
    # U+0080, U+0800, U+E000, U+10000, U+10FFFF and U+D7FF, the boundaries
    # of each form and the last code point before the surrogates.
    var o = ScipOccurrence.decode(
        Span(
            _b(
                [
                    0x12, 0x13,
                    0xC2, 0x80,
                    0xE0, 0xA0, 0x80,
                    0xEE, 0x80, 0x80,
                    0xF0, 0x90, 0x80, 0x80,
                    0xF4, 0x8F, 0xBF, 0xBF,
                    0xED, 0x9F, 0xBF,
                ]
            )
        )
    )
    assert_equal(o.symbol.byte_length(), 19)


def test_a_bad_continuation_byte_or_an_overlong_form_is_refused() raises:
    comptime want = "ScipError.MALFORMED: Occurrence field 2 is not well-formed UTF-8"
    assert_equal(_occ_error(_b([0x12, 0x02, 0xC3, 0x28])), want)  # second byte below 0x80
    assert_equal(_occ_error(_b([0x12, 0x03, 0xE0, 0x80, 0x80])), want)  # overlong three-byte form
    assert_equal(_occ_error(_b([0x12, 0x04, 0xF0, 0x80, 0x80, 0x80])), want)  # overlong four-byte form
    assert_equal(_occ_error(_b([0x12, 0x03, 0xE2, 0x82, 0x28])), want)  # a bad third byte
    assert_equal(_occ_error(_b([0x12, 0x04, 0xF0, 0x90, 0x80, 0xC0])), want)  # a bad fourth byte


def test_a_length_that_fills_a_varint_is_refused_without_reading() raises:
    assert_equal(
        _doc_error(_b([0x12, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01])),
        "ScipError.MALFORMED: Document field 2: a length of 18446744073709551615 runs past the end of its message",
    )


def test_the_largest_field_number_is_kept() raises:
    # (2^29 - 1) << 3 = 4294967288, then a varint value of 0.
    var bytes = _b([0xF8, 0xFF, 0xFF, 0xFF, 0x0F, 0x00])
    var d = ScipDocument.decode(Span(bytes))
    assert_equal(d.unknown_fields, bytes)
    assert_equal(d.encode(), bytes)


def test_a_packed_range_cut_inside_a_varint_is_refused() raises:
    assert_equal(
        _occ_error(_b([0x0A, 0x01, 0x80])),
        "ScipError.MALFORMED: Occurrence field 1: a packed value at byte 0: ProtobufError.MALFORMED: varint runs"
        " past buffer end",
    )
    assert_equal(
        _occ_error(_b([0x3A, 0x02, 0x01, 0x80])),
        "ScipError.MALFORMED: Occurrence field 7: a packed value at byte 1: ProtobufError.MALFORMED: varint runs"
        " past buffer end",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
