# =============================================================================
# plist/tests/test_value.mojo — `PlistValue`, `PlistKind`, `PlistDate` and
# the refusals of their accessors and builders.
# =============================================================================
#
# Holds each kind through its accessor and every other accessor refused
# `WRONG_KIND` by exact message; integers at the ends of the signed and the
# unsigned range through `as_signed` and `as_unsigned`; dictionaries (a key
# inserted twice keeps its place, a missing key refused) and arrays (an
# index past either end refused); equality, which ignores a dictionary's key
# order and compares reals as doubles; copies that share nothing; the names
# every kind and refusal writes; and dates written as RFC 3339.
# =============================================================================

from std.math import nan
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from plist import PlistDate, PlistError, PlistKind, PlistRefusal, PlistValue


def _every_kind() raises -> List[PlistValue]:
    """One value of each kind, in `PlistKind` order."""
    var values = List[PlistValue]()
    var array = PlistValue(PlistKind.ARRAY)
    array.append(PlistValue(string="a"))
    values.append(array^)
    var dictionary = PlistValue(PlistKind.DICTIONARY)
    dictionary.insert("k", PlistValue(boolean=True))
    values.append(dictionary^)
    values.append(PlistValue(boolean=True))
    var bytes: List[UInt8] = [1, 2]
    values.append(PlistValue(data=bytes))
    values.append(PlistValue(date=PlistDate(unix_seconds=86400)))
    values.append(PlistValue(real=1.5))
    values.append(PlistValue(integer=-7))
    values.append(PlistValue(string="text"))
    values.append(PlistValue(uid=42))
    return values^


def _kind_names() -> List[String]:
    return [
        "array",
        "dictionary",
        "boolean",
        "data",
        "date",
        "real",
        "integer",
        "string",
        "uid",
    ]


def _refused(
    e: PlistError, refusal: PlistRefusal, message: String
) raises:
    assert_equal(String(e.refusal), String(refusal))
    assert_equal(e.message, message)
    assert_equal(String(e), message)


def _call(value: PlistValue, accessor: Int) raises PlistError:
    """Calls accessor number `accessor` (the order of `PlistKind`) on
    `value`."""
    if accessor == 0:
        _ = value.at(0)
    elif accessor == 1:
        _ = value.keys()
    elif accessor == 2:
        _ = value.as_bool()
    elif accessor == 3:
        _ = value.as_data()
    elif accessor == 4:
        _ = value.as_date()
    elif accessor == 5:
        _ = value.as_real()
    elif accessor == 6:
        _ = value.as_signed()
    elif accessor == 7:
        _ = value.as_string()
    else:
        _ = value.as_uid()


def _refusal_of_call(value: PlistValue, accessor: Int) raises -> PlistError:
    try:
        _call(value, accessor)
    except e:
        return e^
    raise Error("not refused")


def test_each_kind_reads_through_its_accessor() raises:
    var values = _every_kind()
    for i in range(len(values)):
        assert_true(values[i].kind() == PlistKind(i))
        _call(values[i], i)
    assert_equal(values[0].at(0).as_string(), "a")
    assert_equal(values[1].keys()[0], "k")
    assert_true(values[2].as_bool())
    assert_equal(len(values[3].as_data()), 2)
    assert_equal(values[4].as_date().unix_seconds, 86400)
    assert_equal(values[5].as_real(), 1.5)
    assert_equal(values[6].as_signed(), -7)
    assert_equal(values[7].as_string(), "text")
    assert_equal(values[8].as_uid(), 42)


def test_every_other_accessor_is_refused_with_the_kinds_named() raises:
    var values = _every_kind()
    var names = _kind_names()
    for i in range(len(values)):
        for accessor in range(len(values)):
            if accessor == i:
                continue
            _refused(
                _refusal_of_call(values[i], accessor),
                PlistRefusal.WRONG_KIND,
                String("expected ", names[accessor], ", found ", names[i]),
            )
    # `as_unsigned` and `get` refuse like their neighbours.
    var refused = False
    try:
        _ = values[7].as_unsigned()
    except e:
        refused = True
        assert_equal(e.message, "expected integer, found string")
    assert_true(refused, "not refused")
    refused = False
    try:
        _ = values[0].get("k")
    except e:
        refused = True
        assert_equal(e.message, "expected dictionary, found array")
    assert_true(refused, "not refused")


def test_each_kind_writes_its_name() raises:
    var names = _kind_names()
    for i in range(len(names)):
        assert_equal(String(PlistKind(i)), names[i])


def test_every_refusal_writes_its_name() raises:
    var names: List[String] = [
        "NOT_XML",
        "BAD_STRUCTURE",
        "BAD_INTEGER",
        "BAD_REAL",
        "BAD_DATE",
        "BAD_DATA",
        "BAD_MAGIC",
        "BAD_TRAILER",
        "BAD_OFFSET_TABLE",
        "BAD_REFERENCE",
        "BAD_OBJECT",
        "BAD_STRING",
        "RECURSIVE_OBJECT",
        "NESTING_TOO_DEEP",
        "TOO_MANY_VALUES",
        "INTEGER_RANGE",
        "WRONG_KIND",
        "NO_SUCH_KEY",
        "INDEX_OUT_OF_RANGE",
        "CONTROL_CHARACTER",
    ]
    for i in range(len(names)):
        assert_equal(String(PlistRefusal(i)), names[i])
        assert_true(PlistRefusal(i) == PlistRefusal(i))
    assert_false(PlistRefusal.BAD_TRAILER == PlistRefusal.BAD_OFFSET_TABLE)


# =============================================================================
# Integers.
# =============================================================================


def test_integers_at_the_ends_of_both_ranges() raises:
    var low = PlistValue(integer=Int64.MIN)
    assert_equal(low.as_signed(), Int64.MIN)
    var high = PlistValue(unsigned=UInt64.MAX)
    assert_equal(high.as_unsigned(), UInt64.MAX)
    var signed_max = PlistValue(integer=Int64.MAX)
    assert_equal(signed_max.as_signed(), Int64.MAX)
    assert_equal(signed_max.as_unsigned(), UInt64(Int64.MAX))
    var above = PlistValue(unsigned=UInt64(Int64.MAX) + 1)
    var refused = False
    try:
        _ = above.as_signed()
    except e:
        refused = True
        _refused(
            e,
            PlistRefusal.INTEGER_RANGE,
            "the integer 9223372036854775808 is above the 64-bit signed range",
        )
    assert_true(refused, "not refused")
    var zero = PlistValue(integer=0)
    assert_equal(zero.as_unsigned(), 0)
    var minus_one = PlistValue(integer=-1)
    refused = False
    try:
        _ = minus_one.as_unsigned()
    except e:
        refused = True
        _refused(e, PlistRefusal.INTEGER_RANGE, "the integer -1 is negative")
    assert_true(refused, "not refused")
    refused = False
    try:
        _ = low.as_unsigned()
    except e:
        refused = True
        assert_equal(e.message, "the integer -9223372036854775808 is negative")
    assert_true(refused, "not refused")


def test_an_integer_equals_the_same_number_however_it_was_built() raises:
    assert_true(PlistValue(integer=5) == PlistValue(unsigned=5))
    assert_true(
        PlistValue(integer=Int64.MAX) == PlistValue(unsigned=UInt64(Int64.MAX))
    )
    # -1 and 2^64 - 1 share their bits but not their sign.
    assert_false(PlistValue(integer=-1) == PlistValue(unsigned=UInt64.MAX))
    # A UID is not an integer of the same value.
    assert_false(PlistValue(uid=5) == PlistValue(integer=5))


# =============================================================================
# Dictionaries and arrays.
# =============================================================================


def test_a_key_inserted_again_keeps_its_place_and_takes_the_value() raises:
    var d = PlistValue(PlistKind.DICTIONARY)
    d.insert("b", PlistValue(integer=1))
    d.insert("a", PlistValue(integer=2))
    d.insert("b", PlistValue(string="again"))
    var keys = d.keys()
    assert_equal(len(keys), 2)
    assert_equal(keys[0], "b")
    assert_equal(keys[1], "a")
    assert_equal(d.get("b").as_string(), "again")
    assert_equal(len(d), 2)
    assert_true(d.has("a"))
    assert_false(d.has("c"))


def test_a_missing_key_is_refused_with_the_key_quoted() raises:
    var d = PlistValue(PlistKind.DICTIONARY)
    d.insert("a", PlistValue(boolean=True))
    var refused = False
    try:
        _ = d.get('say "hi"\n')
    except e:
        refused = True
        _refused(
            e,
            PlistRefusal.NO_SUCH_KEY,
            'the dictionary has no key "say \\"hi\\"\\u000A"',
        )
    assert_true(refused, "not refused")


def test_an_index_past_either_end_is_refused() raises:
    var a = PlistValue(PlistKind.ARRAY)
    a.append(PlistValue(integer=1))
    a.append(PlistValue(integer=2))
    assert_equal(a.at(1).as_signed(), 2)
    var indexes: List[Int] = [-1, 2]
    for k in range(len(indexes)):
        var index = indexes[k]
        var refused = False
        try:
            _ = a.at(index)
        except e:
            refused = True
            _refused(
                e,
                PlistRefusal.INDEX_OUT_OF_RANGE,
                String("index ", index, " is outside the array of 2 elements"),
            )
        assert_true(refused, "not refused")


def test_building_a_value_of_another_kind_is_refused() raises:
    var s = PlistValue(string="x")
    var refused = False
    try:
        s.append(PlistValue(integer=1))
    except e:
        refused = True
        _refused(e, PlistRefusal.WRONG_KIND, "expected array, found string")
    assert_true(refused, "not refused")
    refused = False
    try:
        s.insert("k", PlistValue(integer=1))
    except e:
        refused = True
        _refused(e, PlistRefusal.WRONG_KIND, "expected dictionary, found string")
    assert_true(refused, "not refused")


def test_scalars_have_no_members() raises:
    var s = PlistValue(string="abc")
    assert_equal(len(s), 0)
    assert_false(s.has("abc"))
    assert_equal(len(PlistValue(PlistKind.ARRAY)), 0)


def test_an_empty_value_of_each_kind() raises:
    assert_equal(PlistValue(PlistKind.STRING).as_string(), "")
    assert_false(PlistValue(PlistKind.BOOLEAN).as_bool())
    assert_equal(PlistValue(PlistKind.INTEGER).as_signed(), 0)
    assert_equal(PlistValue(PlistKind.REAL).as_real(), 0.0)
    assert_equal(len(PlistValue(PlistKind.DATA).as_data()), 0)
    assert_equal(String(PlistValue(PlistKind.DATE).as_date()), "1970-01-01T00:00:00Z")
    assert_equal(PlistValue(PlistKind.UID).as_uid(), 0)
    assert_equal(len(PlistValue(PlistKind.DICTIONARY).keys()), 0)


# =============================================================================
# Equality and copies.
# =============================================================================


def test_dictionaries_are_equal_in_any_key_order() raises:
    var a = PlistValue(PlistKind.DICTIONARY)
    a.insert("x", PlistValue(integer=1))
    a.insert("y", PlistValue(integer=2))
    var b = PlistValue(PlistKind.DICTIONARY)
    b.insert("y", PlistValue(integer=2))
    b.insert("x", PlistValue(integer=1))
    assert_true(a == b)
    b.insert("x", PlistValue(integer=3))
    assert_false(a == b)
    var c = PlistValue(PlistKind.DICTIONARY)
    c.insert("x", PlistValue(integer=1))
    c.insert("z", PlistValue(integer=2))
    assert_false(a == c)
    c.insert("y", PlistValue(integer=2))
    assert_false(a == c)


def test_values_of_each_kind_differ_by_value() raises:
    var values = _every_kind()
    for i in range(len(values)):
        for j in range(len(values)):
            assert_equal(values[i] == values[j], i == j, String(i, " ", j))
    var other = List[PlistValue]()
    var array = PlistValue(PlistKind.ARRAY)
    array.append(PlistValue(string="b"))
    other.append(array^)
    var dictionary = PlistValue(PlistKind.DICTIONARY)
    dictionary.insert("k", PlistValue(boolean=False))
    other.append(dictionary^)
    other.append(PlistValue(boolean=False))
    var bytes: List[UInt8] = [1, 3]
    other.append(PlistValue(data=bytes))
    other.append(
        PlistValue(date=PlistDate(unix_seconds=86400, nanoseconds=1))
    )
    other.append(PlistValue(real=2.5))
    other.append(PlistValue(integer=7))
    other.append(PlistValue(string="other"))
    other.append(PlistValue(uid=43))
    for i in range(len(values)):
        assert_false(values[i] == other[i], String(i))
        assert_true(values[i] != other[i], String(i))
    var longer = PlistValue(PlistKind.ARRAY)
    longer.append(PlistValue(string="a"))
    longer.append(PlistValue(string="a"))
    assert_false(values[0] == longer)


def test_a_nan_equals_nothing() raises:
    var a = PlistValue(real=nan[DType.float64]())
    assert_false(a == a.copy())
    assert_true(PlistValue(real=0.0) == PlistValue(real=-0.0))


def test_a_copy_stands_alone() raises:
    var a = PlistValue(PlistKind.DICTIONARY)
    var inner = PlistValue(PlistKind.ARRAY)
    inner.append(PlistValue(string="kept"))
    a.insert("list", inner^)
    var b = a.copy()
    b.insert("list", PlistValue(string="replaced"))
    b.insert("new", PlistValue(boolean=True))
    assert_equal(a.get("list").at(0).as_string(), "kept")
    assert_false(a.has("new"))
    assert_true(b.has("new"))


def _nested(text: String) raises -> PlistValue:
    """A dictionary holding an array holding an array holding `text`."""
    var deepest = PlistValue(PlistKind.ARRAY)
    deepest.append(PlistValue(string=text))
    var middle = PlistValue(PlistKind.ARRAY)
    middle.append(deepest^)
    var top = PlistValue(PlistKind.DICTIONARY)
    top.insert("list", middle^)
    return top^


def test_a_copy_owns_its_nested_values() raises:
    var a = _nested("deep")
    var b = a.copy()
    # The original and its whole tree are destroyed; the copy's nested
    # values are its own, so it still reads whole.
    a = PlistValue(string="gone")
    assert_equal(a.as_string(), "gone")
    assert_equal(b.get("list").at(0).at(0).as_string(), "deep")
    assert_true(b == _nested("deep"))
    assert_false(b == _nested("other"))


# =============================================================================
# Dates.
# =============================================================================


def test_dates_write_their_rfc_3339_text() raises:
    assert_equal(
        String(PlistDate(unix_seconds=1_788_265_845)), "2026-09-01T12:30:45Z"
    )
    assert_equal(
        String(PlistDate(unix_seconds=1_788_265_845, nanoseconds=500_000_000)),
        "2026-09-01T12:30:45.5Z",
    )
    assert_equal(
        String(PlistDate(unix_seconds=0, nanoseconds=1)),
        "1970-01-01T00:00:00.000000001Z",
    )
    assert_equal(String(PlistDate(unix_seconds=-1)), "1969-12-31T23:59:59Z")
    assert_equal(
        String(PlistDate(unix_seconds=951_782_400)), "2000-02-29T00:00:00Z"
    )
    assert_equal(
        String(PlistDate(unix_seconds=253_402_300_799)), "9999-12-31T23:59:59Z"
    )
    assert_equal(
        String(PlistDate(unix_seconds=-62_167_219_200)), "0000-01-01T00:00:00Z"
    )
    assert_equal(
        String(PlistDate(unix_seconds=-377_705_116_800)),
        "-9999-01-01T00:00:00Z",
    )


def test_dates_are_equal_to_the_nanosecond() raises:
    assert_true(PlistDate(unix_seconds=5) == PlistDate(unix_seconds=5))
    assert_false(PlistDate(unix_seconds=5) == PlistDate(unix_seconds=6))
    assert_false(
        PlistDate(unix_seconds=5) == PlistDate(unix_seconds=5, nanoseconds=1)
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
