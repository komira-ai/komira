# =============================================================================
# toml/tests/test_write_layout.mojo — where `write_toml` puts each key, value
# and table.
# =============================================================================
#
# The expected texts are what Rust's `toml` crate 1.1.8 writes for the same
# tables (`Display` of a `toml::Table`): keys in byte order of their UTF-8
# text; a table's own values first, then the tables under it, depth first,
# one empty line between tables; no header for a table that holds only
# tables, a header for an empty table, nothing for an empty document;
# integers in decimal, booleans as `true` and `false`, arrays of strings on
# one line.
#
# Holds each of those by the exact text, that `set` on a key the table holds
# replaces its value in place, that the constructors make the kind they
# name, and that every text here reads back to a table equal to the one
# written.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from toml import TomlKind, TomlValue, parse_toml, write_toml


def _table() -> TomlValue:
    return TomlValue(TomlKind.TABLE)


def _int(n: Int64) -> TomlValue:
    return TomlValue(integer=n)


def _assert_same(got: TomlValue, want: TomlValue, place: String) raises:
    """`got` and `want` hold the same keys, kinds and values; a table's key
    order is not compared (the writer writes keys in byte order)."""
    assert_true(got.kind() == want.kind(), String(place, ": kind"))
    var kind = want.kind()
    if kind == TomlKind.TABLE:
        var keys = want.keys()
        assert_equal(len(got), len(keys), String(place, ": key count"))
        for i in range(len(keys)):
            assert_true(got.has(keys[i]), String(place, ": ", keys[i]))
            _assert_same(
                got.get(keys[i]), want.get(keys[i]), String(place, ".", keys[i])
            )
    elif kind == TomlKind.ARRAY:
        assert_equal(len(got), len(want), String(place, ": length"))
        for i in range(len(want)):
            _assert_same(got.at(i), want.at(i), String(place, "[", i, "]"))
    elif kind == TomlKind.STRING:
        assert_equal(got.as_string(), want.as_string(), place)
    elif kind == TomlKind.INTEGER:
        assert_equal(got.as_int(), want.as_int(), place)
    else:
        assert_equal(got.as_bool(), want.as_bool(), place)


def _assert_written(doc: TomlValue, want: String) raises:
    """`doc` is written as `want`, and `want` reads back equal to `doc`."""
    var text = write_toml(doc)
    assert_equal(text, want)
    _assert_same(parse_toml(text.as_bytes()), doc, "document")


def _key_order_fixture() raises -> TomlValue:
    var doc = _table()
    doc.set("b", _int(1))
    doc.set("ab", _int(2))
    doc.set("a", _int(3))
    doc.set("B", _int(4))
    doc.set("é", _int(5))
    doc.set("a-b", _int(6))
    doc.set("_", _int(7))
    return doc^


def test_keys_are_written_in_byte_order() raises:
    _assert_written(
        _key_order_fixture(),
        String(
            "B = 4\n",
            "_ = 7\n",
            "a = 3\n",
            "a-b = 6\n",
            "ab = 2\n",
            "b = 1\n",
            '"é" = 5\n',
        ),
    )


def test_values_come_before_the_tables_under_them() raises:
    var inner = _table()
    inner.set("x", _int(1))
    var doc = _table()
    doc.set("a", inner^)
    doc.set("z", TomlValue(boolean=True))
    doc.set("m", TomlValue(string="s"))
    _assert_written(doc, 'm = "s"\nz = true\n\n[a]\nx = 1\n')


def test_tables_are_written_depth_first_in_key_order() raises:
    var c = _table()
    c.set("y", _int(2))
    var b = _table()
    b.set("c", c^)
    b.set("x", _int(1))
    var spaced = _table()
    spaced.set("f", _int(1))
    var d = _table()
    d.set("the key", spaced^)
    var doc = _table()
    doc.set("d", d^)
    doc.set("b", b^)
    doc.set("a", _table())
    _assert_written(
        doc,
        String(
            "[a]\n",
            "\n",
            "[b]\n",
            "x = 1\n",
            "\n",
            "[b.c]\n",
            "y = 2\n",
            "\n",
            '[d."the key"]\n',
            "f = 1\n",
        ),
    )


def test_a_table_of_only_tables_has_no_header_and_an_empty_one_has_one() raises:
    var a = _table()
    a.set("b", _table())
    var doc = _table()
    doc.set("a", a^)
    _assert_written(doc, "[a.b]\n")


def test_an_empty_document_is_empty_text() raises:
    _assert_written(_table(), "")


def test_integers_are_written_in_decimal_at_the_ends_of_the_range() raises:
    var doc = _table()
    doc.set("zero", _int(0))
    doc.set("minus_one", _int(-1))
    doc.set("min", _int(Int64.MIN))
    doc.set("max", _int(Int64.MAX))
    _assert_written(
        doc,
        String(
            "max = 9223372036854775807\n",
            "min = -9223372036854775808\n",
            "minus_one = -1\n",
            "zero = 0\n",
        ),
    )


def test_booleans_are_written_as_true_and_false() raises:
    var doc = _table()
    doc.set("yes", TomlValue(boolean=True))
    doc.set("no", TomlValue(boolean=False))
    _assert_written(doc, "no = false\nyes = true\n")


def test_arrays_of_strings_are_written_on_one_line() raises:
    var three = List[String]()
    three.append("a")
    three.append("b")
    three.append("c")
    var one = List[String]()
    one.append("a")
    var mixed = List[String]()
    mixed.append("it's")
    mixed.append('say "hi"')
    var doc = _table()
    doc.set("three", TomlValue(strings=three))
    doc.set("one", TomlValue(strings=one))
    doc.set("empty", TomlValue(strings=List[String]()))
    doc.set("mixed", TomlValue(strings=mixed))
    _assert_written(
        doc,
        String(
            "empty = []\n",
            "mixed = [\"it's\", 'say \"hi\"']\n",
            'one = ["a"]\n',
            'three = ["a", "b", "c"]\n',
        ),
    )


def test_set_on_a_key_the_table_holds_replaces_its_value_in_place() raises:
    var doc = _table()
    doc.set("a", _int(1))
    doc.set("b", _int(2))
    doc.set("a", TomlValue(string="x"))
    assert_equal(len(doc), 2)
    var keys = doc.keys()
    assert_equal(keys[0], "a")
    assert_equal(keys[1], "b")
    assert_equal(doc.get("a").as_string(), "x")
    _assert_written(doc, 'a = "x"\nb = 2\n')


def test_the_constructors_make_the_kind_they_name() raises:
    var s = TomlValue(string="text")
    assert_true(s.kind() == TomlKind.STRING)
    assert_equal(s.as_string(), "text")
    var n = TomlValue(integer=-7)
    assert_true(n.kind() == TomlKind.INTEGER)
    assert_equal(n.as_int(), -7)
    var t = TomlValue(boolean=True)
    assert_true(t.kind() == TomlKind.BOOLEAN)
    assert_true(t.as_bool())
    var names = List[String]()
    names.append("x")
    names.append("y")
    var array = TomlValue(strings=names)
    assert_true(array.kind() == TomlKind.ARRAY)
    assert_equal(len(array), 2)
    assert_equal(array.at(0).as_string(), "x")
    assert_equal(array.at(1).as_string(), "y")
    var table = _table()
    assert_true(table.kind() == TomlKind.TABLE)
    assert_equal(len(table), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
