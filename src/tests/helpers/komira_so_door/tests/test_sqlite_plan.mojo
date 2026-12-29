# komira_plan_stream over a scan of a SQLite file: what libkomira answers for a
# plan whose scan is a `komira.sqlite.table` binding.
#
# Each plan is built the way the SDK builds one: a binding over a database
# file made in this run's scratch directory (`SqliteDatabase`, no committed
# fixture), a scan of it, serialized as a `WirePlanEnvelope` and run on a fresh
# session of the library. A refusal is status -3, and its message is
# komira_last_error's.
#
# What each test proves:
#   * test_the_probe_answers_no_rows_with_the_tables_columns: a LIMIT 0 over a
#     scan whose binding has no columns answers no rows and the table's two
#     columns, `a` INT64 and `b` STRING, in the table's order (the SDK's
#     zero-row probe). Catches an engine that does not learn the columns at
#     bind and answers a relation with none.
#   * test_a_scan_with_the_learned_columns_answers_every_row: the same scan
#     with the learned schema answers the table's three rows, every value.
#   * test_a_limit_over_the_scan_stops_at_its_rows: a LIMIT 2 answers the
#     first two rows.
#   * test_a_projection_answers_only_the_projected_column: a scan projected to
#     `b` answers one column and three rows.
#   * test_a_missing_table_is_refused_at_bind: the probe of a table that is not
#     in the file is refused as `bind: DATABASE_TABLE_NOT_FOUND: read
#     sqlite:<path> table=<t>`, word for word, the session's last error with
#     step bind and code `DATABASE_TABLE_NOT_FOUND`.
#   * test_a_value_that_fits_no_column_type_is_refused_at_execute: a text value
#     in an INTEGER column is refused as `execute: DATABASE_VALUE_TYPE_MISMATCH:
#     ...`, word for word, with step execute, and the probe of the
#     same table (which reads no row) answers.
#   * test_a_dropped_column_is_refused_at_execute: a plan whose binding learned
#     two columns, run after the table lost one, is refused as `execute:
#     DATABASE_SCHEMA_CHANGED: ...`, word for word.
#
# Each check runs on the published libkomira. test_a_wrong_library_fails_every_check
# runs all of them on the wrong-row stand-in (checks.mojo), once answering
# every call and once refusing every call, and each has to fail both times.
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Schema
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_source_sqlite.sqlite_scan_binding import sqlite_table_binding
from db_sqlite import SqliteDatabase
from komira_so_door import LIBKOMIRA, Check, SoDoor, SoRefusal, open_door, require_each_fails
from plan_ir.logical_plan import LogicalPlan
from plan_wire import plan_to_bytes
from scan_source.source_variant import SourceVariant

# The steps of komira.h (src/so/abi/komira.tsv).
comptime KOMIRA_STEP_BIND = 2
comptime KOMIRA_STEP_EXECUTE = 5
comptime RT = BlockingRuntime[NoopSink]


def _exec_all(path: String, stmts: List[String]) raises:
    """Run each statement on a fresh read-write connection, then close it."""
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var db = SqliteDatabase(path)
    for i in range(len(stmts)):
        _ = db.execute[RT](reactor, stmts[i], List[DbValue]())


def _shop(name: String) raises -> String:
    """A database file `name` in the scratch directory holding the table `t`
    (a INTEGER, b TEXT) with the rows (1, 'x'), (2, 'y'), (3, 'z') and the
    table `bad` (c INTEGER) holding the text 'hello'."""
    var path = mkdtemp() + "/" + name
    var stmts: List[String] = [
        String("CREATE TABLE t (a INTEGER, b TEXT)"),
        String("INSERT INTO t VALUES (1, 'x')"),
        String("INSERT INTO t VALUES (2, 'y')"),
        String("INSERT INTO t VALUES (3, 'z')"),
        String("CREATE TABLE bad (c INTEGER)"),
        String("INSERT INTO bad VALUES ('hello')"),
    ]
    _exec_all(path, stmts)
    return path


def _scan(
    path: String,
    table: String,
    var schema: Schema,
    var projection: Optional[List[String]] = None,
) raises -> LogicalPlan:
    var binding = sqlite_table_binding(path, table, schema.copy())
    return LogicalPlan.scan_from_source(
        SourceVariant.from_binding(binding^), schema^, projection^
    )


def _probe_bytes(path: String, table: String) raises -> List[UInt8]:
    """The SDK's zero-row probe: LIMIT 0 over a scan with no columns."""
    return plan_to_bytes(
        LogicalPlan.limit(0, _scan(path, table, Schema()))
    )


def _refusal(mut door: SoDoor, bytes: List[UInt8]) raises -> SoRefusal:
    """How the library refuses `bytes`; raises when it answers."""
    var refusal = door.refusal(bytes)
    assert_equal(refusal.status, -3)
    return refusal^


def _assert_t_columns(schema: Schema) raises:
    assert_equal(schema.num_columns(), 2)
    assert_equal(schema.field_name(0), String("a"))
    assert_equal(schema.field_name(1), String("b"))


def _check_the_probe_answers_no_rows_with_the_tables_columns(library: Int) raises:
    var path = _shop("probe.db")
    var door = open_door(library)
    var result = door.run(_probe_bytes(path, String("t")))
    _assert_t_columns(result.schema())
    assert_true(result.schema().field_arrow_type(0) == ArrowType.INT64, "a is INT64")
    assert_true(result.schema().field_arrow_type(1) == ArrowType.STRING, "b is STRING")
    assert_equal(result.num_rows(), 0)


def _check_a_scan_with_the_learned_columns_answers_every_row(library: Int) raises:
    var path = _shop("full.db")
    var door = open_door(library)
    var learned = door.run(_probe_bytes(path, String("t"))).schema().copy()
    var result = door.run(plan_to_bytes(_scan(path, String("t"), learned^)))
    _assert_t_columns(result.schema())
    assert_equal(result.num_rows(), 3)
    ref batch = result.chunk(0)
    var a = batch.column_at(0).as_primitive[DType.int64]()
    var b = batch.column_at(1).as_string()
    assert_equal(a.get(0), Int64(1))
    assert_equal(a.get(2), Int64(3))
    assert_equal(b.get(0), String("x"))
    assert_equal(b.get(1), String("y"))
    assert_equal(b.get(2), String("z"))


def _check_a_limit_over_the_scan_stops_at_its_rows(library: Int) raises:
    var path = _shop("limit.db")
    var door = open_door(library)
    var learned = door.run(_probe_bytes(path, String("t"))).schema().copy()
    var result = door.run(
        plan_to_bytes(
            LogicalPlan.limit(2, _scan(path, String("t"), learned^))
        ),
    )
    assert_equal(result.num_rows(), 2)
    var a = result.chunk(0).column_at(0).as_primitive[DType.int64]()
    assert_equal(a.get(0), Int64(1))
    assert_equal(a.get(1), Int64(2))


def _check_a_projection_answers_only_the_projected_column(library: Int) raises:
    var path = _shop("project.db")
    var door = open_door(library)
    var learned = door.run(_probe_bytes(path, String("t"))).schema().copy()
    var projection = List[String]()
    projection.append(String("b"))
    var result = door.run(
        plan_to_bytes(
            _scan(path, String("t"), learned^, Optional(projection^))
        ),
    )
    assert_equal(result.schema().num_columns(), 1)
    assert_equal(result.schema().field_name(0), String("b"))
    assert_equal(result.num_rows(), 3)
    var b = result.chunk(0).column_at(0).as_string()
    assert_equal(b.get(0), String("x"))
    assert_equal(b.get(2), String("z"))


def _check_a_missing_table_is_refused_at_bind(library: Int) raises:
    var path = _shop("missing.db")
    var door = open_door(library)
    var want = (
        String("bind: DATABASE_TABLE_NOT_FOUND: read sqlite:")
        + path
        + String(" table=nope")
    )
    var refusal = _refusal(door, _probe_bytes(path, String("nope")))
    assert_equal(refusal.message, want)
    assert_equal(refusal.step, KOMIRA_STEP_BIND)
    assert_equal(refusal.code, String("DATABASE_TABLE_NOT_FOUND"))


def _check_a_value_that_fits_no_column_type_is_refused_at_execute(library: Int) raises:
    var path = _shop("mismatch.db")
    var door = open_door(library)
    var probe = door.run(_probe_bytes(path, String("bad")))
    assert_equal(probe.schema().num_columns(), 1)
    assert_equal(probe.num_rows(), 0)
    var learned = probe.schema().copy()
    var want = (
        String("execute: DATABASE_VALUE_TYPE_MISMATCH: read sqlite:")
        + path
        + String(" table=bad column=c: declared as 'INTEGER' (BIGINT), found")
        + String(" a value of storage class text")
    )
    var refusal = _refusal(door, plan_to_bytes(_scan(path, String("bad"), learned^)))
    assert_equal(refusal.message, want)
    assert_equal(refusal.step, KOMIRA_STEP_EXECUTE)
    assert_equal(refusal.code, String("DATABASE_VALUE_TYPE_MISMATCH"))


def _check_a_dropped_column_is_refused_at_execute(library: Int) raises:
    var path = _shop("dropped.db")
    var door = open_door(library)
    var learned = door.run(_probe_bytes(path, String("t"))).schema().copy()
    var bytes = plan_to_bytes(_scan(path, String("t"), learned^))
    var stmts: List[String] = [String("ALTER TABLE t DROP COLUMN b")]
    _exec_all(path, stmts)
    var want = (
        String("execute: DATABASE_SCHEMA_CHANGED: read sqlite:")
        + path
        + String(" table=t column=b: the column is no longer there")
    )
    var refusal = _refusal(door, bytes)
    assert_equal(refusal.message, want)
    assert_equal(refusal.step, KOMIRA_STEP_EXECUTE)


def test_the_probe_answers_no_rows_with_the_tables_columns() raises:
    _check_the_probe_answers_no_rows_with_the_tables_columns(LIBKOMIRA)


def test_a_scan_with_the_learned_columns_answers_every_row() raises:
    _check_a_scan_with_the_learned_columns_answers_every_row(LIBKOMIRA)


def test_a_limit_over_the_scan_stops_at_its_rows() raises:
    _check_a_limit_over_the_scan_stops_at_its_rows(LIBKOMIRA)


def test_a_projection_answers_only_the_projected_column() raises:
    _check_a_projection_answers_only_the_projected_column(LIBKOMIRA)


def test_a_missing_table_is_refused_at_bind() raises:
    _check_a_missing_table_is_refused_at_bind(LIBKOMIRA)


def test_a_value_that_fits_no_column_type_is_refused_at_execute() raises:
    _check_a_value_that_fits_no_column_type_is_refused_at_execute(LIBKOMIRA)


def test_a_dropped_column_is_refused_at_execute() raises:
    _check_a_dropped_column_is_refused_at_execute(LIBKOMIRA)


def test_a_wrong_library_fails_every_check() raises:
    var names = List[String]()
    var checks = List[Check]()
    names.append("the_probe_answers_no_rows_with_the_tables_columns")
    checks.append(_check_the_probe_answers_no_rows_with_the_tables_columns)
    names.append("a_scan_with_the_learned_columns_answers_every_row")
    checks.append(_check_a_scan_with_the_learned_columns_answers_every_row)
    names.append("a_limit_over_the_scan_stops_at_its_rows")
    checks.append(_check_a_limit_over_the_scan_stops_at_its_rows)
    names.append("a_projection_answers_only_the_projected_column")
    checks.append(_check_a_projection_answers_only_the_projected_column)
    names.append("a_missing_table_is_refused_at_bind")
    checks.append(_check_a_missing_table_is_refused_at_bind)
    names.append("a_value_that_fits_no_column_type_is_refused_at_execute")
    checks.append(_check_a_value_that_fits_no_column_type_is_refused_at_execute)
    names.append("a_dropped_column_is_refused_at_execute")
    checks.append(_check_a_dropped_column_is_refused_at_execute)
    require_each_fails(names, checks)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
