# =============================================================================
# WriteTarget: a destination with and without partition columns
# =============================================================================
#
# What each test proves:
#   * test_a_target_without_partition_columns: the three-argument form has no
#     partition columns, and `describe` reads back as the COPY that wrote it,
#     with no PARTITION_BY clause.
#   * test_a_target_with_partition_columns: the four-argument form keeps the
#     columns in order, `describe` names them in a PARTITION_BY clause, and a
#     copy is a separate list (changing it leaves the original as it was).
#   * test_an_empty_partition_list_describes_as_one_file: an empty list is the
#     one-file target, described without a PARTITION_BY clause.

from std.testing import TestSuite, assert_equal

from arrow.write_target import (
    WCOMP_GZIP,
    WCOMP_UNCOMPRESSED,
    WFMT_CSV,
    WFMT_PARQUET,
    WriteTarget,
)


def test_a_target_without_partition_columns() raises:
    var t = WriteTarget("out.parquet", WFMT_PARQUET, WCOMP_UNCOMPRESSED)
    assert_equal(len(t.partition_by), 0)
    assert_equal(
        t.describe(), "'out.parquet' (FORMAT 'parquet', COMPRESSION 'uncompressed')"
    )


def test_a_target_with_partition_columns() raises:
    var t = WriteTarget("out", WFMT_CSV, WCOMP_GZIP, [String("year"), String("month")])
    assert_equal(len(t.partition_by), 2)
    assert_equal(t.partition_by[0], "year")
    assert_equal(t.partition_by[1], "month")
    assert_equal(
        t.describe(),
        "'out' (FORMAT 'csv', COMPRESSION 'gzip', PARTITION_BY (year, month))",
    )
    var c = t.copy()
    c.partition_by.append("day")
    assert_equal(len(t.partition_by), 2)
    assert_equal(c.path, "out")
    assert_equal(Int(c.fmt), Int(WFMT_CSV))
    assert_equal(Int(c.codec), Int(WCOMP_GZIP))
    assert_equal(
        c.describe(),
        "'out' (FORMAT 'csv', COMPRESSION 'gzip', PARTITION_BY (year, month, day))",
    )


def test_an_empty_partition_list_describes_as_one_file() raises:
    var t = WriteTarget("out.csv", WFMT_CSV, WCOMP_GZIP, List[String]())
    assert_equal(t.describe(), "'out.csv' (FORMAT 'csv', COMPRESSION 'gzip')")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
