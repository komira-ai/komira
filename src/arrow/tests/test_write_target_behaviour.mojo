# =============================================================================
# Behaviour tests for write_target: the WFMT_/WCOMP_ codes, their SQL names,
# the (format, codec) support table, and WriteTarget copy/describe.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true, assert_false

from arrow.write_target import (
    WFMT_PARQUET,
    WFMT_CSV,
    WFMT_JSONL,
    WCOMP_SNAPPY,
    WCOMP_UNCOMPRESSED,
    WCOMP_ZSTD,
    WCOMP_GZIP,
    WCOMP_LZ4,
    WriteTarget,
    write_format_name,
    write_codec_name,
    write_target_supported,
)


def test_wire_code_values() raises:
    """The published wire codes keep their numbers."""
    assert_equal(WFMT_PARQUET, UInt8(0))
    assert_equal(WFMT_CSV, UInt8(1))
    assert_equal(WFMT_JSONL, UInt8(2))
    assert_equal(WCOMP_SNAPPY, UInt8(0))
    assert_equal(WCOMP_UNCOMPRESSED, UInt8(1))
    assert_equal(WCOMP_ZSTD, UInt8(2))
    assert_equal(WCOMP_GZIP, UInt8(3))
    assert_equal(WCOMP_LZ4, UInt8(4))


def test_write_format_name() raises:
    """Each format renders as its SQL word; an unknown code falls back to parquet."""
    assert_equal(String(write_format_name(WFMT_PARQUET)), "parquet")
    assert_equal(String(write_format_name(WFMT_CSV)), "csv")
    assert_equal(String(write_format_name(WFMT_JSONL)), "json")
    assert_equal(String(write_format_name(UInt8(200))), "parquet")


def test_write_codec_name() raises:
    """Each codec renders as its SQL word; an unknown code falls back to snappy."""
    assert_equal(String(write_codec_name(WCOMP_SNAPPY)), "snappy")
    assert_equal(String(write_codec_name(WCOMP_UNCOMPRESSED)), "uncompressed")
    assert_equal(String(write_codec_name(WCOMP_ZSTD)), "zstd")
    assert_equal(String(write_codec_name(WCOMP_GZIP)), "gzip")
    assert_equal(String(write_codec_name(WCOMP_LZ4)), "lz4")
    assert_equal(String(write_codec_name(UInt8(200))), "snappy")


def test_parquet_supports_all_five_codecs() raises:
    """Parquet pairs with every codec."""
    assert_true(write_target_supported(WFMT_PARQUET, WCOMP_SNAPPY))
    assert_true(write_target_supported(WFMT_PARQUET, WCOMP_UNCOMPRESSED))
    assert_true(write_target_supported(WFMT_PARQUET, WCOMP_ZSTD))
    assert_true(write_target_supported(WFMT_PARQUET, WCOMP_GZIP))
    assert_true(write_target_supported(WFMT_PARQUET, WCOMP_LZ4))


def test_csv_and_jsonl_refuse_snappy() raises:
    """CSV and JSONL support four codecs and refuse snappy."""
    assert_false(write_target_supported(WFMT_CSV, WCOMP_SNAPPY))
    assert_false(write_target_supported(WFMT_JSONL, WCOMP_SNAPPY))
    assert_true(write_target_supported(WFMT_CSV, WCOMP_UNCOMPRESSED))
    assert_true(write_target_supported(WFMT_CSV, WCOMP_ZSTD))
    assert_true(write_target_supported(WFMT_CSV, WCOMP_GZIP))
    assert_true(write_target_supported(WFMT_CSV, WCOMP_LZ4))
    assert_true(write_target_supported(WFMT_JSONL, WCOMP_UNCOMPRESSED))
    assert_true(write_target_supported(WFMT_JSONL, WCOMP_ZSTD))
    assert_true(write_target_supported(WFMT_JSONL, WCOMP_GZIP))
    assert_true(write_target_supported(WFMT_JSONL, WCOMP_LZ4))


def test_unknown_format_or_codec_unsupported() raises:
    """An unknown format, or an unknown codec on a known format, is refused."""
    assert_false(write_target_supported(UInt8(9), WCOMP_UNCOMPRESSED))
    assert_false(write_target_supported(WFMT_PARQUET, UInt8(9)))
    assert_false(write_target_supported(WFMT_CSV, UInt8(9)))
    assert_false(write_target_supported(WFMT_JSONL, UInt8(9)))


def test_thirteen_supported_pairs() raises:
    """Of the 15 encodable pairs exactly 13 are served."""
    var n = 0
    for f in range(3):
        for c in range(5):
            if write_target_supported(UInt8(f), UInt8(c)):
                n += 1
    assert_equal(n, 13)


def test_write_target_fields() raises:
    """A WriteTarget holds the path, format and codec it was built with."""
    var t = WriteTarget(String("out/a.csv"), WFMT_CSV, WCOMP_GZIP)
    assert_equal(t.path, "out/a.csv")
    assert_equal(t.fmt, WFMT_CSV)
    assert_equal(t.codec, WCOMP_GZIP)


def test_write_target_copy_is_independent() raises:
    """copy() duplicates all three fields and mutating it leaves the original."""
    var t = WriteTarget(String("a.parquet"), WFMT_PARQUET, WCOMP_ZSTD)
    var c = t.copy()
    assert_equal(c.path, "a.parquet")
    assert_equal(c.fmt, WFMT_PARQUET)
    assert_equal(c.codec, WCOMP_ZSTD)
    c.path = String("b.parquet")
    c.codec = WCOMP_LZ4
    assert_equal(t.path, "a.parquet")
    assert_equal(t.codec, WCOMP_ZSTD)


def test_describe() raises:
    """describe renders the SQL spelling of the destination."""
    var t = WriteTarget(String("/x/y.parquet"), WFMT_PARQUET, WCOMP_UNCOMPRESSED)
    assert_equal(
        t.describe(),
        "'/x/y.parquet' (FORMAT 'parquet', COMPRESSION 'uncompressed')",
    )
    var j = WriteTarget(String("r.json"), WFMT_JSONL, WCOMP_LZ4)
    assert_equal(j.describe(), "'r.json' (FORMAT 'json', COMPRESSION 'lz4')")


def test_describe_empty_path() raises:
    """An empty path is rendered verbatim between the quotes."""
    var t = WriteTarget(String(""), WFMT_CSV, WCOMP_SNAPPY)
    assert_equal(t.describe(), "'' (FORMAT 'csv', COMPRESSION 'snappy')")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
