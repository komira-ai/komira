# =============================================================================
# Behaviour held: write format and codec codes, their SQL spellings, the
# (format, codec) support table of 13 servable pairs, and WriteTarget's copy
# and describe text.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.write_target import (
    WCOMP_GZIP,
    WCOMP_LZ4,
    WCOMP_SNAPPY,
    WCOMP_UNCOMPRESSED,
    WCOMP_ZSTD,
    WFMT_CSV,
    WFMT_JSONL,
    WFMT_PARQUET,
    WriteTarget,
    write_codec_name,
    write_format_name,
    write_target_supported,
)


def test_wire_code_values_are_fixed() raises:
    assert_equal(WFMT_PARQUET, UInt8(0))
    assert_equal(WFMT_CSV, UInt8(1))
    assert_equal(WFMT_JSONL, UInt8(2))
    assert_equal(WCOMP_SNAPPY, UInt8(0))
    assert_equal(WCOMP_UNCOMPRESSED, UInt8(1))
    assert_equal(WCOMP_ZSTD, UInt8(2))
    assert_equal(WCOMP_GZIP, UInt8(3))
    assert_equal(WCOMP_LZ4, UInt8(4))


def test_format_names() raises:
    assert_equal(write_format_name(WFMT_PARQUET), "parquet")
    assert_equal(write_format_name(WFMT_CSV), "csv")
    assert_equal(write_format_name(WFMT_JSONL), "json")


def test_format_name_of_unknown_code_is_parquet() raises:
    assert_equal(write_format_name(UInt8(200)), "parquet")


def test_codec_names() raises:
    assert_equal(write_codec_name(WCOMP_SNAPPY), "snappy")
    assert_equal(write_codec_name(WCOMP_UNCOMPRESSED), "uncompressed")
    assert_equal(write_codec_name(WCOMP_ZSTD), "zstd")
    assert_equal(write_codec_name(WCOMP_GZIP), "gzip")
    assert_equal(write_codec_name(WCOMP_LZ4), "lz4")


def test_codec_name_of_unknown_code_is_snappy() raises:
    assert_equal(write_codec_name(UInt8(200)), "snappy")


def test_parquet_supports_all_five_codecs() raises:
    for c in range(5):
        assert_true(write_target_supported(WFMT_PARQUET, UInt8(c)))


def test_csv_and_json_support_four_codecs_not_snappy() raises:
    for c in range(1, 5):
        assert_true(write_target_supported(WFMT_CSV, UInt8(c)))
        assert_true(write_target_supported(WFMT_JSONL, UInt8(c)))
    assert_false(write_target_supported(WFMT_CSV, WCOMP_SNAPPY))
    assert_false(write_target_supported(WFMT_JSONL, WCOMP_SNAPPY))


def test_supported_pairs_number_thirteen() raises:
    var n = 0
    for f in range(3):
        for c in range(5):
            if write_target_supported(UInt8(f), UInt8(c)):
                n += 1
    assert_equal(n, 13)


def test_unknown_format_and_unknown_codec_are_unsupported() raises:
    assert_false(write_target_supported(UInt8(3), WCOMP_UNCOMPRESSED))
    assert_false(write_target_supported(WFMT_PARQUET, UInt8(5)))
    assert_false(write_target_supported(WFMT_CSV, UInt8(5)))


def test_describe_text() raises:
    var t = WriteTarget(String("out/x.parquet"), WFMT_PARQUET, WCOMP_UNCOMPRESSED)
    assert_equal(
        t.describe(),
        "'out/x.parquet' (FORMAT 'parquet', COMPRESSION 'uncompressed')",
    )
    var j = WriteTarget(String("a.json.gz"), WFMT_JSONL, WCOMP_GZIP)
    assert_equal(j.describe(), "'a.json.gz' (FORMAT 'json', COMPRESSION 'gzip')")


def test_copy_is_independent_and_equal() raises:
    var t = WriteTarget(String("d.csv"), WFMT_CSV, WCOMP_ZSTD)
    var c = t.copy()
    t.path = String("other")
    assert_equal(c.path, "d.csv")
    assert_equal(c.fmt, WFMT_CSV)
    assert_equal(c.codec, WCOMP_ZSTD)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
