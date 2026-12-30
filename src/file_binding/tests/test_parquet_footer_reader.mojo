# =============================================================================
# parquet_footer_reader: the glob test of a path and the default Iceberg refusal
# =============================================================================
#
# What each test proves:
#   * test_path_has_glob_marks_star_question_mark_and_bracket: `*`, `?` and `[`
#     in a path mark a glob; a plain file path is not one.
#   * test_the_default_iceberg_relation_refuses_by_name: a reader that
#     implements the three Parquet reads and not `iceberg_relation` refuses an
#     `iceberg_scan` relation with the path in the text, by exact equality.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.schema import Schema
from file_binding.parquet_footer_reader import ParquetFooterReader, path_has_glob
from scan_source.parquet_source import ParquetSource


struct _ParquetOnlyReader(ParquetFooterReader):
    """Reads no file and does not override `iceberg_relation`."""

    def __init__(out self):
        pass

    def footer_schema(self, path: String) raises -> Schema:
        return Schema()

    def column_null_count(self, path: String, column: String) raises -> Optional[Int]:
        return None

    def parquet_relation(
        self, path: String, hive_partitioning: UInt8
    ) raises -> ParquetSource:
        raise Error("no parquet relation for " + path)


def test_path_has_glob_marks_star_question_mark_and_bracket() raises:
    assert_true(path_has_glob("data/*.parquet"))
    assert_true(path_has_glob("data/f?.parquet"))
    assert_true(path_has_glob("data/f[0-9].parquet"))
    assert_false(path_has_glob("data/f.parquet"))


def test_the_default_iceberg_relation_refuses_by_name() raises:
    var raised = False
    try:
        _ = _ParquetOnlyReader().iceberg_relation("t/metadata.json", False, None)
    except e:
        raised = True
        assert_equal(
            String(e),
            "SQL bind error: iceberg_scan('t/metadata.json') needs a binder"
            " that reads Iceberg tables",
        )
    assert_true(raised)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
