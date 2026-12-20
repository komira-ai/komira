# An Arrow answer written as the SQL conformance corpus writes DuckDB's, and
# the corpus's difference line. Each expected spelling here is the pinned
# DuckDB's own (its CSV writer, TAB between cells), the same ones
# node/tests/conformance/render.test.ts holds for the TypeScript runner.
#
# Defects these catch: a float not at its shortest round-trip digits, or laid
# out other than positional from 1e-4 to below 1e16; a FLOAT that does not give
# up to the DOUBLE's digits where its search is unsure; a NaN or a zero that
# loses its sign; a decimal without exactly its scale's digits, at 128 and at
# 256 bits; a year before 1 without `(BC)`; a timestamp whose pre-epoch day is
# not floored, whose fraction keeps trailing zeros or whose zone is not +00 (or
# is, for an empty zone); a BLOB byte not as `\xHH`; a text cell not quoted
# where the CSV writer quotes it; a list element quoted where DuckDB does not,
# or not where it does; a header name repeated; rows not ordered by the UTF-8
# bytes of their cells with NULL first; a bool, a dictionary or any layout read
# without its slice offset; a refused type written as other text; a difference
# line that shows a line unescaped or counts the final LF wrongly.

from std.memory import bitcast
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from arrow.arrow_types import ArrowType
from arrow.boolean_array import BooleanArray
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch
from arrow.schema import Field
from arrow.table import Table
from byte_buffer.heap_region import HeapRegion

from komira_corpus_answer._bignat import BigNat
from komira_corpus_answer import (
    answer_difference,
    answer_text,
    answer_text_of_batches,
    corpus_blob_text,
    corpus_compare_rows,
    corpus_csv_cell,
    corpus_date_text,
    corpus_decimal_text,
    corpus_double_digits,
    corpus_float32_digits,
    corpus_float_layout,
    corpus_float_text,
    corpus_header_names,
    corpus_list_element,
    corpus_time_text,
    corpus_timestamp_text,
)
from komira_plan_harness.fixtures import (
    BatchBuilder,
    all_valid,
    bool_column,
    bytes_column,
    decimal_column,
    fixed_column,
    ints,
    list_column,
    sliced,
    small_decimal,
    string_column,
    utf8,
    validity_of,
    varlen_column,
)


def _answer(f: Field, var col: Column[HeapRegion]) raises -> String:
    var bb = BatchBuilder()
    bb.add(f, col^)
    return answer_text(Table.from_batch(bb.build()), False)


def _flags(a: Bool, b: Bool, c: Bool) -> List[Bool]:
    var v: List[Bool] = [a, b, c]
    return v^


def _d(bits: UInt64, want: String) raises:
    assert_equal(corpus_float_text(bits, False), want)


def _f(bits: UInt32, want: String) raises:
    assert_equal(corpus_float_text(UInt64(bits), True), want)


def _u64s(a: UInt64, b: UInt64, c: UInt64) -> List[UInt64]:
    var v: List[UInt64] = [a, b, c]
    return v^


# ---------------------------------------------------------------------------
# Floats
# ---------------------------------------------------------------------------


def test_double_is_shortest_round_trip_positional_from_1e_4_to_below_1e16() raises:
    _d(0x3FB999999999999A, "0.1")
    _d(0x3FF0000000000000, "1.0")
    _d(0x4002000000000000, "2.25")
    _d(0xC002000000000000, "-2.25")
    _d(0x405EDD2F1A9FBE77, "123.456")
    _d(0x3F1A36E2EB1C432D, "0.0001")
    _d(0x3EE4F8B588E368F1, "1e-05")
    _d(0x3E8421F5F40D8376, "1.5e-07")
    _d(0x430C6BF526340000, "1000000000000000.0")
    _d(0x4341C37937E08000, "1e+16")
    _d(0x4345EDDB25E04800, "1.2345e+16")
    _d(0x7E37E43C8800759C, "1e+300")
    _d(0x0000000000000001, "5e-324")
    _d(0x7FEFFFFFFFFFFFFF, "1.7976931348623157e+308")
    _d(0x3FE1FF026793F1BB, "0.5623790762907029")
    _d(0x4059000000000000, "100.0")
    _d(0x40C81CD6C8B43958, "12345.678")


def test_float_is_the_shortest_decimal_of_its_32_bit_value_or_the_doubles_where_that_search_is_unsure() raises:
    _f(0x3DCCCCCD, "0.1")
    _f(0x3E99999A, "0.3")
    _f(0x7F7FFFFF, "3.4028235e+38")
    # The least subnormal FLOAT, and the least normal one (an end of its
    # interval is half as far below).
    _f(0x00000001, "1e-45")
    _f(0x00800000, "1.1754944e-38")
    _f(0x4B800000, "16777216.0")
    _f(0x501502F9, "10000000000.0")
    _f(0x71800000, "1.2676506e+30")
    # Rounded up into one digit more: 9.99999968e-22 is 1e-21.
    _f(0x1C971DA0, "1e-21")
    # A tie of 1378041.7 and 1378041.8, and 155616600 on an end of the
    # interval: the DOUBLE's digits.
    _f(0x49A837CE, "1378041.75")
    _f(0x4D146856, "155616608.0")
    # Cut digits taken (nearer, or the only one inside), a carry taken, and
    # each end of the interval.
    _f(0x3B43D337, "0.0029880533")
    _f(0x4E7DD637, "1064668600.0")
    _f(0x2FC8AF78, "3.6504466e-10")
    _f(0x17D39903, "1.3674181e-24")
    _f(0x4D2C69DD, "180788688.0")
    _f(0x4CEA1804, "122732576.0")
    _f(0x49D12345, "1713256.6")
    # The sign is the bit's.
    _f(0xBDCCCCCD, "-0.1")


def test_nan_the_infinities_and_zero_keep_the_sign_their_bits_hold() raises:
    _d(0x7FF8000000000000, "nan")
    _d(0xFFF8000000000000, "-nan")
    _d(0x7FF0000000000000, "inf")
    _d(0xFFF0000000000000, "-inf")
    _d(0, "0.0")
    _d(0x8000000000000000, "-0.0")
    _f(0xFFC00000, "-nan")
    _f(0x7FC00000, "nan")
    _f(0xFF800000, "-inf")
    _f(0x7F800000, "inf")
    _f(0x80000000, "-0.0")
    _f(0, "0.0")


def test_float_digits_and_layout_are_exposed() raises:
    var d = corpus_double_digits(0.1)
    assert_equal(d.digits, "1")
    assert_equal(d.exp, -1)
    var w = corpus_double_digits(123.456)
    assert_equal(w.digits, "123456")
    assert_equal(w.exp, 2)
    var big = corpus_double_digits(1.0e16)
    assert_equal(big.digits, "1")
    assert_equal(big.exp, 16)
    var small = corpus_double_digits(0.00001)
    assert_equal(small.digits, "1")
    assert_equal(small.exp, -5)
    # 9.99999968e-22 carries into one digit more: the digits are `10`.
    var f = corpus_float32_digits(0x1C971DA0)
    assert_equal(f.digits, "10")
    assert_equal(f.exp, -21)
    # The sign bit of a FLOAT is not part of its digits.
    assert_equal(corpus_float32_digits(0xBDCCCCCD).digits, "1")
    assert_equal(corpus_float_layout("1200", 3), "1200.0")
    assert_equal(corpus_float_layout("12", 0), "1.2")
    assert_equal(corpus_float_layout("1", 0), "1.0")
    assert_equal(corpus_float_layout("15", 15), "1500000000000000.0")
    assert_equal(corpus_float_layout("15", 16), "1.5e+16")
    assert_equal(corpus_float_layout("1", -4), "0.0001")
    assert_equal(corpus_float_layout("1", -5), "1e-05")
    assert_equal(corpus_float_layout("123", -123), "1.23e-123")


def test_float_columns_are_read_at_their_slots_with_the_sign_of_their_bits() raises:
    var d = _u64s(0x3FF8000000000000, 0x8000000000000000, 0x4004000000000000)
    var valid = _flags(True, True, False)
    assert_equal(
        _answer(Field("d", ArrowType.FLOAT64, True), sliced(fixed_column(ArrowType.FLOAT64, 8, d, valid), 1)),
        "d\n-0.0\n\n",
    )
    var s = _u64s(0x3DCCCCCD, 0xFFC00000, 0x40000000)
    assert_equal(
        _answer(Field("f", ArrowType.FLOAT32, True), fixed_column(ArrowType.FLOAT32, 4, s, valid)),
        "f\n0.1\n-nan\n\n",
    )


# ---------------------------------------------------------------------------
# Integers, decimals, dates and times
# ---------------------------------------------------------------------------


def test_integers_of_every_width_are_their_digits_and_null_an_empty_cell() raises:
    var bb = BatchBuilder()
    var v2 = _flags(True, False, True)
    var i8: List[Int] = [-128, 99, 127]
    bb.add(Field("i8", ArrowType.INT8, True), fixed_column(ArrowType.INT8, 1, ints(i8), v2))
    var i16: List[Int] = [-32768, 1, 32767]
    bb.add(Field("i16", ArrowType.INT16, False), fixed_column(ArrowType.INT16, 2, ints(i16), all_valid(3)))
    var i32: List[Int] = [-2147483648, 1, 2147483647]
    bb.add(Field("i32", ArrowType.INT32, False), fixed_column(ArrowType.INT32, 4, ints(i32), all_valid(3)))
    var i64: List[Int] = [-9223372036854775807 - 1, 1, 9223372036854775807]
    bb.add(Field("i64", ArrowType.INT64, False), fixed_column(ArrowType.INT64, 8, ints(i64), all_valid(3)))
    bb.add(Field("u8", ArrowType.UINT8, False), fixed_column(ArrowType.UINT8, 1, _u64s(0, 1, 255), all_valid(3)))
    bb.add(Field("u16", ArrowType.UINT16, False), fixed_column(ArrowType.UINT16, 2, _u64s(0, 1, 65535), all_valid(3)))
    bb.add(Field("u32", ArrowType.UINT32, False), fixed_column(ArrowType.UINT32, 4, _u64s(0, 1, 4294967295), all_valid(3)))
    bb.add(
        Field("u64", ArrowType.UINT64, False),
        fixed_column(ArrowType.UINT64, 8, _u64s(0, 1, 0xFFFFFFFFFFFFFFFF), all_valid(3)),
    )
    var got = answer_text(Table.from_batch(bb.build()), False)
    assert_equal(
        got,
        "i8\ti16\ti32\ti64\tu8\tu16\tu32\tu64\n"
        "-128\t-32768\t-2147483648\t-9223372036854775808\t0\t0\t0\t0\n"
        "\t1\t1\t1\t1\t1\t1\t1\n"
        "127\t32767\t2147483647\t9223372036854775807\t255\t65535\t4294967295\t18446744073709551615\n",
    )


def test_a_decimal_has_exactly_its_scales_digits_at_128_and_at_256_bits() raises:
    assert_equal(corpus_decimal_text(False, "1250", 2), "12.50")
    assert_equal(corpus_decimal_text(True, "5", 2), "-0.05")
    assert_equal(corpus_decimal_text(False, "5", 0), "5")
    assert_equal(corpus_decimal_text(True, "7", -2), "-700")
    var d128 = List[List[UInt64]]()
    d128.append(small_decimal(1250, 2))
    d128.append(small_decimal(-5, 2))
    assert_equal(
        _answer(
            Field.decimal128("d", 12, 2, True),
            decimal_column(ArrowType.DECIMAL128, d128, 2, all_valid(2)),
        ),
        "d\n12.50\n-0.05\n",
    )
    var d256 = List[List[UInt64]]()
    var two_128: List[UInt64] = [0, 0, 1, 0]
    d256.append(two_128^)
    d256.append(small_decimal(-5, 4))
    assert_equal(
        _answer(
            Field.decimal256("d", 76, 3, True),
            decimal_column(ArrowType.DECIMAL256, d256, 3, all_valid(2)),
        ),
        "d\n340282366920938463463374607431768211.456\n-0.005\n",
    )


def test_a_date_is_yyyy_mm_dd_with_bc_after_a_year_before_1_and_five_digits_past_9999() raises:
    assert_equal(corpus_date_text(0), "1970-01-01")
    assert_equal(corpus_date_text(-1), "1969-12-31")
    assert_equal(corpus_date_text(19782), "2024-02-29")
    # The year 45 BC is year -44; 1 BC is year 0.
    assert_equal(corpus_date_text(-735525), "0045-03-15 (BC)")
    assert_equal(corpus_date_text(-719163), "0001-12-31 (BC)")
    assert_equal(corpus_date_text(3789391), "12345-01-01")
    var days: List[Int] = [19782, 0, 5]
    assert_equal(
        _answer(Field("d", ArrowType.DATE32, True), fixed_column(ArrowType.DATE32, 4, ints(days), _flags(True, False, True))),
        "d\n2024-02-29\n\n1970-01-06\n",
    )
    var ms: List[Int] = [-86400000, -1, 86399999]
    assert_equal(
        _answer(Field("d", ArrowType.DATE64, False), fixed_column(ArrowType.DATE64, 8, ints(ms), all_valid(3))),
        "d\n1969-12-31\n1969-12-31\n1970-01-01\n",
    )


def test_a_timestamp_is_its_date_and_clock_the_fraction_without_trailing_zeros_and_plus_00_for_a_zone() raises:
    assert_equal(corpus_timestamp_text(1704164645, 1, False), "2024-01-02 03:04:05")
    assert_equal(corpus_timestamp_text(1704164645120, 1000, False), "2024-01-02 03:04:05.12")
    assert_equal(corpus_timestamp_text(1704072615123456, 1000000, True), "2024-01-01 01:30:15.123456+00")
    assert_equal(
        corpus_timestamp_text(1704164645000000100, 1000000000, False), "2024-01-02 03:04:05.0000001"
    )
    # Before the epoch the day is floored: -1 microsecond is the last of
    # 1969-12-31.
    assert_equal(corpus_timestamp_text(-1, 1000000, False), "1969-12-31 23:59:59.999999")
    assert_equal(corpus_timestamp_text(-63549316800, 1, False), "0045-03-15 (BC) 12:00:00")
    assert_equal(corpus_timestamp_text(-63549316800, 1, True), "0045-03-15 (BC) 12:00:00+00")
    var one: List[Int] = [0, 1, 1704164645]
    var valid = all_valid(3)
    var bb = BatchBuilder()
    bb.add(
        Field.timestamp("utc", ArrowType.TIMESTAMP_US, "UTC", False),
        fixed_column(ArrowType.TIMESTAMP_US, 8, ints(one), valid),
    )
    bb.add(
        Field.timestamp("none", ArrowType.TIMESTAMP_US, "", False),
        fixed_column(ArrowType.TIMESTAMP_US, 8, ints(one), valid),
    )
    bb.add(Field("legacy", ArrowType.TIMESTAMP, False), fixed_column(ArrowType.TIMESTAMP, 8, ints(one), valid))
    bb.add(Field("s", ArrowType.TIMESTAMP_S, False), fixed_column(ArrowType.TIMESTAMP_S, 8, ints(one), valid))
    bb.add(
        Field.timestamp("ms", ArrowType.TIMESTAMP_MS, "Europe/Paris", False),
        fixed_column(ArrowType.TIMESTAMP_MS, 8, ints(one), valid),
    )
    bb.add(Field("ns", ArrowType.TIMESTAMP_NS, False), fixed_column(ArrowType.TIMESTAMP_NS, 8, ints(one), valid))
    assert_equal(
        answer_text(Table.from_batch(bb.build()), False),
        "utc\tnone\tlegacy\ts\tms\tns\n"
        "1970-01-01 00:00:00+00\t1970-01-01 00:00:00\t1970-01-01 00:00:00\t1970-01-01 00:00:00\t1970-01-01 00:00:00+00\t1970-01-01 00:00:00\n"
        "1970-01-01 00:00:00.000001+00\t1970-01-01 00:00:00.000001\t1970-01-01 00:00:00.000001\t1970-01-01 00:00:01\t1970-01-01 00:00:00.001+00\t1970-01-01 00:00:00.000000001\n"
        "1970-01-01 00:28:24.164645+00\t1970-01-01 00:28:24.164645\t1970-01-01 00:28:24.164645\t2024-01-02 03:04:05\t1970-01-20 17:22:44.645+00\t1970-01-01 00:00:01.704164645\n",
    )


def test_a_time_of_day_is_hh_mm_ss_with_its_fraction_at_32_and_at_64_bits() raises:
    assert_equal(corpus_time_text(45296, 1), "12:34:56")
    assert_equal(corpus_time_text(45296500, 1000), "12:34:56.5")
    assert_equal(corpus_time_text(0, 1000000000), "00:00:00")
    var bb = BatchBuilder()
    var s: List[Int] = [45296]
    var ms: List[Int] = [45296500]
    var us: List[Int] = [45296000100]
    var ns: List[Int] = [45296000000001]
    bb.add(Field("s", ArrowType.TIME32_S, False), fixed_column(ArrowType.TIME32_S, 4, ints(s), all_valid(1)))
    bb.add(Field("ms", ArrowType.TIME32_MS, False), fixed_column(ArrowType.TIME32_MS, 4, ints(ms), all_valid(1)))
    bb.add(Field("us", ArrowType.TIME64_US, False), fixed_column(ArrowType.TIME64_US, 8, ints(us), all_valid(1)))
    bb.add(Field("ns", ArrowType.TIME64_NS, False), fixed_column(ArrowType.TIME64_NS, 8, ints(ns), all_valid(1)))
    assert_equal(
        answer_text(Table.from_batch(bb.build()), False),
        "s\tms\tus\tns\n12:34:56\t12:34:56.5\t12:34:56.0001\t12:34:56.000000001\n",
    )


# ---------------------------------------------------------------------------
# Text, binary and lists
# ---------------------------------------------------------------------------


def test_a_blob_is_printable_ascii_as_is_and_every_other_byte_backslash_and_quotes_as_hex() raises:
    var bytes: List[UInt8] = [0x00, 0x41, 0x5C, 0x27, 0x22, 0x7E, 0x7F, 0xFF, 0x20]
    var want = "\\x00A\\x5C\\x27\\x22~\\x7F\\xFF "
    assert_equal(corpus_blob_text(bytes), want)
    var bb = BatchBuilder()
    var b = List[List[UInt8]]()
    b.append(bytes.copy())
    b.append(List[UInt8]())
    var lb = List[List[UInt8]]()
    var lf: List[UInt8] = [0x0A]
    lb.append(lf^)
    lb.append(List[UInt8]())
    var bvalid: List[Bool] = [True, False]
    bb.add(Field("b", ArrowType.BINARY, True), varlen_column(ArrowType.BINARY, b, bvalid))
    bb.add(Field("lb", ArrowType.LARGE_BINARY, True), varlen_column(ArrowType.LARGE_BINARY, lb, all_valid(2)))
    assert_equal(answer_text(Table.from_batch(bb.build()), False), "b\tlb\n" + want + "\t\\x0A\n\t\"\"\n")


def test_a_text_cell_is_quoted_its_quote_doubled_when_empty_or_holding_a_tab_lf_cr_or_quote() raises:
    assert_equal(corpus_csv_cell(None), "")
    assert_equal(corpus_csv_cell(String("")), '""')
    assert_equal(corpus_csv_cell(String("plain text, with comma")), "plain text, with comma")
    assert_equal(corpus_csv_cell(String("a\tb")), '"a\tb"')
    assert_equal(corpus_csv_cell(String("a\nb")), '"a\nb"')
    assert_equal(corpus_csv_cell(String("a\rb")), '"a\rb"')
    assert_equal(corpus_csv_cell(String('q"x')), '"q""x"')
    var s: List[String] = ["Ünïcodé", "", "n"]
    var lraw = List[List[UInt8]]()
    for x in ["a\tb", "x", "y"]:
        lraw.append(utf8(String(x)))
    var bb = BatchBuilder()
    bb.add(Field("s", ArrowType.STRING, True), string_column(s, _flags(True, True, False)))
    bb.add(Field("l", ArrowType.LARGE_STRING, False), varlen_column(ArrowType.LARGE_STRING, lraw, all_valid(3)))
    assert_equal(
        answer_text(Table.from_batch(bb.build()), False),
        's\tl\nÜnïcodé\t"a\tb"\n""\tx\n\ty\n',
    )


def test_a_list_element_is_quoted_with_a_single_quote_where_duckdb_quotes_it_and_null_is_null() raises:
    assert_equal(corpus_list_element(None, True), "NULL")
    assert_equal(corpus_list_element(None, False), "NULL")
    assert_equal(corpus_list_element(String("a"), True), "a")
    assert_equal(corpus_list_element(String(""), True), "''")
    assert_equal(corpus_list_element(String(" x"), True), "' x'")
    assert_equal(corpus_list_element(String("x "), True), "'x '")
    assert_equal(corpus_list_element(String("NULL"), True), "'NULL'")
    assert_equal(corpus_list_element(String("null"), True), "'null'")
    assert_equal(corpus_list_element(String("nULl"), True), "'nULl'")
    assert_equal(corpus_list_element(String("nullable"), True), "nullable")
    assert_equal(corpus_list_element(String("a,b"), True), "'a,b'")
    assert_equal(corpus_list_element(String("it's"), True), "'it\\'s'")
    assert_equal(corpus_list_element(String("b\\c"), True), "b\\c")
    assert_equal(corpus_list_element(String("[x]"), True), "'[x]'")
    assert_equal(corpus_list_element(String("{y}"), True), "'{y}'")
    assert_equal(corpus_list_element(String("k:v"), True), "'k:v'")
    assert_equal(corpus_list_element(String('"q"'), True), "'\"q\"'")
    assert_equal(corpus_list_element(String("a,\\b"), True), "'a,\\\\b'")
    assert_equal(corpus_list_element(String("é"), True), "é")
    # Each delimiter alone, after a letter.
    for c in ["[", "]", ",", "{", "}", ":", "'"]:
        var quoted = corpus_list_element(String("a" + c), True)
        assert_equal(String(quoted[byte = 0 : 1]), "'")
    assert_equal(corpus_list_element(String('a"'), True), "'a\"'")
    # A value that is not text is its cell text, whatever it holds.
    assert_equal(corpus_list_element(String("12"), False), "12")
    assert_equal(corpus_list_element(String(""), False), "")
    assert_equal(corpus_list_element(String("a,b"), False), "a,b")


def test_a_list_element_starting_or_ending_in_any_javascript_whitespace_is_quoted() raises:
    var spaces: List[Int] = [
        0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680, 0x2000, 0x2001,
        0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009,
        0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF,
    ]
    for cp in spaces:
        var space = chr(cp)
        assert_equal(corpus_list_element(String(space + "a"), True), "'" + space + "a'")
        assert_equal(corpus_list_element(String("a" + space), True), "'a" + space + "'")
        assert_equal(corpus_list_element(String("a" + space + "a"), True), "a" + space + "a")
    # Near misses: U+200B, U+0085 and U+180E are not whitespace to `\s`.
    for cp in [0x200B, 0x85, 0x180E]:
        var other = chr(cp)
        assert_equal(corpus_list_element(String(other + "a"), True), other + "a")
        assert_equal(corpus_list_element(String("a" + other), True), "a" + other)


def test_a_list_is_bracketed_with_comma_space_elements_and_nulls_are_null() raises:
    var strings: List[String] = ["a", "", " x", "it's", "k:v", "z"]
    var svalid: List[Bool] = [True, True, True, True, True, False]
    var offs: List[Int] = [0, 5, 5, 6]
    var rows: List[Bool] = [True, True, False]
    var ints_child: List[Int] = [1, 99, 3, 2]
    var ioffs: List[Int] = [0, 3, 3, 4]
    var ivalid: List[Bool] = [True, False, True, True]
    var rows2: List[Bool] = [True, True, True]
    var bb = BatchBuilder()
    bb.add(Field.list_of("l", ArrowType.STRING, True), list_column(string_column(strings, svalid), offs, rows))
    bb.add(
        Field.list_of("n", ArrowType.INT32, True),
        list_column(fixed_column(ArrowType.INT32, 4, ints(ints_child), ivalid), ioffs, rows2),
    )
    assert_equal(
        answer_text(Table.from_batch(bb.build()), False),
        "l\tn\n[a, '', ' x', 'it\\'s', 'k:v']\t[1, NULL, 3]\n[]\t[]\n\t[2]\n",
    )


def test_a_large_list_and_a_list_of_lists_nest_and_a_sliced_list_is_read_at_its_offset() raises:
    var inner_vals: List[Int] = [1, 2, 3]
    var inner_offs: List[Int] = [0, 2, 2, 3]
    var inner = list_column(
        fixed_column(ArrowType.INT32, 4, ints(inner_vals), all_valid(3)), inner_offs, all_valid(3), True
    )
    var field = Field("ll", ArrowType.LIST, False)
    field.add_child("item", ArrowType.LARGE_LIST, True)
    var outer_offs: List[Int] = [0, 2, 3]
    assert_equal(_answer(field, list_column(inner^, outer_offs, all_valid(2))), "ll\n[[1, 2], []]\n[[3]]\n")
    var li: List[Int] = [1, 2, 3, 4]
    var lo: List[Int] = [0, 1, 3, 4]
    assert_equal(
        _answer(
            Field.list_of("l", ArrowType.INT32, False),
            sliced(list_column(fixed_column(ArrowType.INT32, 4, ints(li), all_valid(4)), lo, all_valid(3)), 1),
        ),
        "l\n[2, 3]\n[4]\n",
    )


# ---------------------------------------------------------------------------
# Dictionaries, bools and slices
# ---------------------------------------------------------------------------


def test_a_dictionary_is_spelled_by_its_values_and_a_bool_is_read_at_its_slot_past_the_offset() raises:
    var codes: List[Int64] = [0, 1, 0, 0]
    var dict: List[String] = ["x", "y"]
    var bb = BatchBuilder()
    var dvalid: List[Bool] = [True, True, False, True]
    var dcol = Column.from_int64_dict_indices(codes^, dict^, validity_of(dvalid), 1)
    bb.add(Field.dictionary("d", ArrowType.INT64, True), sliced(dcol^, 1))
    var bools: List[Bool] = [True, False, True, True]
    bb.add(Field("b", ArrowType.BOOL, True), sliced(bool_column(bools, dvalid), 1))
    assert_equal(answer_text(Table.from_batch(bb.build()), False), "d\tb\ny\tfalse\n\t\nx\ttrue\n")


def test_numeric_dictionaries_decode_to_their_ints_and_floats() raises:
    var bb = BatchBuilder()
    var c1 = PrimitiveArray[DType.int32].allocate(3)
    c1.set(0, 2)
    c1.set(1, 0)
    c1.set(2, 1)
    var v1: List[Int64] = [10, -20, 30]
    bb.add(
        Field.dictionary("i", ArrowType.INT32, False),
        Column.from_numeric_dict[DType.int32, DType.int32](c1^, v1^),
    )
    var c2 = PrimitiveArray[DType.int32].allocate(3)
    c2.set(0, 1)
    c2.set(1, 1)
    c2.set(2, 0)
    var v2: List[Int64] = [-9223372036854775807 - 1, 9223372036854775807]
    bb.add(
        Field.dictionary("l", ArrowType.INT32, False),
        Column.from_numeric_dict[DType.int32, DType.int64](c2^, v2^),
    )
    var c3 = PrimitiveArray[DType.int32].allocate(3)
    c3.set(0, 0)
    c3.set(1, 1)
    c3.set(2, 0)
    var v3: List[Int64] = [
        bitcast[DType.int64](Float64(2.5)),
        -9223372036854775807 - 1,
    ]
    bb.add(
        Field.dictionary("d", ArrowType.INT32, False),
        Column.from_numeric_dict[DType.int32, DType.float64](c3^, v3^),
    )
    var c4 = PrimitiveArray[DType.int32].allocate(3)
    c4.set(0, 1)
    c4.set(1, 0)
    c4.set(2, 0)
    var v4: List[Int64] = [0x3DCCCCCD, 0x7FC00000]
    bb.add(
        Field.dictionary("f", ArrowType.INT32, False),
        Column.from_numeric_dict[DType.int32, DType.float32](c4^, v4^),
    )
    assert_equal(
        answer_text(Table.from_batch(bb.build()), False),
        "i\tl\td\tf\n30\t9223372036854775807\t2.5\tnan\n10\t9223372036854775807\t-0.0\t0.1\n-20\t-9223372036854775808\t2.5\t0.1\n",
    )


# ---------------------------------------------------------------------------
# The exact integers
# ---------------------------------------------------------------------------


def test_big_naturals_compare_subtract_shift_and_print_exactly() raises:
    var big = BigNat.from_u64(1)
    big.shl(70)
    var small = BigNat.from_u64(0xFFFFFFFFFFFFFFFF)
    assert_equal(big.cmp(small), 1)
    assert_equal(small.cmp(big), -1)
    assert_equal(big.cmp(big), 0)
    var high = BigNat.from_u64(0x200000000)
    var low = BigNat.from_u64(0x1FFFFFFFF)
    assert_equal(high.cmp(low), 1)
    assert_equal(low.cmp(high), -1)
    assert_equal(big.to_decimal(), "1180591620717411303424")
    big.sub(small)
    assert_equal(big.to_decimal(), "1162144876643701751809")
    var five = BigNat.from_u64(1)
    five.mul_pow5(30)
    assert_equal(five.to_decimal(), "931322574615478515625")
    five.shl(32)
    assert_equal(five.to_decimal(), "4000000000000000000000000000000")
    assert_equal(BigNat.from_u64(0).to_decimal(), "0")
    var nine = BigNat.from_u64(1000000000)
    assert_equal(nine.divmod_small(7), 6)
    assert_equal(nine.to_decimal(), "142857142")
    var every = BigNat.from_u64(1)
    every.sub(BigNat.from_u64(1))
    assert_true(every.is_zero())


# ---------------------------------------------------------------------------
# Types the corpus never answers with
# ---------------------------------------------------------------------------


def _refusal(f: Field, var col: Column[HeapRegion]) raises -> String:
    try:
        _ = _answer(f, col^)
    except e:
        return String(e)
    return String("")


def test_a_column_of_a_type_the_corpus_never_answers_with_is_refused_by_name() raises:
    var h = _u64s(0x3C00, 0, 0)
    assert_equal(
        _refusal(Field("c", ArrowType.FLOAT16, True), fixed_column(ArrowType.FLOAT16, 2, h, all_valid(3))),
        'column "c": no spelling for the Arrow type float16',
    )
    var one = _u64s(1, 2, 3)
    assert_equal(
        _refusal(Field("c", ArrowType.DURATION_S, True), fixed_column(ArrowType.DURATION_S, 8, one, all_valid(3))),
        'column "c": no spelling for the Arrow type duration[s]',
    )
    assert_equal(
        _refusal(
            Field("c", ArrowType.INTERVAL_DAY_TIME, True),
            fixed_column(ArrowType.INTERVAL_DAY_TIME, 8, one, all_valid(3)),
        ),
        'column "c": no spelling for the Arrow type interval[day_time]',
    )
    var wide = List[UInt8]()
    for _ in range(48):
        wide.append(1)
    assert_equal(
        _refusal(
            Field("c", ArrowType.INTERVAL_MONTH_DAY_NANO, True),
            bytes_column(ArrowType.INTERVAL_MONTH_DAY_NANO, wide^, all_valid(3)),
        ),
        'column "c": no spelling for the Arrow type interval[month_day_nano]',
    )
    assert_equal(
        _refusal(
            Field("c", ArrowType.INTERVAL_YEAR_MONTH, True),
            fixed_column(ArrowType.INTERVAL_YEAR_MONTH, 4, one, all_valid(3)),
        ),
        'column "c": no spelling for the Arrow type interval[year_month]',
    )


def test_a_type_nested_in_a_list_is_refused_under_the_columns_name() raises:
    var h = _u64s(0x3C00, 0, 0)
    var offs: List[Int] = [0, 2, 3]
    assert_equal(
        _refusal(
            Field.list_of("outer", ArrowType.FLOAT16, True),
            list_column(fixed_column(ArrowType.FLOAT16, 2, h, all_valid(3)), offs, all_valid(2)),
        ),
        'column "outer": no spelling for the Arrow type float16',
    )


def test_a_refused_type_is_refused_only_where_a_row_holds_a_value() raises:
    var h = _u64s(0x3C00, 0, 0)
    var none = _flags(False, False, False)
    assert_equal(
        _answer(Field("c", ArrowType.FLOAT16, True), fixed_column(ArrowType.FLOAT16, 2, h, none)),
        "c\n\n\n\n",
    )
    var empty = List[UInt64]()
    assert_equal(
        _answer(Field("c", ArrowType.FLOAT16, True), fixed_column(ArrowType.FLOAT16, 2, empty, List[Bool]())),
        "c\n",
    )


def test_a_column_whose_buffers_do_not_hold_its_rows_is_refused_by_name() raises:
    var four: List[UInt8] = [1, 0, 0, 0]
    assert_equal(
        _refusal(Field("c", ArrowType.INT32, False), bytes_column(ArrowType.INT32, four^, all_valid(3))),
        'column "c": values buffer holds 4 bytes, the rows need 12',
    )
    var text: List[UInt8] = [97]
    assert_equal(
        _refusal(Field("c", ArrowType.STRING, False), bytes_column(ArrowType.STRING, text^, all_valid(1))),
        'column "c": no offsets buffer',
    )
    var items: List[Int] = [1, 2]
    var past: List[Int] = [0, 5]
    assert_equal(
        _refusal(
            Field.list_of("c", ArrowType.INT32, False),
            list_column(fixed_column(ArrowType.INT32, 4, ints(items), all_valid(2)), past, all_valid(1)),
        ),
        'column "c" row 0: offsets [0, 5) out of bounds 2',
    )
    var backwards: List[Int] = [2, 1]
    assert_equal(
        _refusal(
            Field.list_of("c", ArrowType.INT32, False),
            list_column(fixed_column(ArrowType.INT32, 4, ints(items), all_valid(2)), backwards, all_valid(1)),
        ),
        'column "c" row 0: offsets [2, 1) out of bounds 2',
    )
    var negative: List[Int] = [-1, 1]
    assert_equal(
        _refusal(
            Field.list_of("c", ArrowType.INT32, False),
            list_column(fixed_column(ArrowType.INT32, 4, ints(items), all_valid(2)), negative, all_valid(1)),
        ),
        'column "c" row 0: offsets [-1, 1) out of bounds 2',
    )


# ---------------------------------------------------------------------------
# Headers, order and whole answers
# ---------------------------------------------------------------------------


def _names(a: String, b: String, c: String, d: String) -> List[String]:
    var v: List[String] = [a, b, c, d]
    return v^


def test_a_repeated_column_name_gets_an_underscore_n_compared_without_case_the_first_n_that_makes_it_new() raises:
    var got = corpus_header_names(_names("k", "a", "k", "b"))
    assert_equal(String("\t").join(got), "k\ta\tk_1\tb")
    var upper: List[String] = ["k", "K", "k"]
    assert_equal(String("\t").join(corpus_header_names(upper)), "k\tK_1\tk_2")
    var taken: List[String] = ["k", "k_1", "k"]
    assert_equal(String("\t").join(corpus_header_names(taken)), "k\tk_1\tk_2")
    var thrice: List[String] = ["k", "k", "k"]
    assert_equal(String("\t").join(corpus_header_names(thrice)), "k\tk_1\tk_2")


def _row(a: Optional[String], b: Optional[String]) -> List[Optional[String]]:
    var r = List[Optional[String]]()
    r.append(a)
    r.append(b)
    return r^


def test_rows_order_by_each_cells_text_in_turn_null_first_text_by_its_utf8_bytes() raises:
    var n = Optional[String]()
    assert_equal(corpus_compare_rows(_row(n, String("b")), _row(String("a"), String("a"))), -1)
    assert_equal(corpus_compare_rows(_row(String("a"), String("b")), _row(n, String("a"))), 1)
    assert_equal(corpus_compare_rows(_row(String("a"), String("b")), _row(String("a"), String("c"))), -1)
    assert_equal(corpus_compare_rows(_row(String("a"), String("c")), _row(String("a"), String("b"))), 1)
    assert_equal(corpus_compare_rows(_row(String("B"), n), _row(String("a"), n)), -1)
    assert_equal(corpus_compare_rows(_row(String("z"), n), _row(String("é"), n)), -1)
    # 10 sorts before 9 as text, as DuckDB's VARCHAR order does; a prefix
    # sorts before what extends it.
    assert_equal(corpus_compare_rows(_row(String("10"), n), _row(String("9"), n)), -1)
    assert_equal(corpus_compare_rows(_row(String("9"), n), _row(String("90"), n)), -1)
    assert_equal(corpus_compare_rows(_row(String("90"), n), _row(String("9"), n)), 1)
    assert_equal(corpus_compare_rows(_row(n, String("x")), _row(n, String("x"))), 0)
    assert_equal(corpus_compare_rows(_row(n, n), _row(n, n)), 0)


def _k_batch(k: List[Int], s: List[String], valid: List[Bool]) raises -> RecordBatch:
    var bb = BatchBuilder()
    bb.add(Field("k", ArrowType.INT32, False), fixed_column(ArrowType.INT32, 4, ints(k), all_valid(len(k))))
    bb.add(Field("s", ArrowType.STRING, True), string_column(s, valid))
    return bb.build()


def _two_chunks() raises -> List[RecordBatch]:
    var chunks = List[RecordBatch]()
    var k1: List[Int] = [3, 1]
    var s1: List[String] = ["c", "n"]
    var v1: List[Bool] = [True, False]
    chunks.append(_k_batch(k1, s1, v1))
    var k2: List[Int] = [2]
    var s2: List[String] = [""]
    var v2: List[Bool] = [True]
    chunks.append(_k_batch(k2, s2, v2))
    return chunks^


def test_an_answer_is_the_header_line_then_a_line_per_row_every_line_ending_in_lf_over_every_batch() raises:
    var chunks = _two_chunks()
    var schema = chunks[0].schema.copy()
    var table = Table.from_chunks(chunks^, schema^)
    assert_equal(answer_text(table, False), 'k\ts\n3\tc\n1\t\n2\t""\n')
    assert_equal(answer_text(table, True), 'k\ts\n1\t\n2\t""\n3\tc\n')
    var batches = _two_chunks()
    assert_equal(answer_text_of_batches(batches, False), 'k\ts\n3\tc\n1\t\n2\t""\n')
    assert_equal(answer_text_of_batches(batches, True), 'k\ts\n1\t\n2\t""\n3\tc\n')


def test_rows_order_sorts_many_rows_by_text_not_by_number() raises:
    var k: List[Int] = [9, 10, 2, 100, 1, 9]
    var s: List[String] = ["a", "a", "a", "a", "a", "a"]
    var chunks = List[RecordBatch]()
    chunks.append(_k_batch(k, s, all_valid(6)))
    var schema = chunks[0].schema.copy()
    assert_equal(
        answer_text(Table.from_chunks(chunks^, schema^), True),
        "k\ts\n1\ta\n10\ta\n100\ta\n2\ta\n9\ta\n9\ta\n",
    )


def test_a_table_of_zero_rows_or_zero_chunks_is_its_header_line() raises:
    var none: List[Int] = []
    var chunks = List[RecordBatch]()
    var no_strings: List[String] = []
    chunks.append(_k_batch(none, no_strings, List[Bool]()))
    var schema = chunks[0].schema.copy()
    var table = Table.from_chunks(chunks^, schema^)
    assert_equal(answer_text(table, True), "k\ts\n")
    var empty = List[RecordBatch]()
    var other = _two_chunks()
    var s2 = other[0].schema.copy()
    assert_equal(answer_text(Table.from_chunks(empty^, s2^), False), "k\ts\n")


def test_a_list_of_no_batch_is_refused_and_so_is_a_batch_with_another_column_count() raises:
    var nothing = List[RecordBatch]()
    with assert_raises(contains="answer: no batch, so no header to write"):
        _ = answer_text_of_batches(nothing, False)
    var bb = BatchBuilder()
    var k: List[Int] = [1]
    bb.add(Field("k", ArrowType.INT32, False), fixed_column(ArrowType.INT32, 4, ints(k), all_valid(1)))
    var mixed = List[RecordBatch]()
    mixed.append(bb.build())
    var ks: List[Int] = [1]
    var ss: List[String] = ["x"]
    mixed.append(_k_batch(ks, ss, all_valid(1)))
    with assert_raises(contains="answer: a batch has 2 columns, the header 1"):
        _ = answer_text_of_batches(mixed, False)


def test_a_selection_mask_drops_the_rows_it_clears() raises:
    var k: List[Int] = [1, 2, 3]
    var s: List[String] = ["a", "b", "c"]
    var batch = _k_batch(k, s, all_valid(3))
    var mask = BooleanArray.allocate(3)
    mask.set(0, True)
    mask.set(1, False)
    mask.set(2, True)
    batch.set_selection_mask(mask^)
    var batches = List[RecordBatch]()
    batches.append(batch^)
    assert_equal(answer_text_of_batches(batches, False), "k\ts\n1\ta\n3\tc\n")


def test_every_layout_is_read_at_its_slice_offset() raises:
    var bb = BatchBuilder()
    var i3: List[Int] = [10, 20, 30]
    bb.add(Field("i", ArrowType.INT32, False), sliced(fixed_column(ArrowType.INT32, 4, ints(i3), all_valid(3)), 1))
    var sv: List[String] = ["a", "b", "c"]
    bb.add(Field("s", ArrowType.STRING, False), sliced(string_column(sv, all_valid(3)), 1))
    var dl = List[List[UInt64]]()
    for v in [1, 2, 3]:
        dl.append(small_decimal(v, 2))
    bb.add(Field.decimal128("dec", 38, 1, False), sliced(decimal_column(ArrowType.DECIMAL128, dl, 1, all_valid(3)), 1))
    assert_equal(answer_text(Table.from_batch(bb.build()), False), "i\ts\tdec\n20\tb\t0.2\n30\tc\t0.3\n")


# ---------------------------------------------------------------------------
# The difference line
# ---------------------------------------------------------------------------


def _diff(got: String, want: String) -> String:
    var d = answer_difference(got, want)
    if d:
        return d.value()
    return String("<equal>")


def test_equal_answers_have_no_difference() raises:
    assert_false(Bool(answer_difference("h\n1\n", "h\n1\n")))
    assert_false(Bool(answer_difference("", "")))


def test_a_header_that_differs_is_shown_alone() raises:
    assert_equal(_diff("x\n1\n", "y\n1\n"), 'header: got "x", want "y"')


def test_a_row_line_that_differs_is_shown_with_its_line_number() raises:
    assert_equal(_diff("h\n1\n2\n", "h\n1\n3\n"), 'line 3: got "2", want "3"')
    assert_equal(_diff("h\n1\n", "h\n2\n"), 'line 2: got "1", want "2"')


def test_a_header_and_a_row_line_that_differ_are_joined_by_semicolon_space() raises:
    assert_equal(_diff("x\n1\n", "y\n2\n"), 'header: got "x", want "y"; line 2: got "1", want "2"')


def test_a_line_one_text_lacks_is_no_line_and_the_final_lf_counts() raises:
    # `h\n1` has no final LF, so its third piece does not exist.
    assert_equal(_diff("h\n1", "h\n1\n"), 'line 3: got no line, want ""')
    assert_equal(_diff("h\n1\n", "h\n1"), 'line 3: got "", want no line')
    assert_equal(_diff("h\n1\n", "h\n1\n2\n"), 'line 3: got "", want "2"')
    assert_equal(_diff("", "h\n"), 'header: got "", want "h"; line 2: got no line, want ""')


def test_a_line_is_shown_as_a_json_string_with_tab_quote_backslash_and_control_bytes_escaped() raises:
    var got = String("h\n") + 'a\tb"c\\d' + chr(1) + chr(8) + chr(12) + "\r" + chr(31) + chr(127) + "é\n"
    assert_equal(
        _diff(got, "h\nz\n"),
        'line 2: got "a\\tb\\"c\\\\d\\u0001\\b\\f\\r\\u001f' + chr(127) + 'é", want "z"',
    )
    assert_equal(_diff("h\n\t\n", "h\n\n"), 'line 2: got "\\t", want ""')


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
