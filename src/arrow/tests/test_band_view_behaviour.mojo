# =============================================================================
# test_band_view_behaviour.mojo — BandView construction and read surface
# =============================================================================
#
# `BandView[origin]` is a borrowed bundle of typed spans over one row-band of
# projected columns. Each test builds the backing bytes in one local list, lends
# it to a generic helper (so the view's origin is the list's borrow), and
# checks what the read surface returns.
#
# Coverage:
#   1. n_rows / n_cols report the constructor arguments.
#   2. col_f64_span / col_i64_span / col_i32_span / col_scalar read the
#      pushed bytes at the right dtype, index and row, including the last row.
#   3. push_flat_col_page_view keeps `n_rows` values of a longer page window.
#   4. push_dict_string_col: dict_codes, dict_offsets, dict_bytes and
#      resolve_string, and that a flat column carries empty dictionary views.
#   5. selection_live: no filter, the inline `<=` filter (boundary and
#      negative cutoff), the bit-packed mask, and mask precedence.
#   6. A zero-row band.
# =============================================================================

from std.memory import bitcast
from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.band_view import BandView
from byte_buffer.byte_view import ByteView


# ---------------------------------------------------------------------------
# Byte builders (little-endian)
# ---------------------------------------------------------------------------


def _put_le(mut out: List[UInt8], v: UInt64, width: Int):
    for b in range(width):
        out.append(UInt8((v >> UInt64(8 * b)) & 0xFF))


def _put_i64(mut out: List[UInt8], vals: List[Int64]):
    for v in vals:
        _put_le(out, UInt64(v), 8)


def _put_i32(mut out: List[UInt8], vals: List[Int32]):
    for v in vals:
        _put_le(out, UInt64(Int64(v)), 4)


def _put_f64(mut out: List[UInt8], vals: List[Float64]):
    for v in vals:
        _put_le(out, bitcast[DType.uint64, width=1](Scalar[DType.float64](v)), 8)


def _view[
    o: Origin[mut=False]
](raw: Span[UInt8, o], start: Int, length: Int) -> ByteView[o]:
    """A view over `raw[start, start + length)` under the span's origin."""
    # SAFETY: ByteView's constructor takes a pointer; the pointer is derived
    # from `raw` (origin `o`), and start + length is within `len(raw)` at every
    # call site, so the view cannot outlive or overrun the span.
    return ByteView[o](raw.unsafe_ptr() + start, length)


def _text[o: Origin[mut=False]](v: ByteView[o]) -> String:
    var s = String("")
    for i in range(v.len()):
        s += chr(Int(v.read_u8_at(i)))
    return s^


# ---------------------------------------------------------------------------
# Shape
# ---------------------------------------------------------------------------


def _check_shape[o: Origin[mut=False]](raw: Span[UInt8, o]) raises:
    var band = BandView[o](7, 3)
    assert_equal(band.n_rows(), 7)
    assert_equal(band.n_cols(), 3)
    band.push_flat_col(_view(raw, 0, 56))
    assert_equal(band.n_rows(), 7)
    assert_equal(band.n_cols(), 3)


def test_n_rows_and_n_cols_report_constructor_arguments() raises:
    """n_rows and n_cols return the constructor arguments, whatever is pushed."""
    var raw = List[UInt8]()
    _put_i64(raw, [Int64(1), Int64(2), Int64(3), Int64(4), Int64(5), Int64(6), Int64(7)])
    _check_shape(Span(raw))


# ---------------------------------------------------------------------------
# Typed flat columns
# ---------------------------------------------------------------------------


def _check_flat[o: Origin[mut=False]](raw: Span[UInt8, o]) raises:
    # Layout: col 0 i64 x3 @0, col 1 f64 x3 @24, col 2 i32 x3 @48.
    var band = BandView[o](3, 3)
    band.push_flat_col(_view(raw, 0, 24))
    band.push_flat_col(_view(raw, 24, 24))
    band.push_flat_col(_view(raw, 48, 12))

    var a = band.col_i64_span(0)
    assert_equal(len(a), 3)
    assert_equal(a[0], Int64(3))
    assert_equal(a[1], Int64(-1))
    assert_equal(a[2], Int64(10))

    var b = band.col_f64_span(1)
    assert_equal(len(b), 3)
    assert_equal(b[0], Float64(0.5))
    assert_equal(b[1], Float64(-2.25))
    assert_equal(b[2], Float64(1000.0))

    var c = band.col_i32_span(2)
    assert_equal(len(c), 3)
    assert_equal(c[0], Int32(7))
    assert_equal(c[1], Int32(-8))
    assert_equal(c[2], Int32(2147483647))

    assert_equal(band.col_scalar[DType.int64](0, 0), Int64(3))
    assert_equal(band.col_scalar[DType.int64](0, 2), Int64(10))
    assert_equal(band.col_scalar[DType.float64](1, 1), Float64(-2.25))
    assert_equal(band.col_scalar[DType.int32](2, 1), Int32(-8))
    assert_equal(band.col_scalar[DType.int32](2, 2), Int32(2147483647))


def test_flat_columns_read_back_at_their_dtype() raises:
    """Flat i64, f64 and i32 columns read back by index, span and col_scalar."""
    var raw = List[UInt8]()
    _put_i64(raw, [Int64(3), Int64(-1), Int64(10)])
    _put_f64(raw, [Float64(0.5), Float64(-2.25), Float64(1000.0)])
    _put_i32(raw, [Int32(7), Int32(-8), Int32(2147483647)])
    _check_flat(Span(raw))


def _check_flat_has_no_dictionary[o: Origin[mut=False]](
    raw: Span[UInt8, o]
) raises:
    var band = BandView[o](2, 1)
    band.push_flat_col(_view(raw, 0, 16))
    assert_equal(len(band.dict_offsets(0)), 0)
    assert_equal(band.dict_bytes(0).len(), 0)


def test_flat_column_has_empty_dictionary_views() raises:
    """A flat column exposes an empty dictionary offsets span and bytes view."""
    var raw = List[UInt8]()
    _put_i64(raw, [Int64(1), Int64(2)])
    _check_flat_has_no_dictionary(Span(raw))


def _check_page_view[o: Origin[mut=False]](raw: Span[UInt8, o]) raises:
    # The page window holds 5 i64 values; the band covers only the first 3.
    var band = BandView[o](3, 2)
    band.push_flat_col_page_view(_view(raw, 0, 40), 8)
    band.push_flat_col_page_view(_view(raw, 40, 16), 4)
    var a = band.col_i64_span(0)
    assert_equal(len(a), 3)
    assert_equal(a[0], Int64(100))
    assert_equal(a[2], Int64(102))
    var b = band.col_i32_span(1)
    assert_equal(len(b), 3)
    assert_equal(b[0], Int32(9))
    assert_equal(b[2], Int32(11))
    assert_equal(len(band.dict_offsets(0)), 0)
    assert_equal(band.dict_bytes(1).len(), 0)


def test_page_view_exposes_only_n_rows_values() raises:
    """A page view longer than the band yields spans of exactly n_rows."""
    var raw = List[UInt8]()
    _put_i64(raw, [Int64(100), Int64(101), Int64(102), Int64(103), Int64(104)])
    _put_i32(raw, [Int32(9), Int32(10), Int32(11), Int32(12)])
    _check_page_view(Span(raw))


# ---------------------------------------------------------------------------
# Dictionary string column
# ---------------------------------------------------------------------------


def _check_dict[o: Origin[mut=False]](raw: Span[UInt8, o]) raises:
    # Layout: codes i32 x4 @0, dict offsets i32 x4 @16, dict bytes @32 (6),
    # two bytes of padding @38,
    # flat i64 x4 @40.
    var band = BandView[o](4, 2)
    band.push_dict_string_col(
        _view(raw, 0, 16), _view(raw, 16, 16), _view(raw, 32, 6)
    )
    band.push_flat_col(_view(raw, 40, 32))

    var codes = band.dict_codes(0)
    assert_equal(len(codes), 4)
    assert_equal(codes[0], Int32(1))
    assert_equal(codes[3], Int32(0))

    var offs = band.dict_offsets(0)
    assert_equal(len(offs), 4)
    assert_equal(offs[0], Int32(0))
    assert_equal(offs[1], Int32(3))
    assert_equal(offs[2], Int32(6))
    assert_equal(offs[3], Int32(6))

    assert_equal(band.dict_bytes(0).len(), 6)
    assert_equal(_text(band.dict_bytes(0)), "catdog")

    assert_equal(_text(band.resolve_string(0, 0)), "dog")
    assert_equal(_text(band.resolve_string(0, 1)), "cat")
    assert_equal(_text(band.resolve_string(0, 2)), "dog")
    assert_equal(band.resolve_string(0, 3).len(), 3)
    assert_equal(_text(band.resolve_string(0, 3)), "cat")

    # The flat column pushed after the dictionary column keeps its own index.
    assert_equal(band.col_i64_span(1)[3], Int64(40))
    assert_equal(len(band.dict_offsets(1)), 0)


def test_dictionary_column_resolves_codes_to_strings() raises:
    """dict_codes, dict_offsets, dict_bytes and resolve_string agree."""
    var raw = List[UInt8]()
    _put_i32(raw, [Int32(1), Int32(0), Int32(1), Int32(0)])
    _put_i32(raw, [Int32(0), Int32(3), Int32(6), Int32(6)])
    var words = String("catdog")
    for b in words.as_bytes():
        raw.append(b)
    raw.append(0)
    raw.append(0)
    _put_i64(raw, [Int64(10), Int64(20), Int64(30), Int64(40)])
    _check_dict(Span(raw))


def _check_dict_empty_entry[o: Origin[mut=False]](
    raw: Span[UInt8, o]
) raises:
    # Dictionary ["", "ab"]: offsets [0, 0, 2], bytes "ab"; codes [0, 1].
    var band = BandView[o](2, 1)
    band.push_dict_string_col(
        _view(raw, 0, 8), _view(raw, 8, 12), _view(raw, 20, 2)
    )
    assert_equal(band.resolve_string(0, 0).len(), 0)
    assert_equal(_text(band.resolve_string(0, 1)), "ab")


def test_dictionary_empty_entry_resolves_to_empty_string() raises:
    """A dictionary entry with equal offsets resolves to a zero-length view."""
    var raw = List[UInt8]()
    _put_i32(raw, [Int32(0), Int32(1)])
    _put_i32(raw, [Int32(0), Int32(0), Int32(2)])
    raw.append(UInt8(ord("a")))
    raw.append(UInt8(ord("b")))
    _check_dict_empty_entry(Span(raw))


# ---------------------------------------------------------------------------
# Selection (near-dense filter)
# ---------------------------------------------------------------------------


def _check_no_filter[o: Origin[mut=False]](raw: Span[UInt8, o]) raises:
    var band = BandView[o](3, 1)
    band.push_flat_col(_view(raw, 0, 12))
    assert_false(band.has_selection_mask())
    for r in range(3):
        assert_true(band.selection_live(r))


def test_selection_without_filter_keeps_every_row_live() raises:
    """With no filter and no mask every row is live."""
    var raw = List[UInt8]()
    _put_i32(raw, [Int32(1), Int32(2), Int32(3)])
    _check_no_filter(Span(raw))


def _check_inline_filter[o: Origin[mut=False]](raw: Span[UInt8, o]) raises:
    var band = BandView[o](5, 1)
    band.push_flat_col(_view(raw, 0, 20))
    band.set_inline_filter_i32_le(0, Int32(10))
    assert_false(band.has_selection_mask())
    # Values [5, 10, 15, 10, -3] against `<= 10`.
    assert_true(band.selection_live(0))
    assert_true(band.selection_live(1))
    assert_false(band.selection_live(2))
    assert_true(band.selection_live(3))
    assert_true(band.selection_live(4))

    band.set_inline_filter_i32_le(0, Int32(-3))
    assert_false(band.selection_live(0))
    assert_false(band.selection_live(3))
    assert_true(band.selection_live(4))


def test_inline_filter_is_less_or_equal_on_the_filter_column() raises:
    """The inline filter keeps rows whose i32 value is <= the cutoff."""
    var raw = List[UInt8]()
    _put_i32(raw, [Int32(5), Int32(10), Int32(15), Int32(10), Int32(-3)])
    _check_inline_filter(Span(raw))


def _check_filter_on_second_column[o: Origin[mut=False]](
    raw: Span[UInt8, o]
) raises:
    var band = BandView[o](2, 2)
    band.push_flat_col(_view(raw, 0, 16))
    band.push_flat_col(_view(raw, 16, 8))
    band.set_inline_filter_i32_le(1, Int32(0))
    assert_true(band.selection_live(0))
    assert_false(band.selection_live(1))


def test_inline_filter_reads_the_named_column() raises:
    """The inline filter evaluates the column index it was given."""
    var raw = List[UInt8]()
    _put_i64(raw, [Int64(1000), Int64(1000)])
    _put_i32(raw, [Int32(0), Int32(1)])
    _check_filter_on_second_column(Span(raw))


def _check_mask[o: Origin[mut=False]](raw: Span[UInt8, o]) raises:
    # Mask bytes @0: 0b00000101, 0b00000010 -> rows 0, 2 and 9 live over 10 rows.
    var band = BandView[o](10, 0)
    band.set_selection_mask(_view(raw, 0, 2))
    assert_true(band.has_selection_mask())
    var live = List[Bool]()
    for r in range(10):
        live.append(band.selection_live(r))
    var want: List[Bool] = [
        True, False, True, False, False, False, False, False, False, True
    ]
    for r in range(10):
        assert_equal(live[r], want[r])


def test_selection_mask_is_lsb_first_bit_packed() raises:
    """The mask reads bit (row & 7) of byte (row >> 3), including the last row."""
    var raw = List[UInt8]()
    raw.append(UInt8(5))
    raw.append(UInt8(2))
    _check_mask(Span(raw))


def _check_mask_wins[o: Origin[mut=False]](raw: Span[UInt8, o]) raises:
    # Column i32 x2 @0 = [1, 1]; mask @8 = 0b00000010 (only row 1 live).
    var band = BandView[o](2, 1)
    band.push_flat_col(_view(raw, 0, 8))
    band.set_inline_filter_i32_le(0, Int32(100))
    assert_true(band.selection_live(0))
    band.set_selection_mask(_view(raw, 8, 1))
    assert_true(band.has_selection_mask())
    assert_false(band.selection_live(0))
    assert_true(band.selection_live(1))


def test_mask_takes_precedence_over_inline_filter() raises:
    """When both are set, selection_live follows the mask."""
    var raw = List[UInt8]()
    _put_i32(raw, [Int32(1), Int32(1)])
    raw.append(UInt8(2))
    _check_mask_wins(Span(raw))


# ---------------------------------------------------------------------------
# Zero rows
# ---------------------------------------------------------------------------


def _check_zero_rows[o: Origin[mut=False]](raw: Span[UInt8, o]) raises:
    var band = BandView[o](0, 2)
    band.push_flat_col(ByteView[o]())
    band.push_dict_string_col(ByteView[o](), ByteView[o](), ByteView[o]())
    assert_equal(band.n_rows(), 0)
    assert_equal(len(band.col_i64_span(0)), 0)
    assert_equal(len(band.col_f64_span(0)), 0)
    assert_equal(len(band.col_i32_span(0)), 0)
    assert_equal(len(band.dict_codes(1)), 0)
    assert_equal(len(band.dict_offsets(1)), 0)
    assert_equal(band.dict_bytes(1).len(), 0)
    assert_false(band.has_selection_mask())


def test_zero_row_band_has_empty_spans() raises:
    """A band of 0 rows hands out empty spans and empty dictionary views."""
    var raw = List[UInt8]()
    _check_zero_rows(Span(raw))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
