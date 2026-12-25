# =============================================================================
# Behaviour held: the three CSV quoting dialects (Rfc4180, Excel, Posix) are
# constructible and each carries the documented dialect name and flag set.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.quote_styles import Excel, Posix, QuoteStyle, Rfc4180


def test_rfc4180_flags() raises:
    var q = Rfc4180()
    assert_false(q._reserved)
    assert_equal(Rfc4180.NAME, "rfc4180")
    assert_false(Rfc4180.ALWAYS_QUOTE_STRINGS)
    assert_true(Rfc4180.DOUBLE_QUOTE_ESCAPES)
    assert_equal(Rfc4180.ESCAPE_BYTE, UInt8(0))
    assert_false(Rfc4180.ACCEPTS_BOM)
    assert_false(Rfc4180.FORMULA_PREFIX_QUOTE)
    assert_false(Rfc4180.ACCEPT_CR_NEWLINES)


def test_excel_flags() raises:
    var q = Excel()
    assert_false(q._reserved)
    assert_equal(Excel.NAME, "excel")
    assert_true(Excel.ALWAYS_QUOTE_STRINGS)
    assert_true(Excel.DOUBLE_QUOTE_ESCAPES)
    assert_equal(Excel.ESCAPE_BYTE, UInt8(0))
    assert_true(Excel.ACCEPTS_BOM)
    assert_true(Excel.FORMULA_PREFIX_QUOTE)
    assert_true(Excel.ACCEPT_CR_NEWLINES)


def test_posix_flags() raises:
    var q = Posix()
    assert_false(q._reserved)
    assert_equal(Posix.NAME, "posix")
    assert_false(Posix.ALWAYS_QUOTE_STRINGS)
    assert_false(Posix.DOUBLE_QUOTE_ESCAPES)
    assert_equal(Posix.ESCAPE_BYTE, UInt8(0x5C))
    assert_false(Posix.ACCEPTS_BOM)
    assert_false(Posix.FORMULA_PREFIX_QUOTE)
    assert_false(Posix.ACCEPT_CR_NEWLINES)


def _escape_byte[Q: QuoteStyle]() -> UInt8:
    return Q.ESCAPE_BYTE


def test_generic_access_through_trait() raises:
    """A single-byte escape is set exactly when doubled-quote escape is off."""
    assert_equal(_escape_byte[Rfc4180](), UInt8(0))
    assert_equal(_escape_byte[Excel](), UInt8(0))
    assert_equal(_escape_byte[Posix](), UInt8(0x5C))


def test_style_is_copyable() raises:
    var a = Posix()
    var b = a
    assert_false(b._reserved)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
