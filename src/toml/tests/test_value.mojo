# =============================================================================
# toml/tests/test_value.mojo — reading a parsed document: kinds, accessors,
# key order, references into the tree, and the text of dates and times.
# =============================================================================
#
# Holds that each of the ten kinds reads through its accessor and refuses the
# others with `WRONG_KIND` (no line, no column, an exact message); that a
# missing key and an index past the end are refused by name; that a table's
# keys come back in the order each was first defined, the tables headers and
# dotted keys make included; that `get` and `at` reach into nested tables and
# arrays of tables; that a copy stands alone; that every refusal and kind
# writes its name; and that a date or time writes its RFC 3339 text, with a
# fraction trimmed of trailing zeros and cut after nine digits.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from toml import (
    TomlDateTime,
    TomlError,
    TomlKind,
    TomlRefusal,
    TomlValue,
    parse_toml,
)


def _doc(text: String) raises -> TomlValue:
    return parse_toml(text.as_bytes())


comptime _ALL_KINDS = """s = "x"
i = -5
f = 1.5
b = true
odt = 2027-05-27T07:32:00Z
ldt = 2027-05-27T07:32:00
ld = 2027-05-27
lt = 07:32:00
a = [1, "two"]
t = { k = 1 }
"""


def test_each_kind_reads_through_its_accessor() raises:
    var doc = _doc(_ALL_KINDS)
    assert_true(doc.kind() == TomlKind.TABLE)
    assert_equal(doc.get("s").as_string(), "x")
    assert_equal(doc.get("i").as_int(), -5)
    assert_equal(doc.get("f").as_float(), 1.5)
    assert_equal(doc.get("b").as_bool(), True)
    assert_equal(String(doc.get("odt").as_datetime()), "2027-05-27T07:32:00Z")
    assert_equal(String(doc.get("ldt").as_datetime()), "2027-05-27T07:32:00")
    assert_equal(String(doc.get("ld").as_datetime()), "2027-05-27")
    assert_equal(String(doc.get("lt").as_datetime()), "07:32:00")
    assert_equal(doc.get("a").at(1).as_string(), "two")
    assert_equal(doc.get("t").get("k").as_int(), 1)
    assert_equal(len(doc), 10)
    assert_equal(len(doc.get("a")), 2)
    assert_equal(len(doc.get("t")), 1)
    assert_equal(len(doc.get("s")), 0)


def test_each_kind_writes_its_name() raises:
    var doc = _doc(_ALL_KINDS)
    var keys = doc.keys()
    var names = List[String]()
    for i in range(len(keys)):
        names.append(String(doc.get(keys[i]).kind()))
    assert_equal(len(names), 10)
    assert_equal(names[0], "string")
    assert_equal(names[1], "integer")
    assert_equal(names[2], "float")
    assert_equal(names[3], "boolean")
    assert_equal(names[4], "offset date-time")
    assert_equal(names[5], "local date-time")
    assert_equal(names[6], "local date")
    assert_equal(names[7], "local time")
    assert_equal(names[8], "array")
    assert_equal(names[9], "table")
    for i in range(len(keys)):
        var datetime = i >= 4 and i <= 7
        assert_equal(doc.get(keys[i]).kind().is_datetime(), datetime)


def _wrong_kind_text(v: TomlValue, which: Int) raises -> String:
    """The text of the error accessor `which` raises on `v`."""
    try:
        if which == 0:
            _ = v.as_string()
        elif which == 1:
            _ = v.as_int()
        elif which == 2:
            _ = v.as_float()
        elif which == 3:
            _ = v.as_bool()
        elif which == 4:
            _ = v.as_datetime()
        elif which == 5:
            _ = v.keys()
        elif which == 6:
            _ = v.get("k")
        else:
            _ = v.at(0)
    except e:
        assert_true(e.refusal == TomlRefusal.WRONG_KIND)
        assert_equal(e.line, 0)
        assert_equal(e.column, 0)
        return String(e)
    raise Error("the accessor did not refuse")


def test_an_accessor_of_another_kind_is_refused_without_a_place() raises:
    var doc = _doc(_ALL_KINDS)
    assert_equal(
        _wrong_kind_text(doc.get("i"), 0), "expected string, found integer"
    )
    assert_equal(
        _wrong_kind_text(doc.get("s"), 1), "expected integer, found string"
    )
    assert_equal(
        _wrong_kind_text(doc.get("i"), 2), "expected float, found integer"
    )
    assert_equal(
        _wrong_kind_text(doc.get("f"), 3), "expected boolean, found float"
    )
    assert_equal(
        _wrong_kind_text(doc.get("b"), 4),
        "expected a date or time, found boolean",
    )
    assert_equal(
        _wrong_kind_text(doc.get("a"), 5), "expected table, found array"
    )
    assert_equal(
        _wrong_kind_text(doc.get("lt"), 6), "expected table, found local time"
    )
    assert_equal(
        _wrong_kind_text(doc.get("t"), 7), "expected array, found table"
    )
    assert_false(doc.get("a").has("k"))
    assert_false(doc.get("s").has("k"))


def test_a_missing_key_and_an_index_past_the_end_are_refused() raises:
    var doc = _doc('a = [1]\n[t]\nx = 1\n')
    var refused = False
    try:
        _ = doc.get("t").get("y\"z")
    except e:
        refused = True
        assert_true(e.refusal == TomlRefusal.NO_SUCH_KEY)
        assert_equal(e.line, 0)
        assert_equal(String(e), 'the table has no key "y\\"z"')
    assert_true(refused, "a missing key was read")
    var indexes: List[Int] = [1, -1]
    for i in range(len(indexes)):
        var index = indexes[i]
        refused = False
        try:
            _ = doc.get("a").at(index)
        except e:
            refused = True
            assert_true(e.refusal == TomlRefusal.INDEX_OUT_OF_RANGE)
            assert_equal(e.column, 0)
            assert_equal(
                String(e),
                String("index ", index, " is outside the array of 1 elements"),
            )
        assert_true(refused, "an index past the end was read")


def _joined(keys: List[String]) -> String:
    var out = String()
    for i in range(len(keys)):
        if i > 0:
            out += ","
        out += keys[i]
    return out


def test_keys_come_back_in_the_order_each_was_first_defined() raises:
    var doc = _doc(
        "z = 1\nx.b = 1\nx.a = 2\na = 2\n[m]\n[b.c]\n[p.q]\n[p]\nr = 1\n"
    )
    assert_equal(_joined(doc.keys()), "z,x,a,m,b,p")
    assert_equal(_joined(doc.get("x").keys()), "b,a")
    assert_equal(_joined(doc.get("b").keys()), "c")
    assert_equal(_joined(doc.get("p").keys()), "q,r")
    assert_true(doc.has("m"))
    assert_false(doc.has("q"))


def test_get_and_at_reach_into_arrays_of_tables() raises:
    var doc = _doc(
        '[[fruits]]\nname = "apple"\n[fruits.physical]\ncolor = "red"\n'
        + '[[fruits.varieties]]\nname = "red delicious"\n'
        + '[[fruits]]\nname = "banana"\n'
    )
    ref fruits = doc.get("fruits")
    assert_equal(len(fruits), 2)
    assert_equal(fruits.at(0).get("physical").get("color").as_string(), "red")
    assert_equal(
        fruits.at(0).get("varieties").at(0).get("name").as_string(),
        "red delicious",
    )
    assert_equal(fruits.at(1).get("name").as_string(), "banana")
    assert_false(fruits.at(1).has("varieties"))


def test_a_copy_stands_alone() raises:
    var doc = _doc('t = { a = [1, { b = "x" }] }\n')
    var copy = doc.get("t").copy()
    doc = _doc("other = 1\n")
    assert_equal(copy.get("a").at(1).get("b").as_string(), "x")
    assert_false(doc.has("t"))


def test_every_refusal_writes_its_name() raises:
    var refusals: List[TomlRefusal] = [
        TomlRefusal.NOT_UTF8,
        TomlRefusal.CONTROL_CHARACTER,
        TomlRefusal.SYNTAX,
        TomlRefusal.UNTERMINATED_STRING,
        TomlRefusal.BAD_ESCAPE,
        TomlRefusal.BAD_NUMBER,
        TomlRefusal.INTEGER_OVERFLOW,
        TomlRefusal.BAD_DATETIME,
        TomlRefusal.DUPLICATE_KEY,
        TomlRefusal.NESTING_TOO_DEEP,
        TomlRefusal.WRONG_KIND,
        TomlRefusal.NO_SUCH_KEY,
        TomlRefusal.INDEX_OUT_OF_RANGE,
    ]
    var names = String()
    for i in range(len(refusals)):
        names += String(refusals[i], " ")
        assert_true(refusals[i] == refusals[i])
    assert_equal(
        names,
        "NOT_UTF8 CONTROL_CHARACTER SYNTAX UNTERMINATED_STRING BAD_ESCAPE"
        + " BAD_NUMBER INTEGER_OVERFLOW BAD_DATETIME DUPLICATE_KEY"
        + " NESTING_TOO_DEEP WRONG_KIND NO_SUCH_KEY INDEX_OUT_OF_RANGE ",
    )
    assert_false(TomlRefusal.SYNTAX == TomlRefusal.BAD_NUMBER)


def test_an_error_with_no_place_writes_its_message_alone() raises:
    var e = TomlError(TomlRefusal.WRONG_KIND, 0, 0, "the message")
    assert_equal(String(e), "the message")
    var placed = TomlError(TomlRefusal.SYNTAX, 2, 7, "the message")
    assert_equal(String(placed), "line 2, column 7: the message")


def _dt(text: String) raises -> TomlDateTime:
    return _doc(String("v = ", text, "\n")).get("v").as_datetime()


def test_dates_and_times_write_their_rfc_3339_text() raises:
    assert_equal(String(_dt("2027-05-27T07:32:00.120Z")), "2027-05-27T07:32:00.12Z")
    assert_equal(
        String(_dt("2027-05-27t07:32:00.123456789-08:00")),
        "2027-05-27T07:32:00.123456789-08:00",
    )
    assert_equal(String(_dt("07:32:00.1234567891234")), "07:32:00.123456789")
    assert_equal(String(_dt("07:32:00.000000001")), "07:32:00.000000001")
    assert_equal(String(_dt("07:32:00.0")), "07:32:00")
    assert_equal(
        String(_dt("2027-05-27 07:32:00+05:30")), "2027-05-27T07:32:00+05:30"
    )
    assert_equal(String(_dt("2030-01-01T00:00:00-00:00")), "2030-01-01T00:00:00Z")
    assert_equal(String(_dt("2027-01-01")), "2027-01-01")
    assert_equal(String(TomlDateTime()), "")


def test_dates_and_times_keep_each_field() raises:
    var d = _dt("2027-05-27T07:32:09.5-08:30")
    assert_equal(d.year, 2027)
    assert_equal(d.month, 5)
    assert_equal(d.day, 27)
    assert_equal(d.hour, 7)
    assert_equal(d.minute, 32)
    assert_equal(d.second, 9)
    assert_equal(d.nanosecond, 500_000_000)
    assert_equal(d.offset_minutes, -510)
    assert_true(d.has_date and d.has_time and d.has_offset)
    var t = _dt("23:59:59")
    assert_true(not t.has_date and t.has_time and not t.has_offset)
    assert_equal(t.year, 0)
    assert_true(_dt("2027-05-27T07:32:09.5-08:30") == d)
    assert_false(_dt("2027-05-27T07:32:09.5-08:00") == d)
    assert_false(_dt("2027-05-27T07:32:09.5") == d)
    # A value differing in any one field is not equal.
    var others: List[String] = [
        "2028-05-27T07:32:09.5-08:30",
        "2027-06-27T07:32:09.5-08:30",
        "2027-05-28T07:32:09.5-08:30",
        "2027-05-27T08:32:09.5-08:30",
        "2027-05-27T07:33:09.5-08:30",
        "2027-05-27T07:32:10.5-08:30",
        "2027-05-27T07:32:09.6-08:30",
    ]
    for i in range(len(others)):
        assert_false(_dt(others[i]) == d, others[i])
    assert_false(_dt("2027-05-27") == _dt("2027-05-27T00:00:00"))
    assert_false(_dt("2027-05-27T07:32:00") == _dt("2027-05-27T07:32:00Z"))
    var dated = TomlDateTime()
    dated.has_date = True
    assert_false(TomlDateTime() == dated)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
