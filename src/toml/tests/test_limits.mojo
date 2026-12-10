# =============================================================================
# toml/tests/test_limits.mojo — the nesting bound, and a table with many keys.
# =============================================================================
#
# Tables and arrays nest at most `MAX_NESTING` deep, the document being depth
# 0. Holds, for each way of nesting (arrays in arrays, inline tables, dotted
# keys, table headers, array-of-tables headers), that the deepest document
# within the bound is read, and that one level more is refused
# `NESTING_TOO_DEEP` at the place of the level past the bound, with an exact
# message. Also holds that a table with many keys reads every one and still
# finds a duplicate at the end, and that empty documents read as empty
# tables.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from toml import MAX_NESTING, TomlError, TomlRefusal, TomlValue, parse_toml


def _doc(text: String) raises -> TomlValue:
    return parse_toml(text.as_bytes())


def _refusal(text: String) raises -> TomlError:
    try:
        _ = parse_toml(text.as_bytes())
    except e:
        return e^
    raise Error("accepted")


def _repeat(text: String, n: Int) -> String:
    var out = String()
    for _ in range(n):
        out += text
    return out


def _too_deep(line: Int, column: Int) -> String:
    return String(
        "line ",
        line,
        ", column ",
        column,
        ": tables and arrays nest deeper than ",
        MAX_NESTING,
        " levels",
    )


def test_arrays_nest_up_to_the_bound() raises:
    var ok = _doc(
        String("a = ", _repeat("[", MAX_NESTING), _repeat("]", MAX_NESTING))
    )
    var v = ok.get("a").copy()
    for _ in range(MAX_NESTING - 1):
        var inner = v.at(0).copy()
        v = inner^
    assert_equal(len(v), 0)
    var e = _refusal(
        String(
            "a = ", _repeat("[", MAX_NESTING + 1), _repeat("]", MAX_NESTING + 1)
        )
    )
    assert_true(e.refusal == TomlRefusal.NESTING_TOO_DEEP)
    assert_equal(String(e), _too_deep(1, 5 + MAX_NESTING))


def _inline(depth: Int) -> String:
    """`a = {x = {x = ... {} ...}}`, `depth` inline tables deep."""
    return String(
        "a = ", _repeat("{x = ", depth - 1), "{}", _repeat("}", depth - 1)
    )


def test_inline_tables_nest_up_to_the_bound() raises:
    _ = _doc(_inline(MAX_NESTING))
    var e = _refusal(_inline(MAX_NESTING + 1))
    assert_equal(String(e), _too_deep(1, 5 + 5 * MAX_NESTING))


def test_dotted_keys_nest_up_to_the_bound() raises:
    # n parts make n - 1 tables: the bound allows MAX_NESTING + 1 parts.
    var ok = _doc(String("k", _repeat(".k", MAX_NESTING), " = 1"))
    assert_equal(len(ok), 1)
    var e = _refusal(String("x = 1\nk", _repeat(".k", MAX_NESTING + 1), " = 1"))
    assert_equal(String(e), _too_deep(2, 1))


def test_table_headers_nest_up_to_the_bound() raises:
    _ = _doc(String("[k", _repeat(".k", MAX_NESTING - 1), "]"))
    var e = _refusal(String("[k", _repeat(".k", MAX_NESTING), "]"))
    assert_equal(String(e), _too_deep(1, 2))


def test_array_of_tables_headers_nest_up_to_the_bound() raises:
    # `[[k.k]]` puts the array at depth 2 and its table at depth 3.
    _ = _doc(String("[[k", _repeat(".k", MAX_NESTING - 2), "]]"))
    var e = _refusal(String("[[ k", _repeat(".k", MAX_NESTING - 1), "]]"))
    assert_equal(String(e), _too_deep(1, 4))


def test_a_value_nested_in_a_deep_table_counts_its_own_depth() raises:
    var header = String("[k", _repeat(".k", MAX_NESTING - 2), "]\n")
    _ = _doc(header + "a = []\n")
    var e = _refusal(header + "a = [[]]\n")
    assert_equal(String(e), _too_deep(2, 6))


def test_a_table_with_many_keys_reads_every_key() raises:
    var text = String()
    for i in range(20_000):
        text += String("k", i, " = ", i, "\n")
    var doc = _doc(text)
    assert_equal(len(doc), 20_000)
    assert_equal(doc.get("k0").as_int(), 0)
    assert_equal(doc.get("k19999").as_int(), 19_999)
    var keys = doc.keys()
    assert_equal(keys[12_345], "k12345")
    var e = _refusal(text + "k7 = 0\n")
    assert_equal(String(e), 'line 20001, column 1: "k7" is defined twice')


def test_empty_documents_are_empty_tables() raises:
    assert_equal(len(_doc("")), 0)
    assert_equal(len(_doc(" \t\r\n\n# only a comment\r\n")), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
