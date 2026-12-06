# =============================================================================
# test_grammar_corpus_from_zig_langref_forms.mojo -- the hand-written corpus of
#   the declaration forms of the Zig language reference indexes to the
#   definitions listed here by hand.
# =============================================================================
#
#   version     the corpus's first line names the Zig release it is written
#               in, and it is ZIG_LANGUAGE_VERSION.
#   corpus      every definition of tests/corpus/langref_forms.zig, in the
#               order its name appears: kind, visibility and symbol, exactly
#               the list below, so a form that is missed, an extra
#               definition, a wrong kind, a wrong visibility or a wrong path
#               fails by name.
#   document    the SCIP document of the corpus holds one definition
#               occurrence and one symbol per definition, test blocks with
#               the test role, and encodes and decodes to itself.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from kg_scip import SCIP_ROLE_DEFINITION, SCIP_ROLE_TEST, ScipDocument
from scip_zig import (
    ZIG_LANGUAGE_VERSION,
    ZIG_TEST,
    index_zig_file,
    zig_definitions,
    zig_kind_name,
)

comptime _PATH: String = "corpus/langref_forms.zig"
comptime _PREFIX: String = "scip-zig . . . corpus/`langref_forms.zig`/"


def _corpus() raises -> String:
    with open("langref_forms.zig", "r") as f:
        return f.read()


def _expected() -> List[String]:
    return [
        "const private std.",
        "const pub builtin.",
        "const pub answer.",
        "var private counter.",
        "var pub verbose.",
        "var private tls_slot.",
        "var pub environ.",
        "const private exported_magic.",
        "fn pub add().",
        "fn private helper().",
        "fn pub twice().",
        "fn private cold().",
        "fn private exported_add().",
        "fn pub abs().",
        "fn private external_thing().",
        "fn private fallible().",
        "error name pub fallible().Oops.",
        "struct pub Point#",
        "field pub Point#x.",
        "field pub Point#y.",
        "field pub Point#dims.",
        "const pub Point#origin.",
        "fn pub Point#norm().",
        "struct private Pair#",
        "field pub Pair#0.",
        "field pub Pair#1.",
        "enum pub Color#",
        "enum member pub Color#red.",
        "enum member pub Color#green.",
        "enum member pub Color#blue.",
        "fn pub Color#isRed().",
        "enum private Open#",
        "enum member pub Open#a.",
        "enum member pub Open#b.",
        "union pub Value#",
        "field pub Value#int.",
        "field pub Value#float.",
        "field pub Value#none.",
        "union private Bare#",
        "field pub Bare#a.",
        "field pub Bare#b.",
        "struct private Packed#",
        "field pub Packed#low.",
        "field pub Packed#high.",
        "struct private CPoint#",
        "field pub CPoint#x.",
        "field pub CPoint#y.",
        "opaque pub Handle#",
        "error set pub FileError#",
        "error name pub FileError#NotFound.",
        "error name pub FileError#AccessDenied.",
        "usingnamespace pub `usingnamespace #0`:",
        "usingnamespace private `usingnamespace #1`:",
        "fn pub `usingnamespace #1`:mixed().",
        "fn pub List().",
        "field pub List().items.",
        "const private List().Self.",
        "fn pub List().len().",
        "fn private withLocal().",
        "struct private withLocal().Node#",
        "field pub withLocal().Node#next.",
        "const private `quoted name`.",
        "struct private Config#",
        "field pub Config#opts.",
        "field pub Config#opts.verbose.",
        'test private `test "add works"`:',
        "test private `test add`:",
        "test private `test #0`:",
    ]


def test_corpus_names_the_pinned_zig_version() raises:
    var text = _corpus()
    assert_true(text.startswith("//! zig-version: " + ZIG_LANGUAGE_VERSION + "\n"))
    assert_equal(ZIG_LANGUAGE_VERSION, "0.12.0")


def test_corpus_definitions_are_the_hand_written_list() raises:
    var defs = zig_definitions(_PATH, _corpus())
    var got = String()
    for i in range(len(defs)):
        ref d = defs[i]
        assert_true(d.symbol.startswith(_PREFIX), d.symbol)
        var tail = String(d.symbol[byte=_PREFIX.byte_length() : d.symbol.byte_length()])
        got += zig_kind_name(d.kind) + (" pub " if d.is_pub else " private ") + tail + "\n"
    var want = String()
    var expected = _expected()
    for i in range(len(expected)):
        want += expected[i] + "\n"
    assert_equal(got, want)


def test_corpus_document_has_a_definition_per_symbol() raises:
    var text = _corpus()
    var defs = zig_definitions(_PATH, text)
    var doc = index_zig_file(_PATH, text)
    assert_equal(doc.relative_path, _PATH)
    assert_equal(doc.language, "zig")
    assert_equal(len(doc.occurrences), len(defs))
    assert_equal(len(doc.symbols), len(defs))
    var tests = 0
    for i in range(len(defs)):
        assert_equal(doc.occurrences[i].symbol, defs[i].symbol)
        assert_equal(doc.symbols[i].symbol, defs[i].symbol)
        var roles = doc.occurrences[i].symbol_roles
        assert_true((roles & SCIP_ROLE_DEFINITION) != 0)
        assert_equal((roles & SCIP_ROLE_TEST) != 0, defs[i].kind == ZIG_TEST)
        if defs[i].kind == ZIG_TEST:
            tests += 1
    assert_equal(tests, 3)
    var bytes = doc.encode()
    assert_equal(ScipDocument.decode(Span(bytes)).encode(), bytes)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
