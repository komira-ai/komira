# plan_result over an envelope whose target is a table of a SQLite file: what
# komira_plan_stream does with a `DataFrame.to_sql` plan.
#
# Every plan reads a SQLite source table made in this run's scratch directory
# (`SqliteDatabase`, no committed fixture) and carries a database target built
# by `plan_to_bytes_with_database_target`. The tables written are read back
# through the SQLite scan kind on a fresh session, so the file is judged by
# what a reader sees.
#
# What each test proves:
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
#   * test_write_cancelled_after_first_batch_rolls_back: a sink that cancels
#     the run's control when its first batch has been taken (an event of the
#     run, not a timer) is refused as a cancelled run at step `execute`; the
#     write to a new file leaves no file, and the write into an existing table
#     leaves its rows. Catches a cancel that is not looked for between
#     slices, and a cancelled write that is committed or leaves its file.
#   * test_a_cancelled_control_refuses_the_write_and_creates_no_file: a
#     control cancelled before the call gives QUERY_CANCELLED through
#     plan_result and creates no file.
#   * test_write_messages_quote_no_value: a UNIQUE violation by a row holding
#     a marker string is refused with a message that is compared whole and
#     holds no part of the marker. Catches a message that quotes a value.
#   * test_slices_arrive_in_order_and_every_row_is_written: 2,000 rows in
#     slices of 300 (the last of 200) are all written, in the source's order.
#     Catches a slice that is skipped, repeated or out of order.
from std.os.path import exists
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.record_batch import RecordBatch
from arrow.schema import Field, Schema, SchemaBuilder
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_source_sqlite.sqlite_scan_binding import sqlite_table_binding
from db_source_sqlite.sqlite_table_sink import SqliteTableSink
from db_sqlite import (
    SqliteDatabase,
    TABLE_WRITE_APPEND_OR_CREATE,
    TABLE_WRITE_CREATE,
)
from pipeline_exec.source_parquet import LocalOnlyScanFs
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
from scan_source.sink import Sink
from scan_source.source_variant import SourceVariant
from sdk_exec.arrow_result import ArrowResult
from sdk_exec.engine_plan_sink import run_plan_into_sink
from sdk_exec.run_control import RunControl

from so import (
    KOMIRA_STEP_EXECUTE,
    Session,
    is_cancelled_error,
    plan_result,
)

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


def _source(rows: Int, null_at: Int, marker: String) raises -> String:
    """A database file whose table `src` holds `rows` rows (a = 1 ..= rows,
    b = 'v<a>'), the `a` of row `null_at` NULL and its `b` the `marker` (when
    the marker is not empty)."""
    var path = mkdtemp() + "/src.db"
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


def _message_of(
    mut s: Session, var bytes: List[UInt8], control: RunControl
) -> String:
    try:
        _ = plan_result(s, bytes^, control)
    except e:
        return String(e)
    return String()


def _count(result: ArrowResult) raises -> Int64:
    assert_equal(len(result.batches), 1)
    assert_equal(result.schema.num_columns(), 1)
    assert_equal(result.schema.field_name(0), String("Count"))
    assert_true(not result.schema.field_nullable(0), "Count is NOT NULL")
    return result.batches[0].column_at(0).as_primitive[DType.int64]().get(0)


def _dump(dest: String, table: String) raises -> String:
    """The rows of `table` of the file `dest` as `a/b` joined by `,`, NULL
    written `NULL`, read on a fresh session."""
    var s = Session()
    var result = plan_result(
        s, plan_to_bytes(_scan(dest, table))
    )
    var out = String()
    for i in range(len(result.batches)):
        ref batch = result.batches[i]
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
    mut s: Session, source: String, dest: String, mode: Int
) raises -> Int64:
    return _count(plan_result(s, _write_bytes(source, dest, String("t"), mode)))


def test_each_write_mode_answers_the_count_and_leaves_the_rows() raises:
    var source = _source(3, 0, String())
    var dest = mkdtemp() + "/out.db"
    var s = Session()
    assert_equal(_write(s, source, dest, DATABASE_WRITE_CREATE), Int64(3))
    assert_equal(_dump(dest, String("t")), String("1/v1,2/v2,3/v3"))

    var again = _message_of(
        s,
        _write_bytes(source, dest, String("t"), DATABASE_WRITE_CREATE),
        RunControl(),
    )
    assert_equal(
        again,
        String("execute: DATABASE_TABLE_EXISTS: write sqlite:")
        + dest
        + String(" table=t: the table already exists"),
    )
    assert_equal(s.last_error_step(), KOMIRA_STEP_EXECUTE)
    assert_equal(s.last_error_code(), String("DATABASE_TABLE_EXISTS"))
    assert_equal(_dump(dest, String("t")), String("1/v1,2/v2,3/v3"))

    assert_equal(
        _write(s, source, dest, DATABASE_WRITE_APPEND_OR_CREATE), Int64(3)
    )
    assert_equal(
        _dump(dest, String("t")),
        String("1/v1,2/v2,3/v3,1/v1,2/v2,3/v3"),
    )

    var small = _source(2, 0, String())
    assert_equal(_write(s, small, dest, DATABASE_WRITE_REPLACE), Int64(2))
    assert_equal(_dump(dest, String("t")), String("1/v1,2/v2"))

    assert_equal(
        _write(s, source, dest, DATABASE_WRITE_DELETE_ROWS_OR_CREATE),
        Int64(3),
    )
    assert_equal(_dump(dest, String("t")), String("1/v1,2/v2,3/v3"))

    var fresh = mkdtemp() + "/fresh.db"
    assert_equal(
        _write(s, small, fresh, DATABASE_WRITE_APPEND_OR_CREATE), Int64(2)
    )
    assert_equal(_dump(fresh, String("t")), String("1/v1,2/v2"))
    var fresh_delete = mkdtemp() + "/fresh_delete.db"
    assert_equal(
        _write(s, small, fresh_delete, DATABASE_WRITE_DELETE_ROWS_OR_CREATE),
        Int64(2),
    )
    assert_equal(_dump(fresh_delete, String("t")), String("1/v1,2/v2"))


def test_a_write_of_no_rows_creates_the_empty_table() raises:
    var source = _source(3, 0, String())
    var dest = mkdtemp() + "/empty.db"
    var s = Session()
    var plan = LogicalPlan.limit(0, _scan(source, String("src")))
    var bytes = plan_to_bytes_with_database_target(
        plan^, DatabaseTableTarget(dest, String("t"), DATABASE_WRITE_CREATE)
    )
    assert_equal(_count(plan_result(s, bytes^)), Int64(0))
    assert_true(exists(dest), "the empty write made no file")
    assert_equal(_dump(dest, String("t")), String())


def _existing_table(path: String) raises:
    """`t` (a INTEGER NOT NULL, b TEXT) holding the one row (7, 'keep')."""
    var stmts: List[String] = [
        String("CREATE TABLE t (a INTEGER NOT NULL, b TEXT)"),
        String("INSERT INTO t VALUES (7, 'keep')"),
    ]
    _exec_all(path, stmts)


def test_sqlite_constraint_violation_at_row_n_rolls_back() raises:
    var source = _source(2000, 1001, String())
    var dest = mkdtemp() + "/guarded.db"
    _existing_table(dest)
    var s = Session()
    var message = _message_of(
        s,
        _write_bytes(source, dest, String("t"), DATABASE_WRITE_APPEND_OR_CREATE),
        RunControl(),
    )
    assert_equal(
        message,
        String("execute: DATABASE_CONSTRAINT_VIOLATED: write sqlite:")
        + dest
        + String(" table=t: row 1001 violates a NOT NULL constraint"),
    )
    assert_equal(s.last_error(), message)
    assert_equal(s.last_error_step(), KOMIRA_STEP_EXECUTE)
    assert_equal(s.last_error_code(), String("DATABASE_CONSTRAINT_VIOLATED"))
    assert_equal(_dump(dest, String("t")), String("7/keep"))


struct _CancelAfterFirstBatch(Sink):
    """A table sink that cancels `control` as soon as its first batch is in."""

    var inner: SqliteTableSink
    var control: RunControl
    var batches: Int

    def __init__(out self, var inner: SqliteTableSink, var control: RunControl):
        self.inner = inner^
        self.control = control^
        self.batches = 0

    def init_sink(mut self, schema: Schema) raises:
        self.inner.init_sink(schema)

    def accept_batch(mut self, var rb: RecordBatch) raises:
        self.inner.accept_batch(rb^)
        self.batches += 1
        if self.batches == 1:
            self.control.cancel()

    def finish(mut self) raises:
        self.inner.finish()


def _run_cancelling(
    mut s: Session, source: String, dest: String, mode: Int
) raises -> Tuple[String, String]:
    """Run the write of `source` into `dest` with a sink that cancels after
    its first batch of 1,000 rows; the refusal's step and reason."""
    var control = RunControl()
    var sink = _CancelAfterFirstBatch(
        SqliteTableSink(dest, String("t"), mode, 0), control.share()
    )
    var outcome = run_plan_into_sink(
        s.engine,
        _scan(source, String("src")),
        sink^,
        LocalOnlyScanFs(),
        control.share(),
        1000,
    )
    assert_true(Bool(outcome.refusal), "the cancelled write was not refused")
    ref refusal = outcome.refusal.value()
    return (refusal.step.copy(), refusal.reason.copy())


def test_write_cancelled_after_first_batch_rolls_back() raises:
    var source = _source(2000, 0, String())
    var s = Session()

    var fresh = mkdtemp() + "/cancelled.db"
    var got = _run_cancelling(s, source, fresh, TABLE_WRITE_CREATE)
    assert_equal(got[0], String("execute"))
    assert_equal(got[1], String(_CANCELLED))
    assert_false(exists(fresh), "a cancelled write left the file it created")

    var existing = mkdtemp() + "/kept.db"
    _existing_table(existing)
    var kept = _run_cancelling(s, source, existing, TABLE_WRITE_APPEND_OR_CREATE)
    assert_equal(kept[0], String("execute"))
    assert_equal(kept[1], String(_CANCELLED))
    assert_equal(_dump(existing, String("t")), String("7/keep"))


def test_a_cancelled_control_refuses_the_write_and_creates_no_file() raises:
    var source = _source(3, 0, String())
    var dest = mkdtemp() + "/pre_cancelled.db"
    var s = Session()
    var control = RunControl()
    control.cancel()
    var message = _message_of(
        s,
        _write_bytes(source, dest, String("t"), DATABASE_WRITE_CREATE),
        control,
    )
    assert_equal(message, String("QUERY_CANCELLED: execute: ") + _CANCELLED)
    assert_true(is_cancelled_error(message))
    assert_equal(s.last_error_code(), String("QUERY_CANCELLED"))
    assert_false(exists(dest), "a cancelled write created its file")


def test_write_messages_quote_no_value() raises:
    var marker = String("MARKER-5f3a9c")
    var source = _source(3, 2, marker)
    var dest = mkdtemp() + "/unique.db"
    var stmts: List[String] = [
        String("CREATE TABLE t (a INTEGER, b TEXT UNIQUE)"),
        String("INSERT INTO t VALUES (9, '") + marker + String("')"),
    ]
    _exec_all(dest, stmts)
    var s = Session()
    var message = _message_of(
        s,
        _write_bytes(source, dest, String("t"), DATABASE_WRITE_APPEND_OR_CREATE),
        RunControl(),
    )
    assert_equal(
        message,
        String("execute: DATABASE_CONSTRAINT_VIOLATED: write sqlite:")
        + dest
        + String(" table=t: row 2 violates a UNIQUE constraint"),
    )
    assert_false(marker in message, "the message quotes a value")
    assert_equal(_dump(dest, String("t")), String("9/") + marker)


def test_slices_arrive_in_order_and_every_row_is_written() raises:
    var source = _source(2000, 0, String())
    var dest = mkdtemp() + "/sliced.db"
    var s = Session()
    var outcome = run_plan_into_sink(
        s.engine,
        _scan(source, String("src")),
        SqliteTableSink(dest, String("t"), TABLE_WRITE_CREATE, 0),
        LocalOnlyScanFs(),
        RunControl(),
        300,
    )
    assert_false(Bool(outcome.refusal), "the write was refused")
    assert_equal(
        outcome.batches[0].column_at(0).as_primitive[DType.int64]().get(0),
        Int64(2000),
    )
    var back = _dump(dest, String("t"))
    var rows = back.split(",")
    assert_equal(len(rows), 2000)
    for i in range(2000):
        assert_equal(String(rows[i]), String(i + 1) + "/v" + String(i + 1))


def main() raises:
    var suite = TestSuite()
    suite.test[test_each_write_mode_answers_the_count_and_leaves_the_rows]()
    suite.test[test_a_write_of_no_rows_creates_the_empty_table]()
    suite.test[test_sqlite_constraint_violation_at_row_n_rolls_back]()
    suite.test[test_write_cancelled_after_first_batch_rolls_back]()
    suite.test[test_a_cancelled_control_refuses_the_write_and_creates_no_file]()
    suite.test[test_write_messages_quote_no_value]()
    suite.test[test_slices_arrive_in_order_and_every_row_is_written]()
    suite^.run()
