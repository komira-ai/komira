# =============================================================================
# test_band_view_typed_spans_and_selection.mojo
# =============================================================================
#
# Behaviour of BandView[origin] (arrow.band_view): a borrowed bundle of typed
# spans over one row-band of projected columns.
#   * geometry: n_rows / n_cols as constructed;
#   * typed spans (i32 / i64 / f64) and col_scalar read back the little-endian
#     values that sit in the backing bytes, for both push_flat_col and
#     push_flat_col_page_view;
#   * dictionary string columns: codes, offsets, packed bytes and
#     resolve_string (code -> the dict entry's bytes);
#   * selection_live: every row live without a filter; the inline i32 `<=`
#     filter; the precomputed LSB-first bit mask, which wins over the inline
#     filter.

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.band_view import BandView
from byte_buffer.owned_aligned_buffer import OwnedAlignedBuffer


def _buffer(nbytes: Int) -> OwnedAlignedBuffer:
    var buf = OwnedAlignedBuffer(nbytes)
    buf.set_length(Int64(nbytes))
    buf.zero()
    return buf^


def _i32_buffer(var buf: OwnedAlignedBuffer, a: Int32, b: Int32, c: Int32) -> OwnedAlignedBuffer:
    buf.write_i32_le_at(0, a)
    buf.write_i32_le_at(4, b)
    buf.write_i32_le_at(8, c)
    return buf^


def _one_i32_band[
    o: Origin[mut=False]
](ref [o] buf: OwnedAlignedBuffer, n: Int) -> BandView[o]:
    var band = BandView[o](n, 1)
    band.push_flat_col(buf.view_range_ro(0, n * 4))
    return band^


def test_geometry_reports_constructed_rows_and_columns() raises:
    var buf = _i32_buffer(_buffer(12), 1, 2, 3)
    _geometry_reports_constructed_rows_and_columns_over(buf)


def _geometry_reports_constructed_rows_and_columns_over(buf: OwnedAlignedBuffer) raises:
    """The band checks of `test_geometry_reports_constructed_rows_and_columns`, over `buf` borrowed read-only: a
    `BandView` takes the immutable origin of the buffer it views."""
    var band = BandView[origin_of(buf)](3, 2)
    assert_equal(band.n_rows(), 3)
    assert_equal(band.n_cols(), 2)
    band.push_flat_col(buf.view_range_ro(0, 12))
    band.push_flat_col(buf.view_range_ro(0, 12))
    assert_equal(band.n_rows(), 3)
    assert_equal(band.n_cols(), 2)


def test_i32_span_reads_back_pushed_values() raises:
    var buf = _i32_buffer(_buffer(12), 7, -2, 2147483647)
    var band = _one_i32_band(buf, 3)
    var s = band.col_i32_span(0)
    assert_equal(len(s), 3)
    assert_equal(Int(s[0]), 7)
    assert_equal(Int(s[1]), -2)
    assert_equal(Int(s[2]), 2147483647)


def test_i64_span_reads_back_pushed_values() raises:
    var buf = _buffer(16)
    buf.write_i64_le_at(0, Int64(-5))
    buf.write_i64_le_at(8, Int64(4294967296))
    _i64_span_reads_back_pushed_values_over(buf)


def _i64_span_reads_back_pushed_values_over(buf: OwnedAlignedBuffer) raises:
    """The band checks of `test_i64_span_reads_back_pushed_values`, over `buf` borrowed read-only: a
    `BandView` takes the immutable origin of the buffer it views."""
    var band = BandView[origin_of(buf)](2, 1)
    band.push_flat_col(buf.view_range_ro(0, 16))
    var s = band.col_i64_span(0)
    assert_equal(len(s), 2)
    assert_equal(Int(s[0]), -5)
    assert_equal(Int(s[1]), 4294967296)


def test_f64_span_reads_back_pushed_values() raises:
    var buf = _buffer(24)
    # IEEE-754 bit patterns: 1.5, 2.25, -0.5.
    buf.write_u64_le_at(0, UInt64(0x3FF8000000000000))
    buf.write_u64_le_at(8, UInt64(0x4002000000000000))
    buf.write_u64_le_at(16, UInt64(0xBFE0000000000000))
    _f64_span_reads_back_pushed_values_over(buf)


def _f64_span_reads_back_pushed_values_over(buf: OwnedAlignedBuffer) raises:
    """The band checks of `test_f64_span_reads_back_pushed_values`, over `buf` borrowed read-only: a
    `BandView` takes the immutable origin of the buffer it views."""
    var band = BandView[origin_of(buf)](3, 1)
    band.push_flat_col(buf.view_range_ro(0, 24))
    var s = band.col_f64_span(0)
    assert_equal(len(s), 3)
    assert_equal(s[0], Float64(1.5))
    assert_equal(s[1], Float64(2.25))
    assert_equal(s[2], Float64(-0.5))


def test_span_length_is_n_rows_even_when_backing_is_longer() raises:
    var buf = _i32_buffer(_buffer(12), 1, 2, 3)
    _span_length_is_n_rows_even_when_backing_is_longer_over(buf)


def _span_length_is_n_rows_even_when_backing_is_longer_over(buf: OwnedAlignedBuffer) raises:
    """The band checks of `test_span_length_is_n_rows_even_when_backing_is_longer`, over `buf` borrowed read-only: a
    `BandView` takes the immutable origin of the buffer it views."""
    var band = BandView[origin_of(buf)](2, 1)
    band.push_flat_col(buf.view_range_ro(0, 12))
    assert_equal(len(band.col_i32_span(0)), 2)


def test_zero_row_band_has_empty_spans() raises:
    var buf = _buffer(8)
    _zero_row_band_has_empty_spans_over(buf)


def _zero_row_band_has_empty_spans_over(buf: OwnedAlignedBuffer) raises:
    """The band checks of `test_zero_row_band_has_empty_spans`, over `buf` borrowed read-only: a
    `BandView` takes the immutable origin of the buffer it views."""
    var band = BandView[origin_of(buf)](0, 1)
    band.push_flat_col(buf.view_range_ro(0, 0))
    assert_equal(band.n_rows(), 0)
    assert_equal(len(band.col_i64_span(0)), 0)


def test_col_scalar_reads_each_dtype_at_row() raises:
    var buf = _buffer(16)
    buf.write_i64_le_at(0, Int64(-9))
    buf.write_i64_le_at(8, Int64(123456789012))
    _col_scalar_reads_each_dtype_at_row_over(buf)


def _col_scalar_reads_each_dtype_at_row_over(buf: OwnedAlignedBuffer) raises:
    """The band checks of `test_col_scalar_reads_each_dtype_at_row`, over `buf` borrowed read-only: a
    `BandView` takes the immutable origin of the buffer it views."""
    var band = BandView[origin_of(buf)](2, 2)
    band.push_flat_col(buf.view_range_ro(0, 16))
    band.push_flat_col(buf.view_range_ro(0, 8))
    assert_equal(Int(band.col_scalar[DType.int64](0, 0)), -9)
    assert_equal(Int(band.col_scalar[DType.int64](0, 1)), 123456789012)
    # Column 1 re-reads the first 8 bytes as two int32 values:
    # int64 -9 is bytes F7 FF FF FF FF FF FF FF, i.e. int32 values [-9, -1].
    assert_equal(Int(band.col_scalar[DType.int32](1, 0)), -9)
    assert_equal(Int(band.col_scalar[DType.int32](1, 1)), -1)


def test_page_view_column_reads_like_flat_column() raises:
    var buf = _i32_buffer(_buffer(12), 10, 20, 30)
    _page_view_column_reads_like_flat_column_over(buf)


def _page_view_column_reads_like_flat_column_over(buf: OwnedAlignedBuffer) raises:
    """The band checks of `test_page_view_column_reads_like_flat_column`, over `buf` borrowed read-only: a
    `BandView` takes the immutable origin of the buffer it views."""
    var band = BandView[origin_of(buf)](3, 1)
    band.push_flat_col_page_view(buf.view_range_ro(0, 12), 4)
    var s = band.col_i32_span(0)
    assert_equal(Int(s[0]), 10)
    assert_equal(Int(s[1]), 20)
    assert_equal(Int(s[2]), 30)
    assert_equal(band.n_cols(), 1)
    assert_equal(band.dict_bytes(0).len(), 0)


def test_flat_column_has_no_dictionary() raises:
    var buf = _i32_buffer(_buffer(12), 1, 2, 3)
    var band = _one_i32_band(buf, 3)
    assert_equal(len(band.dict_offsets(0)), 0)
    assert_equal(band.dict_bytes(0).len(), 0)


def test_dict_string_column_resolves_codes_to_entries() raises:
    # Layout: codes [2, 0, 1] at 0..12, offsets [0, 2, 2, 5] at 12..28,
    # packed dict bytes "abcde" at 28..33.  Entries: "ab", "", "cde".
    var buf = _buffer(36)
    buf.write_i32_le_at(0, 2)
    buf.write_i32_le_at(4, 0)
    buf.write_i32_le_at(8, 1)
    buf.write_i32_le_at(12, 0)
    buf.write_i32_le_at(16, 2)
    buf.write_i32_le_at(20, 2)
    buf.write_i32_le_at(24, 5)
    for i in range(5):
        buf.write_u8_at(28 + i, UInt8(97 + i))
    _dict_string_column_resolves_codes_to_entries_over(buf)


def _dict_string_column_resolves_codes_to_entries_over(buf: OwnedAlignedBuffer) raises:
    """The band checks of `test_dict_string_column_resolves_codes_to_entries`, over `buf` borrowed read-only: a
    `BandView` takes the immutable origin of the buffer it views."""
    var band = BandView[origin_of(buf)](3, 1)
    band.push_dict_string_col(
        buf.view_range_ro(0, 12),
        buf.view_range_ro(12, 16),
        buf.view_range_ro(28, 5),
    )
    var codes = band.dict_codes(0)
    assert_equal(len(codes), 3)
    assert_equal(Int(codes[0]), 2)
    assert_equal(Int(codes[1]), 0)
    assert_equal(Int(codes[2]), 1)
    var offs = band.dict_offsets(0)
    assert_equal(len(offs), 4)
    assert_equal(Int(offs[0]), 0)
    assert_equal(Int(offs[1]), 2)
    assert_equal(Int(offs[2]), 2)
    assert_equal(Int(offs[3]), 5)
    assert_equal(band.dict_bytes(0).len(), 5)

    var row0 = band.resolve_string(0, 0)  # code 2 -> "cde"
    assert_equal(row0.len(), 3)
    assert_equal(Int(row0.read_u8_at(0)), 99)
    assert_equal(Int(row0.read_u8_at(1)), 100)
    assert_equal(Int(row0.read_u8_at(2)), 101)
    var row1 = band.resolve_string(0, 1)  # code 0 -> "ab"
    assert_equal(row1.len(), 2)
    assert_equal(Int(row1.read_u8_at(0)), 97)
    assert_equal(Int(row1.read_u8_at(1)), 98)
    var row2 = band.resolve_string(0, 2)  # code 1 -> ""
    assert_equal(row2.len(), 0)


def test_no_filter_makes_every_row_live() raises:
    var buf = _i32_buffer(_buffer(12), 1, 2, 3)
    var band = _one_i32_band(buf, 3)
    assert_false(band.has_selection_mask())
    for r in range(3):
        assert_true(band.selection_live(r))


def test_inline_filter_keeps_rows_at_or_below_cutoff() raises:
    var buf = _i32_buffer(_buffer(12), 5, 10, 15)
    var band = _one_i32_band(buf, 3)
    band.set_inline_filter_i32_le(0, Int32(10))
    assert_false(band.has_selection_mask())
    assert_true(band.selection_live(0))
    assert_true(band.selection_live(1))  # equal to the cutoff is live
    assert_false(band.selection_live(2))


def test_selection_mask_is_lsb_first_bit_packed() raises:
    var buf = _buffer(16)
    # Mask bytes at 0..2: 0b00000101, 0b00000010 over 10 rows:
    # live rows are 0, 2 and 9.
    buf.write_u8_at(0, UInt8(0x05))
    buf.write_u8_at(1, UInt8(0x02))
    _selection_mask_is_lsb_first_bit_packed_over(buf)


def _selection_mask_is_lsb_first_bit_packed_over(buf: OwnedAlignedBuffer) raises:
    """The band checks of `test_selection_mask_is_lsb_first_bit_packed`, over `buf` borrowed read-only: a
    `BandView` takes the immutable origin of the buffer it views."""
    var band = BandView[origin_of(buf)](10, 0)
    band.set_selection_mask(buf.view_range_ro(0, 2))
    assert_true(band.has_selection_mask())
    var expected = List[Bool]()
    for r in range(10):
        expected.append(r == 0 or r == 2 or r == 9)
    for r in range(10):
        assert_equal(band.selection_live(r), expected[r])


def test_selection_mask_wins_over_inline_filter() raises:
    var buf = _buffer(16)
    buf.write_i32_le_at(0, 1)
    buf.write_i32_le_at(4, 1)
    buf.write_u8_at(8, UInt8(0x02))  # only row 1 live
    _selection_mask_wins_over_inline_filter_over(buf)


def _selection_mask_wins_over_inline_filter_over(buf: OwnedAlignedBuffer) raises:
    """The band checks of `test_selection_mask_wins_over_inline_filter`, over `buf` borrowed read-only: a
    `BandView` takes the immutable origin of the buffer it views."""
    var band = BandView[origin_of(buf)](2, 1)
    band.push_flat_col(buf.view_range_ro(0, 8))
    band.set_inline_filter_i32_le(0, Int32(100))  # would keep both rows
    band.set_selection_mask(buf.view_range_ro(8, 1))
    assert_false(band.selection_live(0))
    assert_true(band.selection_live(1))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
