# =============================================================================
# test_index_edges.mojo -- the document's fields, the one refusal, and text
#   the indexer reads without failing.
# =============================================================================
#
#   document_fields  path, language, UTF-8 position encoding and the
#       syntactic precision; an empty text is an empty document.
#   module_refused  a module that is not a dotted name of identifiers is
#       refused by name, with the part at fault.
#   malformed_text_never_fails  unclosed strings, brackets and backticks, a
#       keyword with no name, a stray dedent: the indexer writes what it can
#       read and raises nothing.
#   empty_names_bind_nothing  an empty or unclosed backtick name in a
#       module-level `var`, a field, a parameter and a local is no symbol.
#   byte_order_mark  a UTF-8 byte order mark before the first declaration
#       does not hide it; its column counts the mark's three bytes.
#   line_endings_and_tabs  CRLF lines (and a continuation before CRLF) give
#       the same positions as LF; a tab indents.
#   lexer_tokens  numbers, prefixed strings and every operator width leave
#       the declarations after them where they are.
#   other_bindings  `except E as e`, `with a as x, b as y`, `ref [o] r`, a
#       dotted decorator, a struct and a trait with parameters and no body,
#       a struct inside a function, a name that is not an identifier.
#   duplicate_definition  one declaration written in two branches is two
#       definitions of one symbol, with one SymbolInformation.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_raises, assert_true

from kg_scip import ScipDocument
from scip_mojo import SCIP_MOJO_PRECISION_SYNTACTIC, doc_as_data, index_mojo_source


def _doc(text: String) raises -> ScipDocument:
    return index_mojo_source("e.mojo", "e", text).document.copy()


def _symbols(doc: ScipDocument) -> List[String]:
    var out = List[String]()
    for i in range(len(doc.occurrences)):
        out.append(doc.occurrences[i].symbol)
    return out^


def _range_of(doc: ScipDocument, symbol: String) -> List[Int32]:
    for i in range(len(doc.occurrences)):
        if doc.occurrences[i].symbol == symbol:
            return doc.occurrences[i].range.copy()
    return List[Int32]()


def test_document_fields() raises:
    var ix = index_mojo_source("pkg/sub/mod.mojo", "pkg.sub.mod", "")
    assert_equal(ix.precision, SCIP_MOJO_PRECISION_SYNTACTIC)
    assert_equal(ix.precision, "syntactic")
    assert_equal(ix.document.relative_path, "pkg/sub/mod.mojo")
    assert_equal(ix.document.language, "mojo")
    assert_equal(ix.document.position_encoding, 1)
    assert_equal(len(ix.document.occurrences), 0)
    assert_equal(len(ix.document.symbols), 0)
    var doc = index_mojo_source("pkg/__init__.mojo", "pkg.sub", "def f(): pass\n").document.copy()
    assert_equal(_symbols(doc), [String("scip-mojo . . . pkg/sub/f().")])
    assert_equal(doc.symbols[0].enclosing_symbol, "scip-mojo . . . pkg/sub/")


def test_module_refused() raises:
    with assert_raises(contains="scip_mojo: module `` is not a dotted name of identifiers (part ``)"):
        _ = index_mojo_source("a.mojo", "", "")
    with assert_raises(contains="scip_mojo: module `a..b` is not a dotted name of identifiers (part ``)"):
        _ = index_mojo_source("a.mojo", "a..b", "")
    with assert_raises(contains="scip_mojo: module `a.b-c` is not a dotted name of identifiers (part `b-c`)"):
        _ = index_mojo_source("a.mojo", "a.b-c", "")


def test_malformed_text_never_fails() raises:
    # A header whose bracket never closes is one logical line to the end.
    var open_bracket = _doc("def f(a: Int,\n    b: Int")
    assert_equal(_symbols(open_bracket), [String("scip-mojo . . . e/f()."), "local f$a", "local f$b"])
    # An unclosed docstring runs to the end of the text, and is the doc.
    var open_doc = _doc('def g():\n    """never closed\ndef h(): pass\n')
    assert_equal(_symbols(open_doc), [String("scip-mojo . . . e/g().")])
    assert_equal(open_doc.symbols[0].documentation, [doc_as_data("never closed\ndef h(): pass\n")])
    # An unclosed one-line string ends with its line.
    var open_line = _doc('def k():\n    "abc\n    pass\ndef m(): pass\n')
    assert_equal(_symbols(open_line), [String("scip-mojo . . . e/k()."), "scip-mojo . . . e/m()."])
    assert_equal(open_line.symbols[0].documentation, [doc_as_data("abc")])
    # Keywords with no name, an unclosed backtick name, stray text.
    var junk = _doc("def\nstruct\ntrait :\ncomptime\nalias 1\nvar\ndef ``():\n    pass\ndef `open\n)]}\n  x = 1\n")
    assert_equal(len(junk.occurrences), 0)
    var after_junk = _doc("@\n@x.\nvar = 3\ndef n(): pass\n")
    assert_equal(_symbols(after_junk), [String("scip-mojo . . . e/n().")])


def test_empty_names_bind_nothing() raises:
    var text = String(
        "var `x\n"
        + "struct S:\n"
        + "    var ``: Int\n"
        + "def p(``: Int, k: Int):\n"
        + "    var ``= 1\n"
        + "    for `i in range(2):\n"
        + "        pass\n"
        + "comptime C[``: Int] = 1\n"
    )
    var doc = _doc(text)
    assert_equal(
        _symbols(doc),
        [String("scip-mojo . . . e/S#"), "scip-mojo . . . e/p().", "local p$k", "scip-mojo . . . e/C."],
    )


def test_byte_order_mark() raises:
    var doc = _doc(chr(0xFEFF) + "def f(): pass\n")
    assert_equal(_symbols(doc), [String("scip-mojo . . . e/f().")])
    assert_equal(_range_of(doc, "scip-mojo . . . e/f()."), [Int32(0), 7, 8])


def test_line_endings_and_tabs() raises:
    var crlf = _doc("def f(a: Int) \\\r\n        -> Int:\r\n    var x = a\r\n    return x\r\n")
    var lf = _doc("def f(a: Int) \\\n        -> Int:\n    var x = a\n    return x\n")
    assert_equal(_symbols(crlf), _symbols(lf))
    for i in range(len(lf.occurrences)):
        assert_equal(crlf.occurrences[i].range, lf.occurrences[i].range)
        assert_equal(crlf.occurrences[i].enclosing_range, lf.occurrences[i].enclosing_range)
    assert_equal(_range_of(crlf, "local f$x"), [Int32(2), 8, 9])
    var tabs = _doc("struct S:\n\tvar a: Int\n\n\tdef m(self):\n\t\tvar b = 1\nvar c: Int = 0\n")
    assert_equal(
        _symbols(tabs),
        [String("scip-mojo . . . e/S#"), "scip-mojo . . . e/S#a.", "scip-mojo . . . e/S#m().", "local S$m$self", "local S$m$b", "scip-mojo . . . e/c."],
    )
    var formfeed = _doc("\x0cdef f(): pass\n")
    assert_equal(_range_of(formfeed, "scip-mojo . . . e/f()."), [Int32(0), 5, 6])


def test_lexer_tokens() raises:
    var text = String(
        "def f(x: Int) -> Int:\n"
        + "    var a = 1.5e-3 + 0xFF + .5 + 2E+4 + 1_000\n"
        + '    var s = b"x" + rb\'y\' + f"z" + r"\\"" + "\\\\"\n'
        + "    var t = r + b + bar\n"
        + "    a **= 2; a //= 2; a <<= 1; a >>= 1; a //= 1; a **= 1\n"
        + "    a += 1; a -= 1; a *= 1; a /= 1; a %= 1; a &= 1; a |= 1; a ^= 1; a @= 1\n"
        + "    var c = a == 1 or a != 2 or a <= 3 or a >= 4 or a < 5 or a > 6\n"
        + "    var d = a ** 2 // 3 << 1 >> 1 ~ 1\n"
        + "    var e = (a := 1)\n"
        + "    var z = ...\n"
        + "    return x\n"
    )
    var doc = _doc(text)
    assert_equal(
        _symbols(doc),
        [String("scip-mojo . . . e/f()."), "local f$x", "local f$a", "local f$s", "local f$t", "local f$c", "local f$d", "local f$e", "local f$z"],
    )
    assert_equal(_range_of(doc, "local f$z"), [Int32(9), 8, 9])


def test_other_bindings() raises:
    var text = String(
        "@a.b(c)\n"
        + "def f():\n"
        + "    try:\n"
        + "        pass\n"
        + "    except Error as caught:\n"
        + "        pass\n"
        + "    except:\n"
        + "        pass\n"
        + "    with a() as x, b() as (y, w):\n"
        + "        pass\n"
        + "    ref [o] r = x\n"
        + "    struct Local[P: AnyType]:\n"
        + "        var m: Int\n"
        + "        def lm(self): pass\n"
        + "    def `a b`(`c d`: Int): pass\n"
        + "\n"
        + "\n"
        + "struct Bare[T: AnyType]: pass\n"
        + "trait Tr[U: AnyType]: pass\n"
    )
    var doc = _doc(text)
    assert_equal(
        _symbols(doc),
        [
            String("scip-mojo . . . e/f()."),
            "local f$caught",
            "local f$x",
            "local f$y",
            "local f$w",
            "local f$r",
            "local f$Local",
            "local f$Local$P",
            "local f$Local$m",
            "local f$Local$lm",
            "local f$Local$lm$self",
            "local f$he63f991904833892",
            "local f$he63f991904833892$hf6b909190d9a6176",
            "scip-mojo . . . e/Bare#",
            "local Bare$T",
            "scip-mojo . . . e/Tr#",
            "local Tr$U",
        ],
    )


def test_duplicate_definition() raises:
    var text = String(
        "comptime if is_big():\n"
        + "    comptime X = 1\n"
        + "    def g(): pass\n"
        + "else:\n"
        + "    comptime X = 2\n"
        + '    """second X"""\n'
    )
    var doc = _doc(text)
    assert_equal(_symbols(doc), [String("scip-mojo . . . e/X."), "scip-mojo . . . e/g().", "scip-mojo . . . e/X."])
    assert_equal(len(doc.symbols), 2)
    assert_equal(len(doc.symbols[0].documentation), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
