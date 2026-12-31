# =============================================================================
# libkomira runs a write: a logical plan's answer written to a local file
# =============================================================================
#
# Covers: a plan bound from SQL in this process, encoded with a WriteTarget
# (arrow.write_target) naming the file, its format and its compression, and run
# by the published libkomira (`komira_plan_stream`): a Parquet file whose
# footer names each of the five codecs and that reads back as the rows written;
# a CSV and a newline-delimited JSON file in the bytes DuckDB's COPY writes,
# plain, gzip and zstd; an empty result; a file already there replaced whole;
# a destination URL and CSV or JSON with lz4 refused at `bind` with no file
# touched; two columns of one name refused at `execute` with no file touched; a
# missing directory refused as STORAGE_NOT_FOUND. A TIME column, which only an
# in-memory table holds, and a full disk, injected through the engine's own
# file system, are sdk_exec's test_run_plan.
#
# A file written is read back by a plan of its own. Each test writes into its
# own directory under test_tmpdir() and lists it afterwards, so a temporary
# file left behind, or a file a refused write should not have made, fails the
# test.
#
# The table `t`, a Parquet file, has 3 rows: k BIGINT NOT NULL 0..2, and
# nullable s VARCHAR ("x,y", the empty string, NULL) and d DATE (1970-01-01,
# 1969-12-31, NULL).
#
# What each test proves:
#   * test_every_parquet_codec_is_the_footers_codec: snappy, uncompressed,
#     zstd, gzip and lz4 each answer `Count` 3, every column chunk of the
#     footer names the codec asked for (lz4 is LZ4_RAW), and a plan over the
#     file reads back the three k values and two non-NULL strings. Catches a
#     codec mapped to the wrong page codec.
#   * test_a_write_replaces_the_file_already_there: a second write to the same
#     path with fewer rows leaves a file that reads back as only those rows
#     and a directory holding that file alone.
#   * test_csv_and_json_bytes: CSV and newline-delimited JSON files hold the
#     exact bytes DuckDB writes for the rows (a quoted comma, a quoted empty
#     string, an empty NULL cell, `null` in JSON, dates as text) and answer
#     `Count` 3.
#   * test_gzip_and_zstd_text_decompress_to_the_plain_bytes: CSV and JSON with
#     gzip and with zstd decompress to the plain file's bytes.
#   * test_an_empty_result_is_a_header_or_nothing: `Count` 0, the CSV file is
#     the header line, the JSON file has no bytes and the Parquet file reads
#     back as no rows.
#   * test_refusals_at_bind_touch_no_file: an `s3://` destination
#     (STORAGE_URL_REFUSED) and lz4 for CSV and for JSON
#     (COPY_COMPRESSION_UNSUPPORTED) are refused at `bind` by exact message,
#     the directory stays empty and the next write works.
#   * test_duplicate_columns_are_refused_at_execute: two columns named k to CSV
#     and JSON are refused at `execute` by exact message with no file made, and
#     are written to Parquet.
#   * test_a_missing_directory_is_storage_not_found: Parquet, CSV and JSON to
#     a directory that does not exist are STORAGE_NOT_FOUND at `execute` and
#     nothing is made.
#   * test_a_wrong_library_fails_every_check: each test above fails on
#     the wrong-row stand-in, once answering every call and once refusing it.

from std.os import listdir, makedirs
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from arrow.string_array import StringArray
from arrow.table import Table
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
)
from byte_buffer.byte_view import ByteView
from compression.compression_codecs import Gzip
from compression.zstd_frame import zstd_decompress_into
from komira_so_door import (
    LIBKOMIRA,
    REFUSED_AT_BIND,
    REFUSED_AT_EXECUTE,
    Check,
    SoRefusal,
    require_each_fails,
)
from komira_sql_door import SqlDoor, only_batch, open_sql_door
from parquet.metadata_parser import parse_full_metadata
from parquet_api.metadata import FileMetaData
from parquet_api.types import CompressionCodec
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from plan_wire import plan_to_bytes_with_write_target
from runtime_paths import test_tmpdir

comptime _ALL = "select * from t order by k"

comptime _CSV = (
    "k,s,d\n"
    '0,"x,y",1970-01-01\n'
    '1,"",1969-12-31\n'
    "2,,\n"
)

comptime _JSON = (
    '{"k":0,"s":"x,y","d":"1970-01-01"}\n'
    '{"k":1,"s":"","d":"1969-12-31"}\n'
    '{"k":2,"s":null,"d":null}\n'
)


def _dir(name: String) raises -> String:
    var d = test_tmpdir() + "/run_plan_write_" + name
    makedirs(d, exist_ok=True)
    return d^


def _assert_only(dir: String, want: List[String]) raises:
    var got = listdir(dir)
    sort(got)
    assert_equal(len(got), len(want), "entries of " + dir)
    for i in range(len(want)):
        assert_equal(got[i], want[i])


def _table() raises -> RecordBatch:
    var k = PrimitiveArray[DType.int64].allocate(3)
    var d = PrimitiveArray[DType.int32].allocate_nullable(3)
    for x in range(3):
        k.set(x, Int64(x))
    d.set(0, 0)
    d.set(1, -1)
    d._set_null(2)
    var strs = List[String]()
    strs.append("x,y")
    strs.append("")
    strs.append("")
    var valid = List[Bool]()
    valid.append(True)
    valid.append(True)
    valid.append(False)
    var sb = SchemaBuilder()
    var rb = RecordBatchBuilder()
    sb.add_field(Field("k", ArrowType.INT64, False))
    rb.add_column(Column.from_primitive[DType.int64](k^))
    sb.add_field(Field("s", ArrowType.STRING, True))
    rb.add_column(Column.from_string(StringArray.from_strings_with_validity(strs, valid)))
    sb.add_field(Field("d", ArrowType.DATE32, True))
    rb.add_column(
        Column.from_primitive_with_arrow_type[DType.int32](d^, ArrowType.DATE32)
    )
    return rb.build(sb.build())


def _with_t(library: Int, name: String) raises -> SqlDoor:
    """A session with `t` registered, a Parquet file of its own (`name`)."""
    var path = test_tmpdir() + "/run_plan_write_t_" + name + ".parquet"
    var bytes = write_record_batch_to_parquet_bytes(_table())
    with open(path, "w") as f:
        f.write_bytes(Span(bytes))
    var door = open_sql_door(library)
    door.register_parquet("t", path)
    return door^


def _envelope(
    door: SqlDoor, sql: String, path: String, fmt: UInt8, codec: UInt8
) raises -> List[UInt8]:
    return plan_to_bytes_with_write_target(door.bind(sql), WriteTarget(path, fmt, codec))


def _write(
    mut door: SqlDoor, sql: String, path: String, fmt: UInt8, codec: UInt8
) raises -> Table:
    return door.door.run(_envelope(door, sql, path, fmt, codec))


def _refused(
    mut door: SqlDoor, sql: String, path: String, fmt: UInt8, codec: UInt8
) raises -> SoRefusal:
    return door.door.refusal(_envelope(door, sql, path, fmt, codec))


def _count(var answer: Table) raises -> Int64:
    """The one `Count` value of a write's answer."""
    var batch = only_batch(answer^)
    assert_equal(batch.num_columns(), 1)
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.schema.field_name(0), "Count")
    return batch.column_at(0).as_primitive[DType.int64]().get(0)


def _refusal(got: SoRefusal, step: Int, message: String) raises:
    assert_equal(got.step, step)
    assert_equal(got.message, message)


def _read_back(
    library: Int, path: String, name: String, sql: String
) raises -> List[Int64]:
    """The first column of `sql`, INT64, a query over the Parquet file `path`
    registered as `name` on a session of its own."""
    var door = open_sql_door(library)
    door.register_parquet(name, path)
    var batch = only_batch(door.run(door.bind(sql)))
    var out = List[Int64]()
    for i in range(batch.num_rows()):
        out.append(batch.column_at(0).as_primitive[DType.int64]().get(i))
    return out^


def _read(path: String) raises -> List[UInt8]:
    var fh = open(path, "r")
    var bytes = fh.read_bytes()
    fh^.close()
    return bytes^


def _text(path: String) raises -> String:
    return String(unsafe_from_utf8=Span(_read(path)))


def _gunzip(path: String, size: Int) raises -> String:
    var raw = _read(path)
    assert_equal(raw[0], UInt8(0x1F), path)
    assert_equal(raw[1], UInt8(0x8B), path)
    return String(unsafe_from_utf8=Span(Gzip[6].decompress(Span(raw), size)))


def _unzstd(path: String, size: Int) raises -> String:
    var raw = _read(path)
    assert_equal(raw[0], UInt8(0x28), path)
    assert_equal(raw[3], UInt8(0xFD), path)
    var out = List[UInt8](capacity=size + 1)
    out.resize(size + 1, UInt8(0))
    var n = zstd_decompress_into(Span(out), Span(raw))
    out.resize(n, UInt8(0))
    return String(unsafe_from_utf8=Span(out))


def _footer(path: String) raises -> FileMetaData:
    var bytes = _read(path)
    var n = len(bytes)
    var flen = (
        Int(bytes[n - 8])
        | (Int(bytes[n - 7]) << 8)
        | (Int(bytes[n - 6]) << 16)
        | (Int(bytes[n - 5]) << 24)
    )
    # SAFETY: the view covers the `flen` footer bytes inside `bytes`, which
    # outlives the parse; the parser copies what it keeps.
    var view = ByteView(bytes.unsafe_ptr() + (n - 8 - flen), flen)
    return parse_full_metadata(view)


def _every_parquet_codec_is_the_footers_codec(library: Int) raises:
    var door = _with_t(library, "every_parquet_codec_is_the_footers_codec")
    var d = _dir("codecs")
    var wcodecs: List[UInt8] = [
        WCOMP_SNAPPY, WCOMP_UNCOMPRESSED, WCOMP_ZSTD, WCOMP_GZIP, WCOMP_LZ4
    ]
    var codecs: List[CompressionCodec] = [
        CompressionCodec.SNAPPY, CompressionCodec.UNCOMPRESSED,
        CompressionCodec.ZSTD, CompressionCodec.GZIP, CompressionCodec.LZ4_RAW,
    ]
    for i in range(len(wcodecs)):
        var path = d + "/c" + String(i) + ".parquet"
        assert_equal(
            _count(_write(door, _ALL, path, WFMT_PARQUET, wcodecs[i])), Int64(3)
        )
        var meta = _footer(path)
        assert_true(len(meta.row_groups) >= 1)
        for rg in range(len(meta.row_groups)):
            assert_equal(len(meta.row_groups[rg].columns), 3)
            for c in range(len(meta.row_groups[rg].columns)):
                assert_true(
                    meta.row_groups[rg].columns[c].meta_data.codec == codecs[i],
                    "codec " + String(i) + " of column " + String(c),
                )
        var ks = _read_back(library, path, "back", "select k from back order by k")
        assert_equal(len(ks), 3)
        for r in range(3):
            assert_equal(ks[r], Int64(r))
        var n = _read_back(library, path, "back", "select count(s) from back")
        assert_equal(n[0], Int64(2))
    assert_equal(len(listdir(d)), len(wcodecs))


def _a_write_replaces_the_file_already_there(library: Int) raises:
    var door = _with_t(library, "a_write_replaces_the_file_already_there")
    var d = _dir("replace")
    var f = d + "/out.parquet"
    assert_equal(
        _count(_write(door, _ALL, f, WFMT_PARQUET, WCOMP_SNAPPY)), Int64(3)
    )
    assert_equal(len(_read_back(library, f, "first", "select k from first")), 3)
    assert_equal(
        _count(
            _write(
                door, "select k from t where k >= 1 order by k", f,
                WFMT_PARQUET, WCOMP_SNAPPY,
            )
        ),
        Int64(2),
    )
    var ks = _read_back(library, f, "second", "select k from second order by k")
    assert_equal(len(ks), 2)
    assert_equal(ks[0], Int64(1))
    assert_equal(ks[1], Int64(2))
    _assert_only(d, ["out.parquet"])


def _csv_and_json_bytes(library: Int) raises:
    var door = _with_t(library, "csv_and_json_bytes")
    var d = _dir("text")
    assert_equal(
        _count(_write(door, _ALL, d + "/out.csv", WFMT_CSV, WCOMP_UNCOMPRESSED)),
        Int64(3),
    )
    assert_equal(
        _count(_write(door, _ALL, d + "/out.json", WFMT_JSONL, WCOMP_UNCOMPRESSED)),
        Int64(3),
    )
    assert_equal(_text(d + "/out.csv"), String(_CSV))
    assert_equal(_text(d + "/out.json"), String(_JSON))
    _assert_only(d, ["out.csv", "out.json"])


def _gzip_and_zstd_text_decompress_to_the_plain_bytes(library: Int) raises:
    var door = _with_t(library, "gzip_and_zstd_text_decompress_to_the_plain_bytes")
    var d = _dir("compressed")
    var csv_size = String(_CSV).byte_length()
    var json_size = String(_JSON).byte_length()
    _ = _count(_write(door, _ALL, d + "/a.csv.gz", WFMT_CSV, WCOMP_GZIP))
    _ = _count(_write(door, _ALL, d + "/b.csv.zst", WFMT_CSV, WCOMP_ZSTD))
    _ = _count(_write(door, _ALL, d + "/c.json.gz", WFMT_JSONL, WCOMP_GZIP))
    _ = _count(_write(door, _ALL, d + "/d.json.zst", WFMT_JSONL, WCOMP_ZSTD))
    assert_equal(_gunzip(d + "/a.csv.gz", csv_size), String(_CSV))
    assert_equal(_unzstd(d + "/b.csv.zst", csv_size), String(_CSV))
    assert_equal(_gunzip(d + "/c.json.gz", json_size), String(_JSON))
    assert_equal(_unzstd(d + "/d.json.zst", json_size), String(_JSON))
    _assert_only(d, ["a.csv.gz", "b.csv.zst", "c.json.gz", "d.json.zst"])


def _an_empty_result_is_a_header_or_nothing(library: Int) raises:
    var door = _with_t(library, "an_empty_result_is_a_header_or_nothing")
    var d = _dir("empty")
    var q = String("select * from t where k < 0")
    assert_equal(
        _count(_write(door, q, d + "/none.csv", WFMT_CSV, WCOMP_UNCOMPRESSED)),
        Int64(0),
    )
    assert_equal(
        _count(_write(door, q, d + "/none.json", WFMT_JSONL, WCOMP_UNCOMPRESSED)),
        Int64(0),
    )
    assert_equal(
        _count(_write(door, q, d + "/none.parquet", WFMT_PARQUET, WCOMP_SNAPPY)),
        Int64(0),
    )
    assert_equal(_text(d + "/none.csv"), String("k,s,d\n"))
    assert_equal(len(_read(d + "/none.json")), 0)
    assert_equal(len(_read_back(library, d + "/none.parquet", "none", "select k from none")), 0)
    _assert_only(d, ["none.csv", "none.json", "none.parquet"])


def _refusals_at_bind_touch_no_file(library: Int) raises:
    var door = _with_t(library, "refusals_at_bind_touch_no_file")
    var d = _dir("bind")
    var url = String("s3://bucket/out.parquet")
    _refusal(
        _refused(door, _ALL, url, WFMT_PARQUET, WCOMP_SNAPPY), REFUSED_AT_BIND,
        "bind: STORAGE_URL_REFUSED: COPY ... TO '" + url
        + "': only a local file path is written",
    )
    var csv = d + "/out.csv"
    _refusal(
        _refused(door, _ALL, csv, WFMT_CSV, WCOMP_LZ4), REFUSED_AT_BIND,
        "bind: COPY_COMPRESSION_UNSUPPORTED: COPY ... TO '" + csv
        + "' (FORMAT csv, COMPRESSION lz4): CSV and JSON are written"
        " uncompressed, with gzip or with zstd",
    )
    var json = d + "/out.json"
    _refusal(
        _refused(door, _ALL, json, WFMT_JSONL, WCOMP_LZ4), REFUSED_AT_BIND,
        "bind: COPY_COMPRESSION_UNSUPPORTED: COPY ... TO '" + json
        + "' (FORMAT json, COMPRESSION lz4): CSV and JSON are written"
        " uncompressed, with gzip or with zstd",
    )
    _assert_only(d, List[String]())
    assert_equal(
        _count(_write(door, _ALL, csv, WFMT_CSV, WCOMP_UNCOMPRESSED)), Int64(3)
    )
    assert_equal(_text(csv), String(_CSV))


def _duplicate_columns_are_refused_at_execute(library: Int) raises:
    var door = _with_t(library, "duplicate_columns_are_refused_at_execute")
    var d = _dir("columns")
    var dup = String("select k, s, k from t order by k")
    var dcsv = d + "/dup.csv"
    _refusal(
        _refused(door, dup, dcsv, WFMT_CSV, WCOMP_UNCOMPRESSED), REFUSED_AT_EXECUTE,
        "execute: COPY_DUPLICATE_COLUMN: COPY ... TO '" + dcsv
        + "': the result has two columns named 'k'; give each column of a"
        " CSV file its own name (AS)",
    )
    var djson = d + "/dup.json"
    _refusal(
        _refused(door, dup, djson, WFMT_JSONL, WCOMP_UNCOMPRESSED), REFUSED_AT_EXECUTE,
        "execute: COPY_DUPLICATE_COLUMN: COPY ... TO '" + djson
        + "': the result has two columns named 'k'; give each column of a"
        " JSON file its own name (AS)",
    )
    _assert_only(d, List[String]())
    assert_equal(
        _count(_write(door, dup, d + "/dup.parquet", WFMT_PARQUET, WCOMP_SNAPPY)),
        Int64(3),
    )
    _assert_only(d, ["dup.parquet"])


def _a_missing_directory_is_storage_not_found(library: Int) raises:
    var door = _with_t(library, "a_missing_directory_is_storage_not_found")
    var d = _dir("missing")
    var gone = d + "/no_such_dir"
    var fmts: List[UInt8] = [WFMT_PARQUET, WFMT_CSV, WFMT_JSONL]
    var names: List[String] = ["out.parquet", "out.csv", "out.json"]
    for i in range(len(fmts)):
        var path = gone + "/" + names[i]
        _refusal(
            _refused(door, _ALL, path, fmts[i], WCOMP_UNCOMPRESSED),
            REFUSED_AT_EXECUTE,
            "execute: STORAGE_NOT_FOUND: write '" + path
            + "': the directory '" + gone + "' does not exist",
        )
    _assert_only(d, List[String]())


def test_every_parquet_codec_is_the_footers_codec() raises:
    _every_parquet_codec_is_the_footers_codec(LIBKOMIRA)


def test_a_write_replaces_the_file_already_there() raises:
    _a_write_replaces_the_file_already_there(LIBKOMIRA)


def test_csv_and_json_bytes() raises:
    _csv_and_json_bytes(LIBKOMIRA)


def test_gzip_and_zstd_text_decompress_to_the_plain_bytes() raises:
    _gzip_and_zstd_text_decompress_to_the_plain_bytes(LIBKOMIRA)


def test_an_empty_result_is_a_header_or_nothing() raises:
    _an_empty_result_is_a_header_or_nothing(LIBKOMIRA)


def test_refusals_at_bind_touch_no_file() raises:
    _refusals_at_bind_touch_no_file(LIBKOMIRA)


def test_duplicate_columns_are_refused_at_execute() raises:
    _duplicate_columns_are_refused_at_execute(LIBKOMIRA)


def test_a_missing_directory_is_storage_not_found() raises:
    _a_missing_directory_is_storage_not_found(LIBKOMIRA)


def test_a_wrong_library_fails_every_check() raises:
    var names = List[String]()
    var checks = List[Check]()
    names.append("every_parquet_codec_is_the_footers_codec")
    checks.append(_every_parquet_codec_is_the_footers_codec)
    names.append("a_write_replaces_the_file_already_there")
    checks.append(_a_write_replaces_the_file_already_there)
    names.append("csv_and_json_bytes")
    checks.append(_csv_and_json_bytes)
    names.append("gzip_and_zstd_text_decompress_to_the_plain_bytes")
    checks.append(_gzip_and_zstd_text_decompress_to_the_plain_bytes)
    names.append("an_empty_result_is_a_header_or_nothing")
    checks.append(_an_empty_result_is_a_header_or_nothing)
    names.append("refusals_at_bind_touch_no_file")
    checks.append(_refusals_at_bind_touch_no_file)
    names.append("duplicate_columns_are_refused_at_execute")
    checks.append(_duplicate_columns_are_refused_at_execute)
    names.append("a_missing_directory_is_storage_not_found")
    checks.append(_a_missing_directory_is_storage_not_found)
    require_each_fails(names, checks)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
