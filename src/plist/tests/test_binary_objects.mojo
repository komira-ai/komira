# =============================================================================
# plist/tests/test_binary_objects.mojo — each binary object read, at each
# size and length form, and each object refusal by exact message.
# =============================================================================
#
# The lists are built here, object by object (`_bplist`: the magic, the
# objects in order from byte 8, an offset table and a trailer), so each case
# holds exactly the bytes it is about. Holds integers of 1, 2, 4, 8 and 16
# bytes, reals of 4 and 8, dates at both ends of their range and rounded
# to the nanosecond, data and
# strings with the length in the marker and after it, UTF-16 with surrogate
# pairs, UIDs, arrays and dictionaries, every valid entry and reference
# size; and the refusals: unknown markers, contents that run into the
# trailer, strings that are not UTF-8 or UTF-16, references past the table,
# keys that are not strings, recursion, nesting at `MAX_NESTING` and one
# past it, and the value bound at the list's size and one past it.
# =============================================================================

from std.math import inf, isnan, nan
from std.memory import bitcast
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from plist import (
    MAX_NESTING,
    PlistError,
    PlistKind,
    PlistRefusal,
    PlistValue,
    read_plist_binary,
)


def _append_be(mut out: List[UInt8], value: UInt64, size: Int):
    for i in range(size - 1, -1, -1):
        out.append(UInt8((value >> UInt64(8 * i)) & 0xFF))


def _bplist(
    objects: List[List[UInt8]],
    top: Int = 0,
    ref_size: Int = 1,
    offset_size: Int = 1,
) -> List[UInt8]:
    """A binary list of `objects`, in order from byte 8, with an offset table
    of `offset_size`-byte entries after them and the trailer."""
    var out: List[UInt8] = [0x62, 0x70, 0x6C, 0x69, 0x73, 0x74, 0x30, 0x30]
    var offsets = List[Int]()
    for i in range(len(objects)):
        offsets.append(len(out))
        for j in range(len(objects[i])):
            out.append(objects[i][j])
    var table = len(out)
    for i in range(len(offsets)):
        _append_be(out, UInt64(offsets[i]), offset_size)
    for _ in range(6):
        out.append(0)
    out.append(UInt8(offset_size))
    out.append(UInt8(ref_size))
    _append_be(out, UInt64(len(objects)), 8)
    _append_be(out, UInt64(top), 8)
    _append_be(out, UInt64(table), 8)
    return out^


def _one(object: List[UInt8]) -> List[UInt8]:
    """A list whose only object, the top one, is `object` at byte 8."""
    var objects = List[List[UInt8]]()
    objects.append(object.copy())
    return _bplist(objects)


def _collection(marker: UInt8, refs: List[Int], ref_size: Int = 1) -> List[UInt8]:
    """An array (0xA) or dictionary (0xD) marker with its length and
    `refs`; a dictionary's `refs` are its keys then its values."""
    var out = List[UInt8]()
    var length = len(refs) if marker == 0xA else len(refs) // 2
    if length < 15:
        out.append((marker << 4) | UInt8(length))
    else:
        out.append((marker << 4) | 0x0F)
        out.append(0x10)
        out.append(UInt8(length))
    for i in range(len(refs)):
        _append_be(out, UInt64(refs[i]), ref_size)
    return out^


def _ascii(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.append(0x50 | UInt8(text.byte_length()))
    for b in text.as_bytes():
        out.append(b)
    return out^


def _read(bytes: List[UInt8]) raises -> PlistValue:
    return read_plist_binary(Span(bytes))


def _refusal(bytes: List[UInt8]) raises -> PlistError:
    try:
        _ = read_plist_binary(Span(bytes))
    except e:
        return e^
    raise Error("read")


def _assert_refused(
    bytes: List[UInt8], refusal: PlistRefusal, message: String
) raises:
    var e = _refusal(bytes)
    assert_equal(String(e.refusal), String(refusal))
    assert_equal(e.message, message)


def _marker_refused(object: List[UInt8]) raises:
    var hex = String()
    var digits = String("0123456789ABCDEF")
    var high = Int(object[0] >> 4)
    var low = Int(object[0] & 0x0F)
    hex += String(digits[byte=high : high + 1])
    hex += String(digits[byte=low : low + 1])
    _assert_refused(
        _one(object),
        PlistRefusal.BAD_OBJECT,
        String(
            "the object at byte 8 has the marker 0x",
            hex,
            ", which this reader does not read",
        ),
    )


# =============================================================================
# Scalars.
# =============================================================================


def test_booleans_read() raises:
    assert_true(_read(_one([0x09])).as_bool())
    assert_false(_read(_one([0x08])).as_bool())


def test_each_integer_size_reads() raises:
    assert_equal(_read(_one([0x10, 0xFF])).as_signed(), 255)
    assert_equal(_read(_one([0x11, 0x01, 0x00])).as_signed(), 256)
    assert_equal(
        _read(_one([0x12, 0xFF, 0xFF, 0xFF, 0xFF])).as_signed(), 4_294_967_295
    )
    # Eight bytes are signed, as Apple writes a negative integer.
    assert_equal(
        _read(_one([0x13, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])).as_signed(),
        -1,
    )
    assert_equal(
        _read(_one([0x13, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])).as_signed(),
        Int64.MAX,
    )
    # Sixteen bytes carry an unsigned integer above the signed range.
    var wide: List[UInt8] = [0x14, 0, 0, 0, 0, 0, 0, 0, 0]
    for _ in range(8):
        wide.append(0xFF)
    assert_equal(_read(_one(wide)).as_unsigned(), UInt64.MAX)


def test_a_sixteen_byte_integer_outside_the_unsigned_range_is_refused() raises:
    var high: List[UInt8] = [0x14, 0, 0, 0, 0, 0, 0, 0, 1]
    for _ in range(8):
        high.append(0)
    _assert_refused(
        _one(high),
        PlistRefusal.INTEGER_RANGE,
        "the 16-byte integer at byte 8 is outside the 64-bit unsigned range",
    )
    var negative: List[UInt8] = [0x14]
    for _ in range(16):
        negative.append(0xFF)
    _assert_refused(
        _one(negative),
        PlistRefusal.INTEGER_RANGE,
        "the 16-byte integer at byte 8 is outside the 64-bit unsigned range",
    )


def test_reals_of_four_and_eight_bytes_read() raises:
    # 1.5 as a float32, -2.25 as a float64.
    assert_equal(_read(_one([0x22, 0x3F, 0xC0, 0x00, 0x00])).as_real(), 1.5)
    assert_equal(
        _read(_one([0x23, 0xC0, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])).as_real(),
        -2.25,
    )
    var single_nan = _read(_one([0x22, 0x7F, 0xC0, 0x00, 0x00])).as_real()
    assert_true(isnan(single_nan))


def _date_object(seconds: Float64) -> List[UInt8]:
    var out: List[UInt8] = [0x33]
    _append_be(out, bitcast[DType.uint64](seconds), 8)
    return out^


def _date(seconds: Float64) raises -> String:
    return String(_read(_one(_date_object(seconds))).as_date())


def test_dates_read_from_seconds_since_2001() raises:
    assert_equal(_date(0.0), "2001-01-01T00:00:00Z")
    assert_equal(_date(1.25), "2001-01-01T00:00:01.25Z")
    assert_equal(_date(-0.5), "2000-12-31T23:59:59.5Z")
    assert_equal(_date(-978_307_200.0), "1970-01-01T00:00:00Z")
    # The ends of the years -9999 to 9999.
    assert_equal(_date(252_423_993_599.0), "9999-12-31T23:59:59Z")
    assert_equal(_date(-378_683_424_000.0), "-9999-01-01T00:00:00Z")


def test_a_date_is_rounded_to_the_nearest_nanosecond_a_tie_to_even() raises:
    # 2^-10 seconds is 976,562.5 ns, a tie: kept even; 3 * 2^-10 is
    # 2,929,687.5 ns: rounded up to even.
    assert_equal(_date(0.0009765625), "2001-01-01T00:00:00.000976562Z")
    assert_equal(_date(0.0029296875), "2001-01-01T00:00:00.002929688Z")
    assert_equal(_date(-0.0009765625), "2000-12-31T23:59:59.999023438Z")
    # 0.75 ns rounds up to 1; a fraction that rounds to a whole second
    # carries into the seconds.
    assert_equal(_date(7.5e-10), "2001-01-01T00:00:00.000000001Z")
    assert_equal(_date(0.9999999996), "2001-01-01T00:00:01Z")
    # The double nearest 790,000,000.6 is 790,000,000.600000023841...:
    # rounded up to the nanosecond, not cut.
    assert_equal(_date(790_000_000.6), "2026-01-13T12:26:40.600000024Z")
    assert_equal(_date(0.3), "2001-01-01T00:00:00.3Z")
    assert_equal(_date(-1.1), "2000-12-31T23:59:58.9Z")
    # Under half a nanosecond, the smallest double included, is no time.
    assert_equal(_date(1.0e-10), "2001-01-01T00:00:00Z")
    assert_equal(
        _date(bitcast[DType.float64](UInt64(1))), "2001-01-01T00:00:00Z"
    )


def test_a_date_outside_the_range_or_not_finite_is_refused() raises:
    var bad: List[Float64] = [
        252_423_993_600.0,
        -378_683_424_001.0,
        1.0e13,
        inf[DType.float64](),
        -inf[DType.float64](),
        nan[DType.float64](),
    ]
    for i in range(len(bad)):
        var e = _refusal(_one(_date_object(bad[i])))
        assert_equal(String(e.refusal), "BAD_DATE")
        assert_true(e.message.startswith("the date at byte 8 is "), e.message)
        assert_true(
            e.message.endswith(
                " seconds from 2001-01-01, outside the years -9999 to 9999"
            ),
            e.message,
        )


def test_data_reads_with_its_length_in_the_marker_and_after_it() raises:
    assert_equal(len(_read(_one([0x40])).as_data()), 0)
    var four = _read(_one([0x44, 1, 2, 3, 4])).as_data()
    assert_equal(len(four), 4)
    assert_equal(four[3], 4)
    for size_byte in range(4):
        # The length 20 as an integer of 1, 2, 4 and 8 bytes.
        var object: List[UInt8] = [0x4F, UInt8(0x10 | size_byte)]
        _append_be(object, 20, 1 << size_byte)
        for i in range(20):
            object.append(UInt8(i))
        var data = _read(_one(object)).as_data()
        assert_equal(len(data), 20)
        assert_equal(data[19], 19)


def test_strings_read_in_both_forms() raises:
    assert_equal(_read(_one(_ascii("abc"))).as_string(), "abc")
    assert_equal(_read(_one([0x50])).as_string(), "")
    # The ASCII form is read as UTF-8, as Rust's crate reads it.
    assert_equal(_read(_one([0x52, 0xC3, 0xA9])).as_string(), "é")
    # UTF-16 big-endian: one, two and three UTF-8 bytes, and a pair.
    assert_equal(
        _read(_one([0x63, 0x00, 0x41, 0x00, 0xE9, 0x27, 0x13])).as_string(),
        "Aé✓",
    )
    assert_equal(
        _read(_one([0x62, 0xD8, 0x3C, 0xDF, 0x4E])).as_string(), "🍎"
    )
    var long: List[UInt8] = [0x6F, 0x10, 0x10]
    for _ in range(16):
        long.append(0x00)
        long.append(0x7A)
    assert_equal(_read(_one(long)).as_string(), "zzzzzzzzzzzzzzzz")
    var ascii_long: List[UInt8] = [0x5F, 0x10, 0x10]
    for _ in range(16):
        ascii_long.append(0x79)
    assert_equal(_read(_one(ascii_long)).as_string(), "yyyyyyyyyyyyyyyy")


def test_utf16_reads_at_each_boundary_of_utf8_and_the_surrogates() raises:
    # The last and first unit of each UTF-8 length, the units around the
    # surrogates, and the lowest and highest pair.
    var units: List[Int] = [
        0x007F,
        0x0080,
        0x07FF,
        0x0800,
        0xD7FF,
        0xE000,
        0xFFFF,
        0xD800,
        0xDC00,
        0xDBFF,
        0xDFFF,
    ]
    var object: List[UInt8] = [0x6B]
    for i in range(len(units)):
        _append_be(object, UInt64(units[i]), 2)
    assert_equal(
        _read(_one(object)).as_string(),
        String(
            chr(0x7F),
            chr(0x80),
            chr(0x7FF),
            chr(0x800),
            chr(0xD7FF),
            chr(0xE000),
            chr(0xFFFF),
            chr(0x10000),
            chr(0x10FFFF),
        ),
    )


def test_the_top_object_is_the_one_the_trailer_names() raises:
    var objects = List[List[UInt8]]()
    objects.append(_ascii("first"))
    objects.append(_ascii("second"))
    objects.append([0x09])
    assert_equal(_read(_bplist(objects, top=1)).as_string(), "second")
    assert_true(_read(_bplist(objects, top=2)).as_bool())


def test_a_string_that_is_not_utf8_or_utf16_is_refused() raises:
    _assert_refused(
        _one([0x52, 0x41, 0xFF]),
        PlistRefusal.BAD_STRING,
        "the string at byte 8 is not UTF-8",
    )
    var not_utf16: List[List[UInt8]] = [
        # A high surrogate at the end.
        [0x61, 0xD8, 0x3C],
        # A high surrogate before what is not a low one.
        [0x62, 0xD8, 0x3C, 0x00, 0x41],
        # A high surrogate before another high one.
        [0x62, 0xD8, 0x3C, 0xDB, 0xFF],
        [0x62, 0xD8, 0x3C, 0xE0, 0x00],
        # A low surrogate alone.
        [0x61, 0xDC, 0x00],
        [0x61, 0xDF, 0xFF],
    ]
    for i in range(len(not_utf16)):
        _assert_refused(
            _one(not_utf16[i]),
            PlistRefusal.BAD_STRING,
            "the string at byte 8 is not UTF-16",
        )


def test_uids_of_one_to_eight_bytes_read() raises:
    assert_equal(_read(_one([0x80, 0x2A])).as_uid(), 42)
    assert_equal(_read(_one([0x81, 0x01, 0x00])).as_uid(), 256)
    var widest: List[UInt8] = [0x87]
    for _ in range(8):
        widest.append(0xFF)
    assert_equal(_read(_one(widest)).as_uid(), UInt64.MAX)
    assert_true(_read(_one([0x80, 0x2A])).kind() == PlistKind.UID)


def test_each_marker_this_reader_does_not_read_is_refused() raises:
    var markers: List[UInt8] = [
        0x00,  # null
        0x0C,
        0x0F,  # fill
        0x15,  # an integer of 32 bytes
        0x1F,
        0x21,  # a real of 2 bytes
        0x24,
        0x30,
        0x34,
        0x70,
        0x88,  # a UID of 9 bytes
        0x90,
        0xB0,
        0xC0,  # a set
        0xE0,
        0xF0,
    ]
    for i in range(len(markers)):
        var object: List[UInt8] = [markers[i]]
        for _ in range(16):
            object.append(0)
        _marker_refused(object)


def test_content_that_runs_into_the_trailer_is_refused() raises:
    var huge: List[UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
    var cases = List[List[UInt8]]()
    for marker in [0x4F, 0x5F, 0x6F, 0xAF, 0xDF]:
        var object: List[UInt8] = [UInt8(marker), 0x13]
        object.extend(huge.copy())
        cases.append(object^)
    # Scalars whose fixed size passes the trailer: the marker is the last
    # object byte, and the table of one entry then the trailer follow.
    cases.append([0x13])
    cases.append([0x14])
    cases.append([0x23])
    cases.append([0x33])
    cases.append([0x87])
    cases.append([0x22])
    cases.append([0x11])
    # A length whose own integer passes the trailer.
    cases.append([0x4F])
    for i in range(len(cases)):
        _assert_refused(
            _one(cases[i]),
            PlistRefusal.BAD_OBJECT,
            "the object at byte 8 runs into the trailer",
        )
    # A length that fits, but the content that follows does not.
    _assert_refused(
        _one([0x4F, 0x10, 0x30, 0x00]),
        PlistRefusal.BAD_OBJECT,
        "the object at byte 8 runs into the trailer",
    )


# =============================================================================
# Arrays and dictionaries.
# =============================================================================


def test_arrays_and_dictionaries_read_in_order() raises:
    var objects = List[List[UInt8]]()
    objects.append(_collection(0xD, [1, 2, 3, 4]))
    objects.append(_ascii("b"))
    objects.append(_ascii("a"))
    objects.append(_collection(0xA, [4, 4]))
    objects.append([0x10, 0x07])
    var top = _read(_bplist(objects))
    var keys = top.keys()
    assert_equal(len(keys), 2)
    assert_equal(keys[0], "b")
    assert_equal(keys[1], "a")
    assert_equal(len(top.get("b")), 2)
    assert_equal(top.get("b").at(1).as_signed(), 7)
    assert_equal(top.get("a").as_signed(), 7)


def test_a_key_given_twice_keeps_its_first_place_and_last_value() raises:
    var objects = List[List[UInt8]]()
    objects.append(_collection(0xD, [1, 2, 1, 3, 3, 4]))
    objects.append(_ascii("k"))
    objects.append(_ascii("j"))
    objects.append([0x10, 0x01])
    objects.append([0x10, 0x02])
    var top = _read(_bplist(objects))
    var keys = top.keys()
    assert_equal(len(keys), 2)
    assert_equal(keys[0], "k")
    assert_equal(top.get("k").as_signed(), 2)
    assert_equal(top.get("j").as_signed(), 1)


def test_collections_longer_than_fifteen_read() raises:
    var objects = List[List[UInt8]]()
    var refs = List[Int]()
    for _ in range(16):
        refs.append(1)
    objects.append(_collection(0xA, refs))
    objects.append([0x09])
    var array = _read(_bplist(objects))
    assert_equal(len(array), 16)
    assert_true(array.at(15).as_bool())
    # A dictionary of 15 keys: its length follows the marker too.
    objects = List[List[UInt8]]()
    var pairs = List[Int]()
    for i in range(15):
        pairs.append(1 + i)
    for _ in range(15):
        pairs.append(16)
    objects.append(_collection(0xD, pairs))
    var letters = String("abcdefghijklmno")
    for i in range(15):
        objects.append(_ascii(String(letters[byte=i : i + 1])))
    objects.append([0x08])
    var dictionary = _read(_bplist(objects))
    assert_equal(len(dictionary), 15)
    assert_false(dictionary.get("o").as_bool())


def test_every_entry_and_reference_size_reads() raises:
    for offset_size in [1, 2, 3, 4, 8]:
        for ref_size in [1, 2, 3, 4, 8]:
            var objects = List[List[UInt8]]()
            var refs: List[Int] = [1, 2]
            objects.append(_collection(0xA, refs, ref_size))
            objects.append(_ascii("x"))
            objects.append([0x09])
            var value = _read(
                _bplist(objects, ref_size=ref_size, offset_size=offset_size)
            )
            assert_equal(value.at(0).as_string(), "x")
            assert_true(value.at(1).as_bool())


def test_a_reference_past_the_table_is_refused() raises:
    var objects = List[List[UInt8]]()
    objects.append(_collection(0xA, [1, 2]))
    objects.append([0x09])
    _assert_refused(
        _bplist(objects),
        PlistRefusal.BAD_REFERENCE,
        "the object at byte 8 refers to object 2, not one of the 2 objects",
    )
    objects = List[List[UInt8]]()
    objects.append(_collection(0xD, [1, 255]))
    objects.append(_ascii("k"))
    _assert_refused(
        _bplist(objects),
        PlistRefusal.BAD_REFERENCE,
        "the object at byte 8 refers to object 255, not one of the 2 objects",
    )


def test_a_key_that_is_not_a_string_is_refused() raises:
    var objects = List[List[UInt8]]()
    objects.append(_collection(0xD, [1, 1]))
    objects.append([0x10, 0x01])
    _assert_refused(
        _bplist(objects),
        PlistRefusal.BAD_STRUCTURE,
        "the dictionary at byte 8 has a key of the kind integer, not a string",
    )


def test_a_collection_that_holds_itself_is_refused() raises:
    var objects = List[List[UInt8]]()
    objects.append(_collection(0xA, [0]))
    _assert_refused(
        _bplist(objects),
        PlistRefusal.RECURSIVE_OBJECT,
        "the object at byte 8 holds itself",
    )
    # Through a dictionary below it.
    objects = List[List[UInt8]]()
    objects.append(_collection(0xA, [1]))
    objects.append(_collection(0xD, [2, 0]))
    objects.append(_ascii("k"))
    _assert_refused(
        _bplist(objects),
        PlistRefusal.RECURSIVE_OBJECT,
        "the object at byte 8 holds itself",
    )


def test_a_collection_held_twice_but_not_in_itself_reads() raises:
    var objects = List[List[UInt8]]()
    objects.append(_collection(0xA, [1, 1]))
    objects.append(_collection(0xA, [2]))
    objects.append([0x09])
    var value = _read(_bplist(objects))
    assert_equal(len(value), 2)
    assert_true(value.at(0) == value.at(1))
    assert_true(value.at(1).at(0).as_bool())


def _chain(levels: Int) -> List[UInt8]:
    """Arrays nested `levels` deep, the innermost empty."""
    var objects = List[List[UInt8]]()
    for i in range(levels - 1):
        objects.append(_collection(0xA, [i + 1]))
    objects.append(_collection(0xA, List[Int]()))
    return _bplist(objects, offset_size=2)


def test_arrays_nest_up_to_the_bound() raises:
    var value = _read(_chain(MAX_NESTING))
    var depth = 1
    while len(value) > 0:
        var inner = value.at(0).copy()
        value = inner^
        depth += 1
    assert_equal(depth, MAX_NESTING)
    _assert_refused(
        _chain(MAX_NESTING + 1),
        PlistRefusal.NESTING_TOO_DEEP,
        "arrays and dictionaries nest deeper than 128",
    )


def _fan(outer: Int, inner: Int) -> List[UInt8]:
    """An array of `outer` references to one array of `inner` references to
    one `true`: 1 + outer + outer * inner values from three objects."""
    var objects = List[List[UInt8]]()
    var outer_refs = List[Int]()
    for _ in range(outer):
        outer_refs.append(1)
    objects.append(_collection(0xA, outer_refs))
    var inner_refs = List[Int]()
    for _ in range(inner):
        inner_refs.append(2)
    objects.append(_collection(0xA, inner_refs))
    objects.append([0x09])
    return _bplist(objects)


def test_values_are_bounded_by_the_size_of_the_list() raises:
    # 1 + 6 + 6 * 9 = 61 values from 61 bytes: at the bound, read.
    var at_bound = _fan(6, 9)
    assert_equal(len(at_bound), 61)
    var value = _read(at_bound)
    assert_equal(len(value), 6)
    assert_equal(len(value.at(5)), 9)
    # 1 + 4 + 4 * 16 = 69 values from 68 bytes: one past, refused.
    var past = _fan(4, 16)
    assert_equal(len(past), 68)
    _assert_refused(
        past,
        PlistRefusal.TOO_MANY_VALUES,
        "the list builds more values than its 68 bytes",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
