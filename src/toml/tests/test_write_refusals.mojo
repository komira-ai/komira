# =============================================================================
# toml/tests/test_write_refusals.mojo — what `write_toml` and `set` refuse,
# and the nesting bound.
# =============================================================================
#
# The writer writes strings, integers, booleans, arrays of strings and
# tables. Holds that every other kind the reader produces (a float, each
# date and time kind, an array of another kind, an array of tables) is
# refused `WRONG_KIND` with an exact message naming the value's place; that a
# document which is not a table and `set` on a value which is not a table are
# refused `WRONG_KIND`; and that tables nest up to `MAX_NESTING`, an array one
# level below its table, written and read back at the bound and refused
# `NESTING_TOO_DEEP` one level past it, as the reader bounds them. Every
# refusal of the writer has no line and column (0).
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from toml import (
    MAX_NESTING,
    TomlError,
    TomlKind,
    TomlRefusal,
    TomlValue,
    parse_toml,
    write_toml,
)


def _writes() -> String:
    return String(
        ": the writer writes strings, integers, booleans, arrays of strings",
        " and tables",
    )


def _refusal(doc: TomlValue) raises -> TomlError:
    try:
        _ = write_toml(doc)
    except e:
        return e^
    raise Error("written")


def _assert_refused(
    doc: TomlValue, refusal: TomlRefusal, message: String
) raises:
    var e = _refusal(doc)
    assert_true(e.refusal == refusal, String(e.refusal))
    assert_equal(e.line, 0)
    assert_equal(e.column, 0)
    assert_equal(e.message, message)


def _not_written(text: String, message: String) raises:
    """The document `text`, read, is refused `WRONG_KIND` with `message`."""
    _assert_refused(
        parse_toml(text.as_bytes()),
        TomlRefusal.WRONG_KIND,
        String(message, _writes()),
    )


def _nested(levels: Int, var innermost: TomlValue) raises -> TomlValue:
    """A document whose key `a` is a table, whose key `a` is a table, and so
    on `levels` levels down to `innermost`, at depth `levels`."""
    var v = innermost^
    for _ in range(levels):
        var outer = TomlValue(TomlKind.TABLE)
        outer.set("a", v^)
        v = outer^
    return v^


def _header(levels: Int) -> String:
    var out = String("[a")
    for _ in range(levels - 1):
        out += ".a"
    return out + "]\n"


def _too_deep() -> String:
    return String("tables and arrays nest deeper than ", MAX_NESTING, " levels")


def test_a_document_that_is_not_a_table_is_refused() raises:
    _assert_refused(
        TomlValue(string="x"),
        TomlRefusal.WRONG_KIND,
        "expected table, found string",
    )


def test_set_on_a_value_that_is_not_a_table_is_refused() raises:
    var n = TomlValue(integer=1)
    try:
        n.set("a", TomlValue(integer=2))
    except e:
        assert_true(e.refusal == TomlRefusal.WRONG_KIND)
        assert_equal(String(e), "expected table, found integer")
        return
    raise Error("set on an integer")


def test_a_float_is_refused_with_its_place() raises:
    _not_written(
        "[server]\nratio = 0.5\n",
        'cannot write the float at "server"."ratio"',
    )


def test_each_date_and_time_kind_is_refused() raises:
    _not_written(
        "when = 2026-12-01T08:00:00Z\n",
        'cannot write the offset date-time at "when"',
    )
    _not_written(
        "when = 2026-12-01T08:00:00\n",
        'cannot write the local date-time at "when"',
    )
    _not_written("when = 2026-12-01\n", 'cannot write the local date at "when"')
    _not_written("when = 08:00:00\n", 'cannot write the local time at "when"')


def test_an_array_of_another_kind_is_refused_at_its_element() raises:
    _not_written(
        'ports = ["a", 1]\n', 'cannot write the integer at "ports"[1]'
    )
    _not_written("a = [[]]\n", 'cannot write the array at "a"[0]')
    _not_written("a = [{}]\n", 'cannot write the table at "a"[0]')


def test_an_array_of_tables_is_refused() raises:
    _not_written(
        '[[x]]\nname = "one"\n', 'cannot write the table at "x"[0]'
    )


def test_the_first_value_refused_in_key_order_is_named() raises:
    _not_written(
        "b = 1.5\na = 2.5\n[t]\nc = 0.5\n", 'cannot write the float at "a"'
    )


def test_tables_nest_up_to_the_bound() raises:
    var doc = _nested(MAX_NESTING, TomlValue(TomlKind.TABLE))
    var text = write_toml(doc)
    assert_equal(text, _header(MAX_NESTING))
    var back = parse_toml(text.as_bytes())
    var v = back.copy()
    for _ in range(MAX_NESTING):
        var inner = v.get("a").copy()
        v = inner^
    assert_equal(len(v), 0)
    _assert_refused(
        _nested(MAX_NESTING + 1, TomlValue(TomlKind.TABLE)),
        TomlRefusal.NESTING_TOO_DEEP,
        _too_deep(),
    )


def test_an_array_counts_one_level_below_its_table() raises:
    var deepest = TomlValue(TomlKind.TABLE)
    deepest.set("k", TomlValue(strings=List[String]()))
    var doc = _nested(MAX_NESTING - 1, deepest.copy())
    var text = write_toml(doc)
    assert_equal(text, String(_header(MAX_NESTING - 1), "k = []\n"))
    _ = parse_toml(text.as_bytes())
    _assert_refused(
        _nested(MAX_NESTING, deepest^),
        TomlRefusal.NESTING_TOO_DEEP,
        _too_deep(),
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
