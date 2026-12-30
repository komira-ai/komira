# komira_plan_stream on libkomira: what a plan built from SQL text answers,
# writes and refuses.
#
# Each plan is bound in this process over tables of this file's own catalog
# (`plan_from_sql`, the SQL front end, which links no engine), serialized as a
# `WirePlanEnvelope` and run on a session of the library, which has no table
# registered. A refusal is status -3, and its message is komira_last_error's.
#
# What each test proves:
#   * test_a_plan_answers_its_rows: a filter and a sort, and an aggregate
#     (count, min, max), over a three-row Parquet file answer their column
#     names, rows and values, twice on one session. Catches a plan door that
#     needs the table registered.
#   * test_a_plan_of_no_rows_keeps_the_schema: a scan of the no-row fixture is
#     one batch of no rows with the file's two columns.
#   * test_a_plan_result_outlives_its_session: the rows are whole after the
#     session that ran the plan is freed.
#   * test_sql_text_is_not_a_plan: the bytes of `SELECT 1 AS n` are refused at
#     `decode`: the door never falls back to SQL.
#   * test_refusals_name_their_step: garbage bytes are refused at `decode`; a
#     plan whose file was removed after it was built is refused at `lower`,
#     naming the file; the session runs a good plan in between.
#   * test_a_write_envelope_writes_parquet: an envelope with a write target,
#     Parquet uncompressed and Parquet snappy, answers one batch of one NOT
#     NULL INT64 column `Count` holding the rows written; the file read back
#     on a fresh session has the plan's rows and column name.
#   * test_a_refused_write_touches_no_file: a destination URL is refused at
#     `bind` (`STORAGE_URL_REFUSED`) and a destination in a directory that
#     does not exist at `execute` (`STORAGE_NOT_FOUND`), each with its step and
#     code; CSV with lz4 is refused at `bind` (`COPY_COMPRESSION_UNSUPPORTED`)
#     and the existing file at its destination keeps its bytes; after each the
#     session runs a good plan. JSON lines with lz4 is refused at `bind` the
#     same way; a write whose plan is refused at `lower` (its file removed
#     after the plan was built) also leaves the destination's bytes; neither
#     the URL nor the missing directory is created.
#   * test_a_write_replaces_its_destination: a second write to one path
#     replaces the first file with the second plan's rows.
#   (What the C calls do not show, that a plan parses no SQL and answers and
#   writes what the SQL door does, is src/so's test_sources.)
#
# Each check runs on the published libkomira. test_a_wrong_library_fails_every_check
# runs all of them on the wrong-row stand-in (checks.mojo), once answering
# every call and once refusing every call, and each has to fail both times.
from std.os import remove
from std.os.path import exists
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatchBuilder, SchemaBuilder
from arrow.table import Table
from arrow.write_target import (
    WCOMP_LZ4,
    WCOMP_SNAPPY,
    WCOMP_UNCOMPRESSED,
    WFMT_CSV,
    WFMT_JSONL,
    WFMT_PARQUET,
    WriteTarget,
)
from komira_so_door import LIBKOMIRA, Check, SoDoor, SoRefusal, open_door, require_each_fails
from parquet_footers.parquet_footers import ParquetFooters
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from plan_wire import plan_to_bytes, plan_to_bytes_with_write_target
from runtime_paths import test_tmpdir
from sql.sql_catalog import SqlCatalog
from sql.sql_frontend import plan_from_sql
from sql_parquet_catalog.catalog_tables import register_parquet_table

comptime PARQUET = "two_columns.parquet"
comptime COPY_COMPRESSION_UNSUPPORTED = "COPY_COMPRESSION_UNSUPPORTED"
comptime STORAGE_NOT_FOUND = "STORAGE_NOT_FOUND"
comptime STORAGE_URL_REFUSED = "STORAGE_URL_REFUSED"
# The steps of komira.h (src/so/abi/komira.tsv).
comptime KOMIRA_STEP_NONE = 0
comptime KOMIRA_STEP_BIND = 2
comptime KOMIRA_STEP_LOWER = 4
comptime KOMIRA_STEP_EXECUTE = 5


struct _Author(Movable):
    """What a client binds SQL text with: its own catalog and footer reader."""

    var catalog: SqlCatalog
    var footers: ParquetFooters

    def __init__(out self):
        self.catalog = SqlCatalog()
        self.footers = ParquetFooters()

    def register(mut self, name: String, path: String) raises:
        register_parquet_table(self.catalog, name, path, self.footers)


def _three_row_parquet(path: String) raises -> String:
    """A Parquet file at `path` of one INT64 column `k` holding 1, 2 and 3."""
    var arr = PrimitiveArray[DType.int64].allocate(3)
    for i in range(3):
        arr.set(i, Scalar[DType.int64](i + 1))
    var sb = SchemaBuilder()
    sb.add_field(Field(String("k"), ArrowType.INT64, False))
    var rbb = RecordBatchBuilder()
    rbb.add_column(Column.from_primitive[DType.int64](arr^))
    var bytes = write_record_batch_to_parquet_bytes(rbb.build(sb.build()))
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()
    return path


def _plan_bytes(s: _Author, sql: String) raises -> List[UInt8]:
    """The `WirePlanEnvelope` of `sql` bound against `s`'s catalog."""
    var plan = plan_from_sql(sql, s.catalog, s.footers)
    return plan_to_bytes(plan)


def _int64_rows(result: Table) raises -> List[List[Int64]]:
    """Every row of `result` as its INT64 values, in answer order."""
    var rows = List[List[Int64]]()
    for b in range(result.num_chunks()):
        ref batch = result.chunk(b)
        for r in range(batch.num_rows()):
            var row = List[Int64]()
            for c in range(batch.num_columns()):
                row.append(batch.column_at(c).as_primitive[DType.int64]().get(r))
            rows.append(row^)
    return rows^


def _refusal(mut door: SoDoor, bytes: List[UInt8]) raises -> SoRefusal:
    """How the library refuses `bytes`; raises when it answers."""
    var refusal = door.refusal(bytes)
    assert_equal(refusal.status, -3)
    return refusal^


def _check_a_plan_answers_its_rows(library: Int) raises:
    var authoring = _Author()
    authoring.register("three", _three_row_parquet(test_tmpdir() + "/plan_three.parquet"))
    var door = open_door(library)
    for _ in range(2):
        var by_sort = door.run(
            _plan_bytes(authoring, String("select k from three where k >= 2 order by k desc"))
        )
        assert_equal(by_sort.num_columns(), 1)
        assert_equal(by_sort.schema().field_name(0), "k")
        var sorted = _int64_rows(by_sort)
        assert_equal(len(sorted), 2)
        assert_equal(sorted[0][0], Int64(3))
        assert_equal(sorted[1][0], Int64(2))
        var by_agg = door.run(
            _plan_bytes(authoring, String("select count(*) as n, min(k) as lo, max(k) as hi from three"))
        )
        assert_equal(by_agg.num_columns(), 3)
        assert_equal(by_agg.schema().field_name(0), "n")
        assert_equal(by_agg.schema().field_name(1), "lo")
        assert_equal(by_agg.schema().field_name(2), "hi")
        var agg = _int64_rows(by_agg)
        assert_equal(len(agg), 1)
        assert_equal(agg[0][0], Int64(3))
        assert_equal(agg[0][1], Int64(1))
        assert_equal(agg[0][2], Int64(3))


def _check_a_plan_of_no_rows_keeps_the_schema(library: Int) raises:
    var authoring = _Author()
    var bytes = _plan_bytes(
        authoring,
        String("select i64, s from read_parquet('") + PARQUET + String("')"),
    )
    var fresh = open_door(library)
    var result = fresh.run(bytes)
    assert_equal(result.schema().num_columns(), 2)
    assert_equal(result.schema().field_name(0), String("i64"))
    assert_equal(result.schema().field_name(1), String("s"))
    assert_equal(result.num_chunks(), 1)
    assert_equal(result.chunk(0).num_rows(), 0)


def _run_on_a_freed_session(library: Int, bytes: List[UInt8]) raises -> Table:
    """The answer of a session that is freed when this returns."""
    var fresh = open_door(library)
    var result = fresh.run(bytes)
    _ = fresh^
    return result^


def _check_a_plan_result_outlives_its_session(library: Int) raises:
    var authoring = _Author()
    _three(authoring, String("plan_outlives.parquet"))
    var bytes = _plan_bytes(authoring, String("select k from three order by k"))
    var result = _run_on_a_freed_session(library, bytes)
    var rows = _int64_rows(result)
    assert_equal(len(rows), 3)
    for i in range(3):
        assert_equal(rows[i][0], Int64(i + 1))


def _check_sql_text_is_not_a_plan(library: Int) raises:
    var s = open_door(library)
    var text = String("SELECT 1 AS n")
    var bytes = List[UInt8]()
    for b in text.as_bytes():
        bytes.append(b)
    var refusal = _refusal(s, bytes)
    assert_true(
        refusal.message.startswith("decode: "),
        "SQL text as plan bytes reads: " + refusal.message,
    )


def _check_refusals_name_their_step(library: Int) raises:
    var authoring = _Author()
    var path = _three_row_parquet(test_tmpdir() + "/plan_removed.parquet")
    authoring.register(String("gone"), path)
    var good = _plan_bytes(authoring, String("select k from gone"))
    var s = open_door(library)

    var garbage = List[UInt8]()
    garbage.append(UInt8(0xFF))
    garbage.append(UInt8(0x00))
    var decode = _refusal(s, garbage)
    assert_true(decode.message.startswith("decode: "), "garbage bytes read: " + decode.message)
    assert_equal(decode.step, KOMIRA_STEP_NONE)

    # The session runs a good plan after the refusal.
    assert_equal(len(_int64_rows(s.run(good))), 3)

    remove(path)
    var lower = _refusal(s, good)
    assert_true(lower.message.startswith("lower: "), "a removed file reads: " + lower.message)
    assert_true("plan_removed.parquet" in lower.message, "the refusal does not name the file: " + lower.message)
    assert_equal(lower.step, KOMIRA_STEP_LOWER)


def _write_bytes(
    s: _Author, sql: String, path: String, fmt: UInt8, codec: UInt8
) raises -> List[UInt8]:
    """The `WirePlanEnvelope` of `sql` bound against `s`'s catalog, with the
    destination `path` in format `fmt` and compression `codec`."""
    var plan = plan_from_sql(sql, s.catalog, s.footers)
    return plan_to_bytes_with_write_target(
        plan, WriteTarget(path, fmt, codec)
    )


def _three(mut s: _Author, name: String) raises:
    """Register the three-row file as the table `three` on `s`."""
    s.register("three", _three_row_parquet(test_tmpdir() + "/" + name))


def _assert_count(result: Table, rows: Int) raises:
    """`result` is one batch of one row: the NOT NULL INT64 `Count`."""
    assert_equal(result.num_chunks(), 1)
    assert_equal(result.schema().num_columns(), 1)
    assert_equal(result.schema().field_name(0), String("Count"))
    assert_true(not result.schema().field_nullable(0), "Count is NOT NULL")
    var got = _int64_rows(result)
    assert_equal(len(got), 1)
    assert_equal(got[0][0], Int64(rows))


def _read(path: String) raises -> List[UInt8]:
    var fh = open(path, "r")
    var bytes = fh.read_bytes()
    fh^.close()
    return bytes^


def _assert_k_rows(path: String, want: List[Int64]) raises:
    """The Parquet file at `path`, read on a fresh session, holds the column
    `k` with exactly `want`, in order."""
    var reader = _Author()
    reader.register("back", path)
    var door = SoDoor.open()
    var result = door.run(_plan_bytes(reader, String("select k from back order by k")))
    assert_equal(result.schema().field_name(0), String("k"))
    var got = _int64_rows(result)
    assert_equal(len(got), len(want))
    for i in range(len(want)):
        assert_equal(got[i][0], want[i])


def _check_a_write_envelope_writes_parquet(library: Int) raises:
    var authoring = _Author()
    _three(authoring, String("plan_write_src.parquet"))
    var fresh = open_door(library)
    var codecs = List[UInt8]()
    codecs.append(WCOMP_UNCOMPRESSED)
    codecs.append(WCOMP_SNAPPY)
    for i in range(len(codecs)):
        var path = test_tmpdir() + "/plan_write_out_" + String(i) + ".parquet"
        var bytes = _write_bytes(
            authoring,
            String("select k from three where k >= 2"),
            path,
            WFMT_PARQUET,
            codecs[i],
        )
        _assert_count(fresh.run(bytes), 2)
        var want = List[Int64]()
        want.append(2)
        want.append(3)
        _assert_k_rows(path, want)


def _check_a_refused_write_touches_no_file(library: Int) raises:
    var authoring = _Author()
    _three(authoring, String("plan_refused_src.parquet"))
    var good = _plan_bytes(authoring, String("select k from three"))
    var query = String("select k from three")
    var s = open_door(library)

    var url = _refusal(
        s,
        _write_bytes(
            authoring,
            query,
            String("s3://bucket/o.parquet"),
            WFMT_PARQUET,
            WCOMP_SNAPPY,
        ),
    )
    assert_true(url.message.startswith("bind: " + String(STORAGE_URL_REFUSED)), url.message)
    assert_equal(url.step, KOMIRA_STEP_BIND)
    assert_equal(url.code, String(STORAGE_URL_REFUSED))
    assert_true(not exists(String("s3:")), "a refused URL made a directory")
    assert_equal(len(_int64_rows(s.run(good))), 3)

    var missing = test_tmpdir() + "/plan_no_such_dir/o.parquet"
    var gone = _refusal(
        s,
        _write_bytes(authoring, query, missing, WFMT_PARQUET, WCOMP_SNAPPY),
    )
    assert_true(
        gone.message.startswith("execute: " + String(STORAGE_NOT_FOUND)), gone.message
    )
    assert_equal(gone.step, KOMIRA_STEP_EXECUTE)
    assert_equal(gone.code, String(STORAGE_NOT_FOUND))
    assert_true(
        not exists(test_tmpdir() + "/plan_no_such_dir"),
        "a refused write made the missing directory",
    )
    assert_equal(len(_int64_rows(s.run(good))), 3)

    var existing = test_tmpdir() + "/plan_refused_existing.csv"
    var fh = open(existing, "w")
    fh.write(String("keep me\n"))
    fh^.close()
    var before = _read(existing)
    var lz4 = _refusal(
        s, _write_bytes(authoring, query, existing, WFMT_CSV, WCOMP_LZ4)
    )
    assert_true(
        lz4.message.startswith("bind: " + String(COPY_COMPRESSION_UNSUPPORTED)), lz4.message
    )
    assert_equal(lz4.step, KOMIRA_STEP_BIND)
    assert_equal(lz4.code, String(COPY_COMPRESSION_UNSUPPORTED))
    assert_true(_read(existing) == before, "a refused write changed the file")
    var lz4_json = _refusal(
        s, _write_bytes(authoring, query, existing, WFMT_JSONL, WCOMP_LZ4)
    )
    assert_true(
        lz4_json.message.startswith("bind: " + String(COPY_COMPRESSION_UNSUPPORTED)),
        lz4_json.message,
    )
    assert_true(_read(existing) == before, "a refused JSON write changed the file")
    assert_equal(len(_int64_rows(s.run(good))), 3)

    # A plan refused after `bind` (its file removed once it was built, so
    # `lower` refuses) leaves the destination as it was.
    var src = _three_row_parquet(test_tmpdir() + "/plan_refused_late_src.parquet")
    var late = _Author()
    late.register(String("late"), src)
    var doomed = _write_bytes(late, String("select k from late"), existing, WFMT_CSV, WCOMP_UNCOMPRESSED)
    remove(src)
    var lowered = _refusal(s, doomed)
    assert_true(lowered.message.startswith("lower: "), lowered.message)
    assert_equal(lowered.step, KOMIRA_STEP_LOWER)
    assert_true(_read(existing) == before, "a write refused at lower changed the file")
    assert_equal(len(_int64_rows(s.run(good))), 3)


def _check_a_write_replaces_its_destination(library: Int) raises:
    var authoring = _Author()
    _three(authoring, String("plan_replace_src.parquet"))
    var path = test_tmpdir() + "/plan_replace_out.parquet"
    var fresh = open_door(library)
    _assert_count(
        fresh.run(
            _write_bytes(authoring, String("select k from three"), path, WFMT_PARQUET, WCOMP_SNAPPY)
        ),
        3,
    )
    _assert_count(
        fresh.run(
            _write_bytes(authoring, String("select k from three where k = 2"), path, WFMT_PARQUET, WCOMP_SNAPPY)
        ),
        1,
    )
    var want = List[Int64]()
    want.append(2)
    _assert_k_rows(path, want)


def test_a_plan_answers_its_rows() raises:
    _check_a_plan_answers_its_rows(LIBKOMIRA)


def test_a_plan_of_no_rows_keeps_the_schema() raises:
    _check_a_plan_of_no_rows_keeps_the_schema(LIBKOMIRA)


def test_a_plan_result_outlives_its_session() raises:
    _check_a_plan_result_outlives_its_session(LIBKOMIRA)


def test_sql_text_is_not_a_plan() raises:
    _check_sql_text_is_not_a_plan(LIBKOMIRA)


def test_refusals_name_their_step() raises:
    _check_refusals_name_their_step(LIBKOMIRA)


def test_a_write_envelope_writes_parquet() raises:
    _check_a_write_envelope_writes_parquet(LIBKOMIRA)


def test_a_refused_write_touches_no_file() raises:
    _check_a_refused_write_touches_no_file(LIBKOMIRA)


def test_a_write_replaces_its_destination() raises:
    _check_a_write_replaces_its_destination(LIBKOMIRA)


def test_a_wrong_library_fails_every_check() raises:
    var names = List[String]()
    var checks = List[Check]()
    names.append("a_plan_answers_its_rows")
    checks.append(_check_a_plan_answers_its_rows)
    names.append("a_plan_of_no_rows_keeps_the_schema")
    checks.append(_check_a_plan_of_no_rows_keeps_the_schema)
    names.append("a_plan_result_outlives_its_session")
    checks.append(_check_a_plan_result_outlives_its_session)
    names.append("sql_text_is_not_a_plan")
    checks.append(_check_sql_text_is_not_a_plan)
    names.append("refusals_name_their_step")
    checks.append(_check_refusals_name_their_step)
    names.append("a_write_envelope_writes_parquet")
    checks.append(_check_a_write_envelope_writes_parquet)
    names.append("a_refused_write_touches_no_file")
    checks.append(_check_a_refused_write_touches_no_file)
    names.append("a_write_replaces_its_destination")
    checks.append(_check_a_write_replaces_its_destination)
    require_each_fails(names, checks)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
