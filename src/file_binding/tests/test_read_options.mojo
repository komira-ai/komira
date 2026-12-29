# =============================================================================
# read_options: the defaults of FileReadOptions and the values of its modes
# =============================================================================
#
# What each test proves:
#   * test_file_read_options_defaults: a fresh FileReadOptions has all_varchar
#     False, a header, a `,` delimiter, skip 0, automatic Hive partitioning,
#     no moved paths, no snapshot id and automatic JSON format; the Hive modes
#     AUTO, ON and OFF are 0, 1 and 2 and the JSON formats AUTO,
#     NEWLINE_DELIMITED and ARRAY are 0, 1 and 2.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from file_binding.read_options import (
    FileReadOptions,
    HIVE_PARTITIONING_AUTO,
    HIVE_PARTITIONING_OFF,
    HIVE_PARTITIONING_ON,
    JSON_FORMAT_ARRAY,
    JSON_FORMAT_AUTO,
    JSON_FORMAT_NEWLINE_DELIMITED,
)


def test_file_read_options_defaults() raises:
    var o = FileReadOptions()
    assert_false(o.all_varchar)
    assert_true(o.has_header)
    assert_equal(Int(o.delimiter), ord(","))
    assert_equal(o.skip, 0)
    assert_equal(Int(o.hive_partitioning), Int(HIVE_PARTITIONING_AUTO))
    assert_false(o.allow_moved_paths)
    assert_false(Bool(o.snapshot_from_id))
    assert_equal(Int(o.json_format), Int(JSON_FORMAT_AUTO))
    assert_equal(Int(HIVE_PARTITIONING_AUTO), 0)
    assert_equal(Int(HIVE_PARTITIONING_ON), 1)
    assert_equal(Int(HIVE_PARTITIONING_OFF), 2)
    assert_equal(Int(JSON_FORMAT_AUTO), 0)
    assert_equal(Int(JSON_FORMAT_NEWLINE_DELIMITED), 1)
    assert_equal(Int(JSON_FORMAT_ARRAY), 2)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
