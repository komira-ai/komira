# komira_parquet_source: the Parquet files a path names, as the
# WireParquetSource bytes libkomira answers.
#
# Rows: a glob gives every file it matches in sorted order (written out of
# order) and no partition column with KOMIRA_HIVE_OFF; one file is its own
# path and schema; a directory of `part=` folders gives its files in sorted
# order and, with KOMIRA_HIVE_AUTO and KOMIRA_HIVE_ON, the partition column
# `part` after the files' columns with each file's value, and none with
# KOMIRA_HIVE_OFF; folders whose keys differ give no partition column with
# KOMIRA_HIVE_AUTO and are refused with KOMIRA_HIVE_ON
# (HIVE_PARTITION_LAYOUT_MISMATCH); a glob that matches nothing is refused
# word for word, naming the pattern; files of two schemas are refused
# (PARQUET_FILES_SCHEMA_MISMATCH); a mode that is no KOMIRA_HIVE_* value is
# refused word for word before anything is read; files with a string column
# (the fixture pyarrow wrote) give the schema komira_parquet_schema gives, and
# a string key column. Each refusal is status -3 at step bind.
#
# Each check runs on the published libkomira. test_a_wrong_library_fails_every_check
# runs all of them on the wrong-row stand-in (checks.mojo), once answering
# every call and once refusing every call, and each has to fail both times.
from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatchBuilder, SchemaBuilder
from komira_so_door import LIBKOMIRA, Check, SoDoor, open_door, require_each_fails
from parquet_footers.parquet_files import (
    HIVE_PARTITION_LAYOUT_MISMATCH,
    PARQUET_FILES_SCHEMA_MISMATCH,
    PARQUET_GLOB_NO_MATCH,
)
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from plan_proto.plan import WireParquetSource, WireSchema
from proto_codec import decode_proto, encode_proto

from runtime_paths import test_tmpdir


comptime PARQUET = "two_columns.parquet"
comptime HIVE_PARTITIONING_UNKNOWN = "HIVE_PARTITIONING_UNKNOWN"
# The modes of komira.h (src/so/abi/komira.tsv).
comptime KOMIRA_HIVE_AUTO = Int32(0)
comptime KOMIRA_HIVE_ON = Int32(1)
comptime KOMIRA_HIVE_OFF = Int32(2)


def _int_file(path: String, column: String) raises -> String:
    """A Parquet file at `path` of one INT64 column `column` holding 1, 2, 3."""
    var arr = PrimitiveArray[DType.int64].allocate(3)
    for i in range(3):
        arr.set(i, Scalar[DType.int64](i + 1))
    var sb = SchemaBuilder()
    sb.add_field(Field(column, ArrowType.INT64, False))
    var rbb = RecordBatchBuilder()
    rbb.add_column(Column.from_primitive[DType.int64](arr^))
    var bytes = write_record_batch_to_parquet_bytes(rbb.build(sb.build()))
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()
    return path


def _dir(name: String) raises -> String:
    var d = test_tmpdir() + "/" + name
    makedirs(d, exist_ok=True)
    return d^


def _source(mut door: SoDoor, path: String, mode: Int32) raises -> WireParquetSource:
    return decode_proto[WireParquetSource](door.parquet_source(path, mode))


def _refusal(mut door: SoDoor, path: String, mode: Int32) raises -> String:
    var refusal = door.parquet_source_refusal(path, mode)
    assert_equal(refusal.status, -3)
    assert_equal(refusal.step, 2)
    return refusal.message.copy()


def _check_a_glob_gives_its_files_sorted(library: Int) raises:
    var door = open_door(library)
    var d = _dir("glob_sorted")
    _ = _int_file(d + "/b.parquet", String("k"))
    _ = _int_file(d + "/a.parquet", String("k"))
    _ = _int_file(d + "/c.txt", String("k"))
    var w = _source(door, d + "/*.parquet", KOMIRA_HIVE_OFF)
    assert_equal(len(w.paths), 2)
    assert_equal(w.paths[0], d + "/a.parquet")
    assert_equal(w.paths[1], d + "/b.parquet")
    assert_equal(len(w.schema.value().fields), 1)
    assert_equal(w.schema.value().fields[0].name, "k")
    assert_equal(len(w.partition_cols), 0)
    assert_equal(len(w.partition_values), 0)
    assert_true(w.fs_is_local)


def _check_one_file_is_its_own_path(library: Int) raises:
    var door = open_door(library)
    var d = _dir("one_file")
    var f = _int_file(d + "/only.parquet", String("k"))
    var w = _source(door, f, KOMIRA_HIVE_OFF)
    assert_equal(len(w.paths), 1)
    assert_equal(w.paths[0], f)
    assert_equal(w.schema.value().fields[0].name, "k")
    assert_equal(len(w.partition_cols), 0)


def _partitioned(name: String) raises -> String:
    var d = _dir(name)
    makedirs(d + "/part=2", exist_ok=True)
    makedirs(d + "/part=1", exist_ok=True)
    _ = _int_file(d + "/part=2/x.parquet", String("k"))
    _ = _int_file(d + "/part=1/y.parquet", String("k"))
    return d^


def _assert_keyed(w: WireParquetSource, d: String) raises:
    assert_equal(len(w.paths), 2)
    assert_equal(w.paths[0], d + "/part=1/y.parquet")
    assert_equal(w.paths[1], d + "/part=2/x.parquet")
    assert_equal(len(w.schema.value().fields), 1, "the data schema holds the files' columns")
    assert_equal(len(w.partition_cols), 1)
    assert_equal(w.partition_cols[0].name, "part")
    assert_equal(len(w.partition_values), 2)
    assert_equal(w.partition_values[0].values[0], "1")
    assert_equal(w.partition_values[1].values[0], "2")


def _check_a_directory_gives_its_keys_as_columns(library: Int) raises:
    var door = open_door(library)
    var d = _partitioned("hive_keys")
    _assert_keyed(_source(door, d, KOMIRA_HIVE_AUTO), d)
    _assert_keyed(_source(door, d, KOMIRA_HIVE_ON), d)
    var off = _source(door, d, KOMIRA_HIVE_OFF)
    assert_equal(len(off.paths), 2)
    assert_equal(len(off.partition_cols), 0)
    assert_equal(len(off.partition_values), 0)


def _check_keys_that_differ_between_files(library: Int) raises:
    var door = open_door(library)
    var d = _dir("hive_mixed")
    makedirs(d + "/part=1", exist_ok=True)
    makedirs(d + "/other=1", exist_ok=True)
    _ = _int_file(d + "/part=1/x.parquet", String("k"))
    _ = _int_file(d + "/other=1/y.parquet", String("k"))
    var auto = _source(door, d, KOMIRA_HIVE_AUTO)
    assert_equal(len(auto.paths), 2)
    assert_equal(len(auto.partition_cols), 0)
    var refused = _refusal(door, d, KOMIRA_HIVE_ON)
    assert_true(refused.startswith(String(HIVE_PARTITION_LAYOUT_MISMATCH) + ": "), refused)


def _check_a_glob_matching_nothing_is_refused_by_name(library: Int) raises:
    var door = open_door(library)
    var d = _dir("glob_nothing")
    var pattern = d + "/*.parquet"
    assert_equal(
        _refusal(door, pattern, KOMIRA_HIVE_AUTO),
        String(PARQUET_GLOB_NO_MATCH) + ": no file matches '" + pattern + "'",
    )


def _check_files_of_two_schemas_are_refused(library: Int) raises:
    var door = open_door(library)
    var d = _dir("two_schemas")
    _ = _int_file(d + "/a.parquet", String("k"))
    _ = _int_file(d + "/b.parquet", String("j"))
    var refused = _refusal(door, d + "/*.parquet", KOMIRA_HIVE_OFF)
    assert_true(refused.startswith(String(PARQUET_FILES_SCHEMA_MISMATCH) + ": '" + d + "/b.parquet'"), refused)


def _check_an_unknown_mode_is_refused_before_reading(library: Int) raises:
    var door = open_door(library)
    assert_equal(
        _refusal(door, String("/no/such/dir/*.parquet"), Int32(3)),
        String(HIVE_PARTITIONING_UNKNOWN)
        + ": hive_partitioning 3 is none of KOMIRA_HIVE_AUTO (0), KOMIRA_HIVE_ON (1) and"
        + " KOMIRA_HIVE_OFF (2)",
    )
    assert_equal(
        _refusal(door, String("/no/such/dir/*.parquet"), Int32(-1)),
        String(HIVE_PARTITIONING_UNKNOWN)
        + ": hive_partitioning -1 is none of KOMIRA_HIVE_AUTO (0), KOMIRA_HIVE_ON (1) and"
        + " KOMIRA_HIVE_OFF (2)",
    )


def _copy_fixture(path: String) raises:
    var bytes: List[UInt8]
    with open(PARQUET, "r") as f:
        bytes = f.read_bytes()
    with open(path, "w") as f:
        f.write_bytes(Span(bytes))


def _check_a_string_column_has_the_schema_of_one_file(library: Int) raises:
    var door = open_door(library)
    var d = _dir("strings")
    makedirs(d + "/region=emea", exist_ok=True)
    makedirs(d + "/region=apac", exist_ok=True)
    _copy_fixture(d + "/region=emea/a.parquet")
    _copy_fixture(d + "/region=apac/b.parquet")
    var one = encode_proto[WireSchema](
        decode_proto[WireSchema](door.parquet_schema(String(PARQUET)))
    )
    var glob = _source(door, d + "/*/*.parquet", KOMIRA_HIVE_OFF)
    assert_equal(len(glob.paths), 2)
    assert_true(encode_proto[WireSchema](glob.schema.value()) == one, "the glob's schema is not the file's")
    var keyed = _source(door, d, KOMIRA_HIVE_AUTO)
    assert_true(encode_proto[WireSchema](keyed.schema.value()) == one, "the folder's schema is not the file's")
    assert_equal(len(keyed.partition_cols), 1)
    assert_equal(keyed.partition_cols[0].name, "region")
    assert_equal(keyed.partition_values[0].values[0], "apac")
    assert_equal(keyed.partition_values[1].values[0], "emea")
    var single = _source(door, d + "/region=emea/a.parquet", KOMIRA_HIVE_OFF)
    assert_true(encode_proto[WireSchema](single.schema.value()) == one, "one file's schema is not the file's")


def test_a_glob_gives_its_files_sorted() raises:
    _check_a_glob_gives_its_files_sorted(LIBKOMIRA)


def test_one_file_is_its_own_path() raises:
    _check_one_file_is_its_own_path(LIBKOMIRA)


def test_a_directory_gives_its_keys_as_columns() raises:
    _check_a_directory_gives_its_keys_as_columns(LIBKOMIRA)


def test_keys_that_differ_between_files() raises:
    _check_keys_that_differ_between_files(LIBKOMIRA)


def test_a_glob_matching_nothing_is_refused_by_name() raises:
    _check_a_glob_matching_nothing_is_refused_by_name(LIBKOMIRA)


def test_files_of_two_schemas_are_refused() raises:
    _check_files_of_two_schemas_are_refused(LIBKOMIRA)


def test_an_unknown_mode_is_refused_before_reading() raises:
    _check_an_unknown_mode_is_refused_before_reading(LIBKOMIRA)


def test_a_string_column_has_the_schema_of_one_file() raises:
    _check_a_string_column_has_the_schema_of_one_file(LIBKOMIRA)


def test_a_wrong_library_fails_every_check() raises:
    var names = List[String]()
    var checks = List[Check]()
    names.append("a_glob_gives_its_files_sorted")
    checks.append(_check_a_glob_gives_its_files_sorted)
    names.append("one_file_is_its_own_path")
    checks.append(_check_one_file_is_its_own_path)
    names.append("a_directory_gives_its_keys_as_columns")
    checks.append(_check_a_directory_gives_its_keys_as_columns)
    names.append("keys_that_differ_between_files")
    checks.append(_check_keys_that_differ_between_files)
    names.append("a_glob_matching_nothing_is_refused_by_name")
    checks.append(_check_a_glob_matching_nothing_is_refused_by_name)
    names.append("files_of_two_schemas_are_refused")
    checks.append(_check_files_of_two_schemas_are_refused)
    names.append("an_unknown_mode_is_refused_before_reading")
    checks.append(_check_an_unknown_mode_is_refused_before_reading)
    names.append("a_string_column_has_the_schema_of_one_file")
    checks.append(_check_a_string_column_has_the_schema_of_one_file)
    require_each_fails(names, checks)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
