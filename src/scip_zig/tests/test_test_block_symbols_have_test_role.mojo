# =============================================================================
# test_test_block_symbols_have_test_role.mojo -- a test block is a definition
#   whose SCIP occurrence has the test role, and nothing else has it.
# =============================================================================
#
#   roles       a named, a doctest and an unnamed test block are occurrences
#               with SCIP_ROLE_DEFINITION and SCIP_ROLE_TEST; every other
#               definition has SCIP_ROLE_DEFINITION alone.
#   symbols     a test's symbol is the meta descriptor `test "name"`,
#               `test name` or `test #n`, n counting the unnamed tests of
#               its container from 0; a test named like a function does not
#               share the function's symbol.
#   ranges      the occurrence is the test's name, or its `test` keyword when
#               it has none; the enclosing range is the whole block.
#   bodies      a container declared in a test's block nests under the test.
#   wire        the document encodes and decodes to the same bytes.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from kg_scip import SCIP_ROLE_DEFINITION, SCIP_ROLE_TEST, ScipDocument
from scip_zig import ZIG_TEST, index_zig_file, zig_definitions

comptime _SRC: String = (
    "fn add() void {}\n"
    'test "adds two numbers" {\n'
    "    add();\n"
    "}\n"
    "test add {}\n"
    "test {\n"
    "    const Fixture = struct { n: u8 };\n"
    "    _ = Fixture;\n"
    "}\n"
    "test {}\n"
    "const Inner = struct {\n"
    "    test {}\n"
    "};\n"
)

comptime _P: String = "scip-zig . . . `t.zig`/"


def test_test_blocks_have_the_test_role_and_nothing_else_does() raises:
    var doc = index_zig_file("t.zig", _SRC)
    var listing = String()
    for i in range(len(doc.occurrences)):
        ref o = doc.occurrences[i]
        listing += String(o.symbol_roles) + " " + o.symbol.replace(_P, "") + "\n"
    # 33 is SCIP_ROLE_DEFINITION | SCIP_ROLE_TEST, 1 the definition alone.
    assert_equal(SCIP_ROLE_DEFINITION | SCIP_ROLE_TEST, 33)
    assert_equal(
        listing,
        "1 add().\n"
        + '33 `test "adds two numbers"`:\n'
        + "33 `test add`:\n"
        + "33 `test #0`:\n"
        + "1 `test #0`:Fixture#\n"
        + "1 `test #0`:Fixture#n.\n"
        + "33 `test #1`:\n"
        + "1 Inner#\n"
        + "33 Inner#`test #0`:\n",
    )


def test_test_names_ranges_and_kinds() raises:
    var defs = zig_definitions("t.zig", _SRC)
    assert_equal(defs[1].kind, ZIG_TEST)
    assert_equal(defs[1].name, "adds two numbers")
    assert_equal(defs[1].signature, 'test "adds two numbers"')
    assert_equal(defs[1].range, [Int32(1), 5, 23])
    assert_equal(defs[1].enclosing_range, [Int32(1), 0, 3, 1])
    assert_equal(defs[2].name, "add")
    assert_equal(defs[2].signature, "test add")
    assert_equal(defs[2].range, [Int32(4), 5, 8])
    assert_true(defs[2].symbol != defs[0].symbol)
    assert_equal(defs[3].name, "")
    assert_equal(defs[3].signature, "test")
    assert_equal(defs[3].range, [Int32(5), 0, 4])
    assert_equal(defs[3].enclosing_range, [Int32(5), 0, 8, 1])
    var doc = index_zig_file("t.zig", _SRC)
    assert_equal(doc.symbols[1].kind, 17)
    assert_equal(doc.symbols[1].display_name, "adds two numbers")
    assert_equal(doc.occurrences[3].enclosing_range, [Int32(5), 0, 8, 1])


def test_the_document_round_trips_on_the_wire() raises:
    var doc = index_zig_file("t.zig", _SRC)
    assert_equal(doc.language, "zig")
    assert_equal(doc.position_encoding, 1)
    var bytes = doc.encode()
    var back = ScipDocument.decode(Span(bytes))
    assert_equal(len(back.occurrences), len(doc.occurrences))
    assert_equal(back.occurrences[1].symbol_roles, SCIP_ROLE_DEFINITION | SCIP_ROLE_TEST)
    assert_equal(back.encode(), bytes)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
