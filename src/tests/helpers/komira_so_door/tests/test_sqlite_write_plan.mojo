# komira_plan_stream on libkomira over an envelope whose target is a table of a
# SQLite file: what the library does with a `DataFrame.to_sql` plan.
#
# Every plan reads a SQLite source table made in this run's scratch directory
# (`SqliteDatabase`, no committed fixture) and carries a database target built
# by `plan_to_bytes_with_database_target`; the plan is built in this process
# (no engine) and run on a session of the library, which has no table
# registered. The tables written are read back through the SQLite scan kind on
# a fresh session, so the file is judged by what a reader sees. A refusal is
# status -3 (a cancelled run, -6), and its message, step and code are
# komira_last_error's.
#
# What each test proves (each through libkomira):
#   * test_each_write_mode_answers_the_count_and_leaves_the_rows: create makes
#     the table and answers `Count`; create onto it again is refused as
#     DATABASE_TABLE_EXISTS and the rows stay; replace swaps the rows; append
#     adds to them; delete_rows empties the table and writes the new rows;
#     append and delete_rows on a missing table create it. Catches a mode that
#     does the work of another, a write that does not answer the rows it
#     wrote, and a refusal that touches the table.
#   * test_a_write_of_no_rows_creates_the_empty_table: a plan of no rows
#     creates the table and answers `Count` 0. Catches a driver that skips the
#     sink when there is no batch to give it.
#   * test_sqlite_constraint_violation_at_row_n_rolls_back: 2,000 rows, the
#     1,001st NULL, into a NOT NULL column of a table that holds a row: the
#     refusal is `execute: DATABASE_CONSTRAINT_VIOLATED: ... row 1001 ...` word
#     for word, and the table still holds only its row. Catches a write that
#     leaves the rows before the failing one, and a wrong row number.
#   * test_a_cancelled_control_refuses_the_write_and_creates_no_file: a run
#     handle cancelled before the call gives status -6 and QUERY_CANCELLED
#     through komira_plan_stream_run and creates no file.
#   * test_write_messages_quote_no_value: a UNIQUE violation by a row holding
#     a marker string is refused with a message that is compared whole and
#     holds no part of the marker. Catches a message that quotes a value.
#   (A write cancelled between slices, and the order of the slices, need a sink
#   of the test's own and a slice size: src/so's test_sqlite_pushdown_plan.)
from std.os.path import exists
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from arrow.table import Table
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_source_sqlite.sqlite_scan_binding import sqlite_table_binding
from db_sqlite import SqliteDatabase
from komira_so_door import SoRefusal
from komira_so_session import SoSession
from plan_ir.logical_plan import LogicalPlan
from plan_wire import (
    DATABASE_WRITE_APPEND_OR_CREATE,
    DATABASE_WRITE_CREATE,
    DATABASE_WRITE_DELETE_ROWS_OR_CREATE,
    DATABASE_WRITE_REPLACE,
    DatabaseTableTarget,
    plan_to_bytes,
    plan_to_bytes_with_database_target,
)
from runtime_paths import test_tmpdir
from scan_source.source_variant import SourceVariant

# The values of src/so/abi/komira.tsv.
comptime KOMIRA_ERR_CANCELLED = -6
comptime KOMIRA_ERR_ENGINE = -3
comptime KOMIRA_STEP_EXECUTE = 5
# The code the library gives a run a cancel stopped, and the text it leads with.
comptime QUERY_CANCELLED = "QUERY_CANCELLED"

comptime RT = BlockingRuntime[NoopSink]
comptime _CANCELLED = (
    "pipeline_exec: the query was cancelled: the caller cancelled the run"
)


def _exec_all(path: String, stmts: List[String]) raises:
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var db = SqliteDatabase(path)
    for i in range(len(stmts)):
        _ = db.execute[RT](reactor, stmts[i], List[DbValue]())


def _scratch(name: String) raises -> String:
    """A path of this file's tests in the run's scratch directory."""
    return test_tmpdir() + "/sqlite_write_" + name


def _schema() raises -> Schema:
    """The columns `a` (INT64) and `b` (STRING), both nullable."""
    var sb = SchemaBuilder()
    sb.add_field(Field(String("a"), ArrowType.INT64, True))
    sb.add_field(Field(String("b"), ArrowType.STRING, True))
    return sb.build()


def _scan(path: String, table: String) raises -> LogicalPlan:
    var binding = sqlite_table_binding(path, table, _schema())
    return LogicalPlan.scan_from_source(
        SourceVariant.from_binding(binding^), _schema(), None
    )


def _source(
    name: String, rows: Int, null_at: Int, marker: String
) raises -> String:
    """A database file `name` whose table `src` holds `rows` rows (a = 1 ..=
    rows, b = 'v<a>'), the `a` of row `null_at` NULL and its `b` the `marker`
    (when the marker is not empty)."""
    var path = _scratch(name)
    var stmts = List[String]()
    stmts.append(String("CREATE TABLE src (a INTEGER, b TEXT)"))
    stmts.append(
        String(
            "WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM c"
            " WHERE i < "
        )
        + String(rows)
        + String(") INSERT INTO src SELECT CASE WHEN i = ")
        + String(null_at)
        + String(" THEN NULL ELSE i END, CASE WHEN i = ")
        + String(null_at)
        + String(" AND '")
        + marker
        + String("' <> '' THEN '")
        + marker
        + String("' ELSE 'v' || i END FROM c")
    )
    _exec_all(path, stmts)
    return path


def _write_bytes(
    source: String, dest: String, table: String, mode: Int
) raises -> List[UInt8]:
    return plan_to_bytes_with_database_target(
        _scan(source, String("src")),
        DatabaseTableTarget(dest, table, mode),
    )


def _refusal(mut s: SoSession, bytes: List[UInt8]) raises -> SoRefusal:
    """How the library refuses `bytes`; raises when it answers."""
    var refusal = s.door.refusal(bytes)
    assert_equal(refusal.status, KOMIRA_ERR_ENGINE)
    return refusal^


def _count(result: Table) raises -> Int64:
    assert_equal(result.num_chunks(), 1)
    assert_equal(result.schema().num_columns(), 1)
    assert_equal(result.schema().field_name(0), String("Count"))
    assert_true(not result.schema().field_nullable(0), "Count is NOT NULL")
    return result.chunk(0).column_at(0).as_primitive[DType.int64]().get(0)


def _dump(dest: String, table: String) raises -> String:
    """The rows of `table` of the file `dest` as `a/b` joined by `,`, NULL
    written `NULL`, read on a fresh session."""
    var s = SoSession.open()
    var result = s.door.run(plan_to_bytes(_scan(dest, table)))
    var out = String()
    for i in range(result.num_chunks()):
        ref batch = result.chunk(i)
        var a = batch.column_at(0).as_primitive[DType.int64]()
        for r in range(batch.num_rows()):
            if out.byte_length() > 0:
                out += ","
            out += "NULL" if a.is_null(r) else String(a.get(r))
            out += "/"
            out += (
                "NULL" if batch.column_at(1).is_null_at(r) else batch.column_at(
                    1
                ).as_string().get(r)
            )
    return out


def _write(
    mut s: SoSession, source: String, dest: String, mode: Int
) raises -> Int64:
    return _count(s.door.run(_write_bytes(source, dest, String("t"), mode)))


def _existing_table(path: String) raises:
    """`t` (a INTEGER NOT NULL, b TEXT) holding the one row (7, 'keep')."""
    var stmts: List[String] = [
        String("CREATE TABLE t (a INTEGER NOT NULL, b TEXT)"),
        String("INSERT INTO t VALUES (7, 'keep')"),
    ]
    _exec_all(path, stmts)


def test_each_write_mode_answers_the_count_and_leaves_the_rows() raises:
    var source = _source(String("modes_src.db"), 3, 0, String())
    var dest = _scratch(String("modes_out.db"))
    var s = SoSession.open()
    assert_equal(_write(s, source, dest, DATABASE_WRITE_CREATE), Int64(3))
    assert_equal(_dump(dest, String("t")), String("1/v1,2/v2,3/v3"))

    var again = _refusal(
        s, _write_bytes(source, dest, String("t"), DATABASE_WRITE_CREATE)
    )
    assert_equal(
        again.message,
        String("execute: DATABASE_TABLE_EXISTS: write sqlite:")
        + dest
        + String(" table=t: the table already exists"),
    )
    assert_equal(again.step, KOMIRA_STEP_EXECUTE)
    assert_equal(again.code, String("DATABASE_TABLE_EXISTS"))
    assert_equal(_dump(dest, String("t")), String("1/v1,2/v2,3/v3"))

    assert_equal(
        _write(s, source, dest, DATABASE_WRITE_APPEND_OR_CREATE), Int64(3)
    )
    assert_equal(
        _dump(dest, String("t")),
        String("1/v1,2/v2,3/v3,1/v1,2/v2,3/v3"),
    )

    var small = _source(String("modes_small.db"), 2, 0, String())
    assert_equal(_write(s, small, dest, DATABASE_WRITE_REPLACE), Int64(2))
    assert_equal(_dump(dest, String("t")), String("1/v1,2/v2"))

    assert_equal(
        _write(s, source, dest, DATABASE_WRITE_DELETE_ROWS_OR_CREATE),
        Int64(3),
    )
    assert_equal(_dump(dest, String("t")), String("1/v1,2/v2,3/v3"))

    var fresh = _scratch(String("modes_fresh.db"))
    assert_equal(
        _write(s, small, fresh, DATABASE_WRITE_APPEND_OR_CREATE), Int64(2)
    )
    assert_equal(_dump(fresh, String("t")), String("1/v1,2/v2"))
    var fresh_delete = _scratch(String("modes_fresh_delete.db"))
    assert_equal(
        _write(s, small, fresh_delete, DATABASE_WRITE_DELETE_ROWS_OR_CREATE),
        Int64(2),
    )
    assert_equal(_dump(fresh_delete, String("t")), String("1/v1,2/v2"))


def test_a_write_of_no_rows_creates_the_empty_table() raises:
    var source = _source(String("empty_src.db"), 3, 0, String())
    var dest = _scratch(String("empty.db"))
    var s = SoSession.open()
    var plan = LogicalPlan.limit(0, _scan(source, String("src")))
    var bytes = plan_to_bytes_with_database_target(
        plan^, DatabaseTableTarget(dest, String("t"), DATABASE_WRITE_CREATE)
    )
    assert_equal(_count(s.door.run(bytes)), Int64(0))
    assert_true(exists(dest), "the empty write made no file")
    assert_equal(_dump(dest, String("t")), String())


def test_sqlite_constraint_violation_at_row_n_rolls_back() raises:
    var source = _source(String("guarded_src.db"), 2000, 1001, String())
    var dest = _scratch(String("guarded.db"))
    _existing_table(dest)
    var s = SoSession.open()
    var refusal = _refusal(
        s,
        _write_bytes(source, dest, String("t"), DATABASE_WRITE_APPEND_OR_CREATE),
    )
    var message = String(
        "execute: DATABASE_CONSTRAINT_VIOLATED: write sqlite:"
    ) + dest + String(" table=t: row 1001 violates a NOT NULL constraint")
    assert_equal(refusal.message, message)
    var last = s.last_error()
    assert_equal(last.message, message)
    assert_equal(last.step, KOMIRA_STEP_EXECUTE)
    assert_equal(last.code, String("DATABASE_CONSTRAINT_VIOLATED"))
    assert_equal(_dump(dest, String("t")), String("7/keep"))


def test_a_cancelled_control_refuses_the_write_and_creates_no_file() raises:
    var source = _source(String("pre_cancelled_src.db"), 3, 0, String())
    var dest = _scratch(String("pre_cancelled.db"))
    var s = SoSession.open()
    var control = s.door.new_run()
    control.cancel()
    var refusal = s.door.refusal(
        _write_bytes(source, dest, String("t"), DATABASE_WRITE_CREATE), control
    )
    assert_equal(
        refusal.message, String("QUERY_CANCELLED: execute: ") + _CANCELLED
    )
    assert_equal(refusal.status, KOMIRA_ERR_CANCELLED)
    assert_equal(s.last_error().code, String(QUERY_CANCELLED))
    assert_false(exists(dest), "a cancelled write created its file")


def test_write_messages_quote_no_value() raises:
    var marker = String("MARKER-5f3a9c")
    var source = _source(String("unique_src.db"), 3, 2, marker)
    var dest = _scratch(String("unique.db"))
    var stmts: List[String] = [
        String("CREATE TABLE t (a INTEGER, b TEXT UNIQUE)"),
        String("INSERT INTO t VALUES (9, '") + marker + String("')"),
    ]
    _exec_all(dest, stmts)
    var s = SoSession.open()
    var refusal = _refusal(
        s,
        _write_bytes(source, dest, String("t"), DATABASE_WRITE_APPEND_OR_CREATE),
    )
    assert_equal(
        refusal.message,
        String("execute: DATABASE_CONSTRAINT_VIOLATED: write sqlite:")
        + dest
        + String(" table=t: row 2 violates a UNIQUE constraint"),
    )
    assert_false(marker in refusal.message, "the message quotes a value")
    assert_equal(_dump(dest, String("t")), String("9/") + marker)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
