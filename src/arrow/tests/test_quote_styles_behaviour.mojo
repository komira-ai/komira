# =============================================================================
# Behaviour tests for the QuoteStyle dialects (Rfc4180, Excel, Posix): each
# dialect's comptime flags, read through the trait so generic code is
# instantiated, plus the escape-byte sentinel convention.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.quote_styles import QuoteStyle, Rfc4180, Excel, Posix


def _name[Q: QuoteStyle]() -> String:
    return String(Q.NAME)


def _flags[Q: QuoteStyle]() -> List[Bool]:
    """Flags in order: always-quote, double-quote, bom, formula, cr."""
    var out = List[Bool]()
    out.append(Q.ALWAYS_QUOTE_STRINGS)
    out.append(Q.DOUBLE_QUOTE_ESCAPES)
    out.append(Q.ACCEPTS_BOM)
    out.append(Q.FORMULA_PREFIX_QUOTE)
    out.append(Q.ACCEPT_CR_NEWLINES)
    return out^


def _escape[Q: QuoteStyle]() -> Int:
    return Int(Q.ESCAPE_BYTE)


def _escape_consistent[Q: QuoteStyle]() -> Bool:
    """Convention: ESCAPE_BYTE is zero iff the dialect doubles quotes."""
    return (_escape[Q]() == 0) == Q.DOUBLE_QUOTE_ESCAPES


def test_dialect_names() raises:
    """Each dialect reports its stable lowercase name."""
    assert_equal(_name[Rfc4180](), "rfc4180")
    assert_equal(_name[Excel](), "excel")
    assert_equal(_name[Posix](), "posix")


def test_rfc4180_flags() raises:
    """Rfc4180 is strict: doubled-quote escape only, nothing else enabled."""
    var f = _flags[Rfc4180]()
    assert_false(f[0])
    assert_true(f[1])
    assert_false(f[2])
    assert_false(f[3])
    assert_false(f[4])
    assert_equal(_escape[Rfc4180](), 0)


def test_excel_flags() raises:
    """Excel quotes every string, accepts BOM, prefixes formulas, accepts CR."""
    var f = _flags[Excel]()
    assert_true(f[0])
    assert_true(f[1])
    assert_true(f[2])
    assert_true(f[3])
    assert_true(f[4])
    assert_equal(_escape[Excel](), 0)


def test_posix_flags() raises:
    """Posix uses a backslash escape and no doubled-quote escape."""
    var f = _flags[Posix]()
    assert_false(f[0])
    assert_false(f[1])
    assert_false(f[2])
    assert_false(f[3])
    assert_false(f[4])
    assert_equal(_escape[Posix](), 0x5C)
    assert_equal(_escape[Posix](), ord("\\"))


def test_escape_byte_sentinel_convention() raises:
    """ESCAPE_BYTE is zero exactly when DOUBLE_QUOTE_ESCAPES is true."""
    assert_true(_escape_consistent[Rfc4180]())
    assert_true(_escape_consistent[Excel]())
    assert_true(_escape_consistent[Posix]())


def test_instances_construct_and_copy() raises:
    """Dialect values default-construct, copy, and expose the same constants."""
    var a = Rfc4180()
    var b = a
    var e = Excel()
    var p = Posix()
    assert_false(a._reserved)
    assert_false(b._reserved)
    assert_false(e._reserved)
    assert_false(p._reserved)
    assert_equal(String(b.NAME), "rfc4180")
    assert_equal(String(e.NAME), "excel")
    assert_equal(Int(p.ESCAPE_BYTE), 0x5C)


def test_dialect_names_are_distinct() raises:
    """No two dialects share a name."""
    assert_true(_name[Rfc4180]() != _name[Excel]())
    assert_true(_name[Excel]() != _name[Posix]())
    assert_true(_name[Rfc4180]() != _name[Posix]())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
