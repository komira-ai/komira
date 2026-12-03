# =============================================================================
# test_unknown_fields_preserved.mojo -- a field this package does not model
#   comes back byte for byte.
# =============================================================================
#
#   preserved   a document carrying unmodelled fields at every level (a
#               Document's text, a fixed32, a fixed64 and a high-numbered
#               varint; an Occurrence's typed range and syntax kind; a
#               SymbolInformation's signature; a Relationship's field 9)
#               decodes, keeps each as the exact bytes it arrived as, and
#               encodes to the input again.
#   order       kept fields are written after the known ones, in the order
#               they arrived, whatever their field numbers.
# =============================================================================

from std.testing import TestSuite, assert_equal

from kg_scip import ScipDocument, ScipOccurrence

# Written by an encoder apart from this package: the known fields of each
# message, then its unknown ones.
comptime _DOC = (
    "0a017012120a03010203120173420608031004180928061a1f0a017322080a016110014"
    "8ac0228073a0e22046d6f6a6f2a06666e2066282922046d6f6a6f2a097465787420626f"
    "6479a501efbeaddea9010807060504030201980607"
)
comptime _DOC_UNKNOWN = "2a097465787420626f6479a501efbeaddea9010807060504030201980607"
comptime _OCC_UNKNOWN = "42060803100418092806"
comptime _SYM_UNKNOWN = "3a0e22046d6f6a6f2a06666e20662829"
comptime _REL_UNKNOWN = "48ac02"


def _unhex(s: String) -> List[UInt8]:
    var b = s.as_bytes()
    var out = List[UInt8]()
    for i in range(0, len(b), 2):
        out.append(UInt8(_nibble(b[i]) * 16 + _nibble(b[i + 1])))
    return out^


def _nibble(c: UInt8) -> Int:
    var i = Int(c)
    return i - 48 if i < 58 else i - 87


def _digit(v: Int) -> String:
    return chr(v + 48) if v < 10 else chr(v + 87)


def _hex(b: List[UInt8]) -> String:
    var out = String()
    for i in range(len(b)):
        var v = Int(b[i])
        out += _digit(v >> 4)
        out += _digit(v & 15)
    return out^


def test_unknown_fields_preserved() raises:
    var input = _unhex(_DOC)
    var d = ScipDocument.decode(Span(input))
    assert_equal(_hex(d.unknown_fields), _DOC_UNKNOWN)
    assert_equal(_hex(d.occurrences[0].unknown_fields), _OCC_UNKNOWN)
    assert_equal(_hex(d.symbols[0].unknown_fields), _SYM_UNKNOWN)
    assert_equal(_hex(d.symbols[0].relationships[0].unknown_fields), _REL_UNKNOWN)
    # The modelled fields beside them are read as usual.
    assert_equal(d.relative_path, "p")
    assert_equal(d.language, "mojo")
    assert_equal(d.occurrences[0].range, [Int32(1), 2, 3])
    assert_equal(d.symbols[0].kind, 7)
    assert_equal(_hex(d.encode()), _DOC)


def test_kept_fields_follow_the_known_ones_in_arrival_order() raises:
    # syntax_kind 6 (field 5), range [1, 2, 3], a typed range (field 8),
    # symbol "s": the two kept fields arrive around the known ones.
    var o = ScipOccurrence.decode(Span(_unhex("28060a0301020342020803120173")))
    assert_equal(_hex(o.unknown_fields), "280642020803")
    assert_equal(_hex(o.encode()), "0a03010203120173280642020803")


def test_kept_fields_survive_a_change_to_the_known_ones() raises:
    var input = _unhex(_DOC)
    var d = ScipDocument.decode(Span(input))
    d.relative_path = "q"
    var bytes = d.encode()
    var again = ScipDocument.decode(Span(bytes))
    assert_equal(again.relative_path, "q")
    assert_equal(_hex(again.unknown_fields), _DOC_UNKNOWN)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
