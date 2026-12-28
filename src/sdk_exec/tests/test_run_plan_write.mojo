# =============================================================================
# run_plan_write: a logical plan's answer written to a local file
# =============================================================================
#
# Covers: run_plan_write (engine_plan) of a plan bound from SQL, with a
# WriteTarget (arrow.write_target) naming the file, its format and its
# compression, and what engine_write does with it: a Parquet file whose footer
# names each of the five codecs and that reads back as the rows written; a
# CSV and a newline-delimited JSON file in the bytes DuckDB's COPY writes,
# plain, gzip and zstd; an empty result; a file already there replaced whole;
# a destination URL and CSV or JSON with lz4 refused at `bind` with no file
# touched; a TIME column and two columns of one name refused at `execute` with
# no file touched; a missing directory refused as STORAGE_NOT_FOUND; a full
# disk injected through the file system's test seam leaving the old file and
# no temporary file.
#
# Each plan is bound from SQL on one context (`plan_from_sql`, which is not the
# SQL door) and run by `run_plan_write` on a context; a file written is read
# back by `run_plan` over a plan bound on it. Each test writes into its own
# directory under test_tmpdir() and lists it afterwards, so a temporary file
# left behind, or a file a refused write should not have made, fails the test.
#
# The table `t` has 3 rows: k BIGINT NOT NULL 0..2, and nullable s VARCHAR
# ("x,y", the empty string, NULL) and d DATE (1970-01-01, 1969-12-31, NULL).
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
#   * test_unwritable_columns_are_refused_at_execute: a TIME column to
#     Parquet, CSV and JSON, and two columns named k to CSV and JSON, are
#     refused at `execute` by exact message with no file made; two columns of
#     one name are written to Parquet.
#   * test_a_missing_directory_is_storage_not_found: Parquet, CSV and JSON to
#     a directory that does not exist are STORAGE_NOT_FOUND at `execute` and
#     nothing is made.
#   * test_a_failed_write_leaves_the_old_file: a full disk injected through
#     the file system's test seam gives STORAGE_IO at `execute`, the old CSV
#     file keeps its bytes, no temporary file is left and the next write
#     works.

from std.ffi import external_call
from std.os import listdir, makedirs
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.boolean_array import BooleanArray
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from arrow.string_array import StringArray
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
from fs.atomic_write import STORAGE_IO, STORAGE_NOT_FOUND
from parquet.metadata_parser import parse_full_metadata
from parquet_api.metadata import FileMetaData
from parquet_api.types import CompressionCodec
from plan_ir.logical_plan import LogicalPlan
from runtime_paths import test_tmpdir
from sdk_exec.engine_catalog import register_parquet
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import (
    STEP_BIND,
    STEP_EXECUTE,
    SqlOutcome,
    run_plan,
    run_plan_write,
)
from sdk_exec.engine_write import (
    COPY_COMPRESSION_UNSUPPORTED,
    COPY_COUNT_COLUMN,
    COPY_DUPLICATE_COLUMN,
    COPY_TYPE_UNSUPPORTED,
    STORAGE_URL_REFUSED,
)
from sql.sql_frontend import plan_from_sql

# KOMIRA_FS_INJECT_* in src/fs/_fs_shim.c.
comptime _INJECT_NONE: Int32 = 0
comptime _INJECT_WRITE: Int32 = 2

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


def _context_with_t() raises -> EngineContext:
    var ctx = EngineContext(EngineOptions(worker_count=2))
    ctx.catalog.add_in_memory("t", _table())
    return ctx^


def _plan(ctx: EngineContext, sql: String) raises -> LogicalPlan:
    return plan_from_sql(sql, ctx.catalog, ctx.footers)


def _write(
    mut ctx: EngineContext, sql: String, path: String, fmt: UInt8, codec: UInt8
) raises -> SqlOutcome:
    return run_plan_write(ctx, _plan(ctx, sql), WriteTarget(path, fmt, codec))


def _count(outcome: SqlOutcome) raises -> Int64:
    """The one `Count` value of a write's answer; raises on a refusal."""
    if outcome.refusal:
        ref r = outcome.refusal.value()
        raise Error("refused at " + r.step + ": " + r.reason)
    assert_equal(len(outcome.batches), 1)
    ref batch = outcome.batches[0]
    assert_equal(batch.num_columns(), 1)
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.schema.field_name(0), String(COPY_COUNT_COLUMN))
    return batch.column_at(0).as_primitive[DType.int64]().get(0)


def _refusal(outcome: SqlOutcome, step: String, reason: String) raises:
    assert_true(Bool(outcome.refusal), "not refused")
    assert_equal(outcome.refusal.value().step, step)
    assert_equal(outcome.refusal.value().reason, reason)


def _ints(
    mut ctx: EngineContext, sql: String, column: Int = 0
) raises -> List[Int64]:
    """Column `column` of the INT64 answer of `sql`, run as a plan."""
    var outcome = run_plan(ctx, _plan(ctx, sql))
    if outcome.refusal:
        ref r = outcome.refusal.value()
        raise Error("refused at " + r.step + ": " + r.reason)
    var out = List[Int64]()
    for b in range(len(outcome.batches)):
        ref batch = outcome.batches[b]
        for i in range(batch.num_rows()):
            out.append(batch.column_at(column).as_primitive[DType.int64]().get(i))
    return out^


def _read_back(path: String, name: String, sql: String) raises -> List[Int64]:
    """The first column of `sql`, a query over the Parquet file `path`
    registered as `name` on a context of its own."""
    var ctx = EngineContext(EngineOptions(worker_count=2))
    register_parquet(ctx, name, path)
    return _ints(ctx, sql)


def _read(path: String) raises -> List[UInt8]:
    var fh = open(path, "r")
    var bytes = fh.read_bytes()
    fh.close()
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


def test_every_parquet_codec_is_the_footers_codec() raises:
    var ctx = _context_with_t()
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
            _count(_write(ctx, _ALL, path, WFMT_PARQUET, wcodecs[i])), Int64(3)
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
        var ks = _read_back(path, "back", "select k from back order by k")
        assert_equal(len(ks), 3)
        for r in range(3):
            assert_equal(ks[r], Int64(r))
        var n = _read_back(path, "back", "select count(s) from back")
        assert_equal(n[0], Int64(2))
    assert_equal(len(listdir(d)), len(wcodecs))


def test_a_write_replaces_the_file_already_there() raises:
    var ctx = _context_with_t()
    var d = _dir("replace")
    var f = d + "/out.parquet"
    assert_equal(
        _count(_write(ctx, _ALL, f, WFMT_PARQUET, WCOMP_SNAPPY)), Int64(3)
    )
    assert_equal(len(_read_back(f, "first", "select k from first")), 3)
    assert_equal(
        _count(
            _write(
                ctx, "select k from t where k >= 1 order by k", f,
                WFMT_PARQUET, WCOMP_SNAPPY,
            )
        ),
        Int64(2),
    )
    var ks = _read_back(f, "second", "select k from second order by k")
    assert_equal(len(ks), 2)
    assert_equal(ks[0], Int64(1))
    assert_equal(ks[1], Int64(2))
    _assert_only(d, ["out.parquet"])


def test_csv_and_json_bytes() raises:
    var ctx = _context_with_t()
    var d = _dir("text")
    assert_equal(
        _count(_write(ctx, _ALL, d + "/out.csv", WFMT_CSV, WCOMP_UNCOMPRESSED)),
        Int64(3),
    )
    assert_equal(
        _count(_write(ctx, _ALL, d + "/out.json", WFMT_JSONL, WCOMP_UNCOMPRESSED)),
        Int64(3),
    )
    assert_equal(_text(d + "/out.csv"), String(_CSV))
    assert_equal(_text(d + "/out.json"), String(_JSON))
    _assert_only(d, ["out.csv", "out.json"])


def test_gzip_and_zstd_text_decompress_to_the_plain_bytes() raises:
    var ctx = _context_with_t()
    var d = _dir("compressed")
    var csv_size = String(_CSV).byte_length()
    var json_size = String(_JSON).byte_length()
    _ = _count(_write(ctx, _ALL, d + "/a.csv.gz", WFMT_CSV, WCOMP_GZIP))
    _ = _count(_write(ctx, _ALL, d + "/b.csv.zst", WFMT_CSV, WCOMP_ZSTD))
    _ = _count(_write(ctx, _ALL, d + "/c.json.gz", WFMT_JSONL, WCOMP_GZIP))
    _ = _count(_write(ctx, _ALL, d + "/d.json.zst", WFMT_JSONL, WCOMP_ZSTD))
    assert_equal(_gunzip(d + "/a.csv.gz", csv_size), String(_CSV))
    assert_equal(_unzstd(d + "/b.csv.zst", csv_size), String(_CSV))
    assert_equal(_gunzip(d + "/c.json.gz", json_size), String(_JSON))
    assert_equal(_unzstd(d + "/d.json.zst", json_size), String(_JSON))
    _assert_only(d, ["a.csv.gz", "b.csv.zst", "c.json.gz", "d.json.zst"])


def test_an_empty_result_is_a_header_or_nothing() raises:
    var ctx = _context_with_t()
    var d = _dir("empty")
    var q = String("select * from t where k < 0")
    assert_equal(
        _count(_write(ctx, q, d + "/none.csv", WFMT_CSV, WCOMP_UNCOMPRESSED)),
        Int64(0),
    )
    assert_equal(
        _count(_write(ctx, q, d + "/none.json", WFMT_JSONL, WCOMP_UNCOMPRESSED)),
        Int64(0),
    )
    assert_equal(
        _count(_write(ctx, q, d + "/none.parquet", WFMT_PARQUET, WCOMP_SNAPPY)),
        Int64(0),
    )
    assert_equal(_text(d + "/none.csv"), String("k,s,d\n"))
    assert_equal(len(_read(d + "/none.json")), 0)
    assert_equal(len(_read_back(d + "/none.parquet", "none", "select k from none")), 0)
    _assert_only(d, ["none.csv", "none.json", "none.parquet"])


def test_refusals_at_bind_touch_no_file() raises:
    var ctx = _context_with_t()
    var d = _dir("bind")
    var url = String("s3://bucket/out.parquet")
    _refusal(
        _write(ctx, _ALL, url, WFMT_PARQUET, WCOMP_SNAPPY), String(STEP_BIND),
        String(STORAGE_URL_REFUSED) + ": COPY ... TO '" + url
        + "': only a local file path is written",
    )
    var csv = d + "/out.csv"
    _refusal(
        _write(ctx, _ALL, csv, WFMT_CSV, WCOMP_LZ4), String(STEP_BIND),
        String(COPY_COMPRESSION_UNSUPPORTED) + ": COPY ... TO '" + csv
        + "' (FORMAT csv, COMPRESSION lz4): CSV and JSON are written"
        " uncompressed, with gzip or with zstd",
    )
    var json = d + "/out.json"
    _refusal(
        _write(ctx, _ALL, json, WFMT_JSONL, WCOMP_LZ4), String(STEP_BIND),
        String(COPY_COMPRESSION_UNSUPPORTED) + ": COPY ... TO '" + json
        + "' (FORMAT json, COMPRESSION lz4): CSV and JSON are written"
        " uncompressed, with gzip or with zstd",
    )
    _assert_only(d, List[String]())
    assert_equal(
        _count(_write(ctx, _ALL, csv, WFMT_CSV, WCOMP_UNCOMPRESSED)), Int64(3)
    )
    assert_equal(_text(csv), String(_CSV))


def test_unwritable_columns_are_refused_at_execute() raises:
    var ctx = _context_with_t()
    var d = _dir("columns")
    var tm = PrimitiveArray[DType.int64].allocate(2)
    tm.set(0, 0)
    tm.set(1, 45_045_000_000)
    var sb = SchemaBuilder()
    sb.add_field(Field("tm", ArrowType.TIME64_US, False))
    var rb = RecordBatchBuilder()
    rb.add_column(
        Column.from_primitive_with_arrow_type[DType.int64](tm^, ArrowType.TIME64_US)
    )
    ctx.catalog.add_in_memory("clock", rb.build(sb.build()))
    var pq = d + "/tm.parquet"
    _refusal(
        _write(ctx, "select * from clock", pq, WFMT_PARQUET, WCOMP_SNAPPY),
        String(STEP_EXECUTE),
        String(COPY_TYPE_UNSUPPORTED) + ": COPY ... TO '" + pq
        + "': column 'tm' has type " + String(ArrowType.TIME64_US)
        + ", which is not written to Parquet yet",
    )
    var csv = d + "/tm.csv"
    _refusal(
        _write(ctx, "select * from clock", csv, WFMT_CSV, WCOMP_UNCOMPRESSED),
        String(STEP_EXECUTE),
        String(COPY_TYPE_UNSUPPORTED) + ": COPY ... TO '" + csv
        + "': column 'tm' has type " + String(ArrowType.TIME64_US)
        + ", which is not written to CSV yet",
    )
    var json = d + "/tm.json"
    _refusal(
        _write(ctx, "select * from clock", json, WFMT_JSONL, WCOMP_UNCOMPRESSED),
        String(STEP_EXECUTE),
        String(COPY_TYPE_UNSUPPORTED) + ": COPY ... TO '" + json
        + "': column 'tm' has type " + String(ArrowType.TIME64_US)
        + ", which is not written to JSON yet",
    )
    var dup = String("select k, s, k from t order by k")
    var dcsv = d + "/dup.csv"
    _refusal(
        _write(ctx, dup, dcsv, WFMT_CSV, WCOMP_UNCOMPRESSED), String(STEP_EXECUTE),
        String(COPY_DUPLICATE_COLUMN) + ": COPY ... TO '" + dcsv
        + "': the result has two columns named 'k'; give each column of a"
        " CSV file its own name (AS)",
    )
    var djson = d + "/dup.json"
    _refusal(
        _write(ctx, dup, djson, WFMT_JSONL, WCOMP_UNCOMPRESSED), String(STEP_EXECUTE),
        String(COPY_DUPLICATE_COLUMN) + ": COPY ... TO '" + djson
        + "': the result has two columns named 'k'; give each column of a"
        " JSON file its own name (AS)",
    )
    _assert_only(d, List[String]())
    assert_equal(
        _count(_write(ctx, dup, d + "/dup.parquet", WFMT_PARQUET, WCOMP_SNAPPY)),
        Int64(3),
    )
    _assert_only(d, ["dup.parquet"])


def test_a_missing_directory_is_storage_not_found() raises:
    var ctx = _context_with_t()
    var d = _dir("missing")
    var gone = d + "/no_such_dir"
    var fmts: List[UInt8] = [WFMT_PARQUET, WFMT_CSV, WFMT_JSONL]
    var names: List[String] = ["out.parquet", "out.csv", "out.json"]
    for i in range(len(fmts)):
        var path = gone + "/" + names[i]
        _refusal(
            _write(ctx, _ALL, path, fmts[i], WCOMP_UNCOMPRESSED),
            String(STEP_EXECUTE),
            String(STORAGE_NOT_FOUND) + ": write '" + path
            + "': the directory '" + gone + "' does not exist",
        )
    _assert_only(d, List[String]())


def test_a_failed_write_leaves_the_old_file() raises:
    var ctx = _context_with_t()
    var d = _dir("full")
    var f = d + "/out.csv"
    assert_equal(
        _count(
            _write(ctx, "select k from t order by k", f, WFMT_CSV, WCOMP_UNCOMPRESSED)
        ),
        Int64(3),
    )
    var plan = _plan(ctx, _ALL)
    external_call["komira_fs_test_inject_write_failure", NoneType](_INJECT_WRITE)
    var out = run_plan_write(ctx, plan^, WriteTarget(f, WFMT_CSV, WCOMP_UNCOMPRESSED))
    external_call["komira_fs_test_inject_write_failure", NoneType](_INJECT_NONE)
    _refusal(
        out, String(STEP_EXECUTE),
        String(STORAGE_IO) + ": write '" + f + "': write failed: errno 28 (ENOSPC)",
    )
    assert_equal(_text(f), String("k\n0\n1\n2\n"))
    _assert_only(d, ["out.csv"])
    assert_equal(
        _count(_write(ctx, _ALL, f, WFMT_CSV, WCOMP_UNCOMPRESSED)), Int64(3)
    )
    assert_equal(_text(f), String(_CSV))


def main() raises:
    var suite = TestSuite()
    suite.test[test_every_parquet_codec_is_the_footers_codec]()
    suite.test[test_a_write_replaces_the_file_already_there]()
    suite.test[test_csv_and_json_bytes]()
    suite.test[test_gzip_and_zstd_text_decompress_to_the_plain_bytes]()
    suite.test[test_an_empty_result_is_a_header_or_nothing]()
    suite.test[test_refusals_at_bind_touch_no_file]()
    suite.test[test_unwritable_columns_are_refused_at_execute]()
    suite.test[test_a_missing_directory_is_storage_not_found]()
    suite.test[test_a_failed_write_leaves_the_old_file]()
    suite^.run()
