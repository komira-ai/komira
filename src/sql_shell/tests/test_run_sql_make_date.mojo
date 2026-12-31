# =============================================================================
# libkomira: make_date, last_day and the six-argument make_timestamp equal DuckDB
# =============================================================================
#
# The table T is the `scalar_fn` corpus's table (src/tests/conformance/
# komira_sql_conformance, tables.sql) as the pinned DuckDB wrote it to Parquet:
# the calendar columns yr, mo, dy, hr, mi (BIGINT), sec (DOUBLE) and dt (DATE)
# hold leap and non-leap Februaries, a 24:00 hour, 60 seconds, seconds finer
# than a microsecond, NULLs, and DuckDB's DATE infinity and -infinity. It is
# registered as `t` on a session of komira_sql_door's `SqlDoor`. The corpus's
# make_date, last_day and make_timestamp cases are staged as `sql/<case>.sql`
# with the answer the pinned DuckDB gives each as `duckdb/<case>.tsv`. Each
# SELECT is bound in this process (`SqlDoor.ask`) and its plan is run by the
# published libkomira (`komira_plan_stream`). The comparison is by value (the
# answers are multisets) and not by column name: the header line of the answer
# is replaced with the batch's own names.
#
# Four things are not here, and are in tests/test_run_sql_codec_refused.mojo,
# which runs them through `run_sql`, because the plan codec refuses their plans
# on decode and libkomira does not run them:
#   * the staged case make_date_null_argument and
#     test_a_null_argument_gives_null_and_never_raises: a NULL literal in
#     arithmetic (PLAN_WIRE_INCOMPARABLE_LITERAL).
#   * the staged case last_day_of_make_date and
#     test_column_arguments_out_of_range_fail_at_execute (its last call,
#     last_day over make_date): a plan nested past the decoder's depth limit
#     (PLAN_WIRE_TOO_DEEP).
#
# What each test proves:
#   * test_cases_equal_duckdb_on_one_worker, ..._on_three_workers: each staged
#     case answers DuckDB's rows in one batch, with no refusal.
#   * test_every_case_is_run: the staged cases are the fourteen named here,
#     each with a SQL text and an answer; make_date_null_argument and
#     last_day_of_make_date are run by tests/test_run_sql_codec_refused.mojo.
#   * test_the_comparison_is_not_vacuous: an answer with a changed date, a
#     missing row and an added row is reported as a mismatch; the answer itself
#     is not.
#   * test_constant_arguments_out_of_range_are_refused_at_bind_with_duckdbs_text:
#     a call whose arguments are all constants and invalid is refused at bind
#     (by the SQL binder of this process) with DuckDB's message, word for word.
#   * test_a_column_call_in_a_where_is_refused_by_the_filter_by_name: a call
#     over columns in a WHERE is refused by libkomira at its execute step,
#     naming the CASE node the filter cannot scope.
#   * test_make_date_stored_day_numbers_at_the_edges: the day numbers stored
#     for dates DuckDB prints with a BC suffix, year 0 and the ends of the
#     date range equal DuckDB's, for constants and for a column.
#   * test_make_date_in_a_year_without_the_leap_day_fails_at_execute: February 29
#     of year -1 through a column is refused by libkomira at its execute step.
#   * test_make_timestamp_before_year_one_stores_duckdbs_microseconds: the
#     stored microseconds of a timestamp in year -1 equal DuckDB's.
#   * test_last_day_of_an_infinite_timestamp_is_null: last_day of a timestamp
#     stored as the largest or the smallest microsecond count is NULL.

from std.os import listdir
from std.testing import TestSuite, assert_equal, assert_true

from arrow.schema import RecordBatch
from komira_plan_harness import (
    CanonPolicy,
    compare_canon,
    duckdb_tsv_canon,
    parse_duckdb_tsv,
    render_batch,
)
from komira_so_door import REFUSED_AT_EXECUTE
from komira_sql_door import STEP_BIND, SqlDoor, only_batch
from runtime_paths import data_path, read_data

comptime _STAGED_CASES = 14
comptime _RUN_ELSEWHERE_NULL = "make_date_null_argument"
"""A staged case tests/test_run_sql_codec_refused.mojo runs: libkomira refuses
its NULL literal in arithmetic on decode."""
comptime _RUN_ELSEWHERE_DEEP = "last_day_of_make_date"
"""A staged case tests/test_run_sql_codec_refused.mojo runs: libkomira refuses
its plan on decode, nested deeper than the decoder allows."""


def _context(workers: Int) raises -> SqlDoor:
    var door = SqlDoor.open(workers=workers)
    door.register_parquet("t", data_path("scalar_fn_t.parquet"))
    return door^


def _case_names() raises -> List[String]:
    """The cases staged as `sql/<case>.sql`, sorted."""
    var out = List[String]()
    for entry in listdir(data_path("sql")):
        var f = String(entry)
        if f.endswith(".sql"):
            out.append(String(f[byte = 0 : f.byte_length() - 4]))
    # insertion sort: the listing order is the file system's
    for i in range(1, len(out)):
        var j = i
        while j > 0 and out[j - 1] > out[j]:
            var tmp = out[j - 1]
            out[j - 1] = out[j]
            out[j] = tmp
            j -= 1
    return out^


def _query(name: String) raises -> String:
    """The case's SELECT: its file without the comment lines."""
    var text = read_data("sql/" + name + ".sql")
    var out = String("")
    for line in text.split("\n"):
        var l = String(line)
        if l.startswith("--") or l == "":
            continue
        out += l + " "
    return out^


def _compare(batch: RecordBatch, tsv: String) raises -> String:
    """"" when `batch` equals the DuckDB answer `tsv` by value (rows as a
    multiset, column names not compared), else the report."""
    var actual = render_batch(batch, CanonPolicy.unordered())
    var header = String("")
    for c in range(batch.num_columns()):
        if c > 0:
            header += "\t"
        header += batch.schema.field_name(c)
    var body_at = tsv.find("\n").or_else(-1)
    if body_at < 0:
        return String("an answer without a header line")
    try:
        var expected = duckdb_tsv_canon(
            parse_duckdb_tsv(
                header + String(tsv[byte = body_at : tsv.byte_length()])
            ),
            actual,
        )
        var report = compare_canon(expected, actual)
        if not report.ok():
            return String(report)
        return String("")
    except e:
        return String(e)


def _run_cases(workers: Int) raises:
    var door = _context(workers)
    var names = _case_names()
    var problems = String("")
    for i in range(len(names)):
        ref name = names[i]
        if name == _RUN_ELSEWHERE_NULL or name == _RUN_ELSEWHERE_DEEP:
            continue
        var out = door.ask(_query(name))
        if out.refused():
            problems += (
                "\n  " + name + ": refused at " + out.step + ": " + out.reason
            )
            continue
        if out.table.value().num_chunks() != 1:
            problems += (
                "\n  " + name + ": " + String(out.table.value().num_chunks())
                + " batches"
            )
            continue
        var batch = out^.only_batch()
        var diff = _compare(batch, read_data("duckdb/" + name + ".tsv"))
        if diff != "":
            problems += "\n  " + name + " on " + String(workers) + " workers: " + diff
    assert_equal(problems, String(""))


def test_cases_equal_duckdb_on_one_worker() raises:
    _run_cases(1)


def test_cases_equal_duckdb_on_three_workers() raises:
    _run_cases(3)


def test_every_case_is_run() raises:
    var names = _case_names()
    assert_equal(len(names), _STAGED_CASES)
    var expected = List[String]()
    expected.append("last_day_date_column")
    expected.append("last_day_literals")
    expected.append("last_day_of_make_date")
    expected.append("last_day_timestamp_columns")
    expected.append("make_date_columns")
    expected.append("make_date_from_k")
    expected.append("make_date_in_where")
    expected.append("make_date_integer_columns")
    expected.append("make_date_literals")
    expected.append("make_date_null_argument")
    expected.append("make_timestamp_columns")
    expected.append("make_timestamp_epoch_micros")
    expected.append("make_timestamp_integer_seconds")
    expected.append("make_timestamp_literals")
    for i in range(len(expected)):
        assert_equal(names[i], expected[i])
    for i in range(len(names)):
        assert_true(
            "make_date" in _query(names[i])
            or "last_day" in _query(names[i])
            or "make_timestamp" in _query(names[i]),
            names[i] + " calls none of the three functions",
        )
        assert_true(
            read_data("duckdb/" + names[i] + ".tsv").byte_length() > 0, names[i]
        )


def test_the_comparison_is_not_vacuous() raises:
    var door = _context(1)
    var out = door.ask("SELECT k, dt FROM t WHERE k < 3")
    assert_true(not out.refused())
    assert_equal(out.table.value().num_chunks(), 1)
    var batch = out^.only_batch()
    var answer = "k\tdt\n0\t2024-02-10\n1\t2028-02-29\n2\t2000-02-01\n"
    assert_equal(_compare(batch, answer), String(""))
    assert_true(
        _compare(batch, "k\tdt\n0\t2024-02-10\n1\t2028-02-28\n2\t2000-02-01\n") != "",
        "a changed date",
    )
    assert_true(
        _compare(batch, "k\tdt\n0\t2024-02-10\n1\t2028-02-29\n") != "",
        "a row missing",
    )
    assert_true(
        _compare(batch, answer + "3\t2100-02-15\n") != "", "a row added"
    )


# =============================================================================
# Refusals
# =============================================================================


def _refusal(mut door: SqlDoor, sql: String, step: String) raises -> String:
    """The reason the SQL binder of this process refuses `sql` at `step`;
    fails when it is answered or refused at another step."""
    var out = door.ask(sql)
    assert_true(out.refused(), sql + " was not refused")
    assert_equal(out.step, step, sql)
    assert_true(not out.table, sql)
    return out.reason


def _bind_refusal(mut door: SqlDoor, call: String, text: String) raises:
    assert_equal(
        _refusal(door, "SELECT " + call + " FROM t", String(STEP_BIND)), text, call
    )


# Each text is what the pinned DuckDB (v1.5.6) answers for the same call.
def test_constant_arguments_out_of_range_are_refused_at_bind_with_duckdbs_text() raises:
    var door = _context(1)
    var date_range = "Conversion Error: Date out of range: "
    var int32 = (
        "Invalid Input Error: Type INT64 with value "
        "9223372036854775807 can't be cast because the value is out of range"
        " for the destination type INT32"
    )
    var time_range = "Conversion Error: Time out of range: "
    _bind_refusal(door, "make_date(2023, 2, 29)", date_range + "2023-2-29")
    _bind_refusal(door, "make_date(2024, 13, 1)", date_range + "2024-13-1")
    _bind_refusal(door, "make_date(2024, 4, 31)", date_range + "2024-4-31")
    _bind_refusal(door, "make_date(2024, 1, 0)", date_range + "2024-1-0")
    _bind_refusal(door, "make_date(2100, 2, 29)", date_range + "2100-2-29")
    _bind_refusal(door, "make_date(9223372036854775807, 1, 1)", int32)
    # DuckDB names the last argument that does not fit INT32.
    _bind_refusal(
        door,
        "make_date(1, 9223372036854775806, 9223372036854775805)",
        "Invalid Input Error: Type INT64 with value 9223372036854775805 can't"
        " be cast because the value is out of range for the destination type"
        " INT32",
    )
    _bind_refusal(door, "make_date(5881580, 7, 11)", date_range + "5881580-7-11")
    _bind_refusal(door, "make_date(-5877641, 6, 24)", date_range + "-5877641-6-24")
    _bind_refusal(
        door, "make_timestamp(2024, 2, 29, 25, 0, 0)", time_range + "25:0:0.0"
    )
    _bind_refusal(
        door, "make_timestamp(2024, 2, 29, 24, 1, 0)", time_range + "24:1:0.0"
    )
    _bind_refusal(
        door, "make_timestamp(2024, 1, 1, 0, 0, 61.5)", time_range + "0:0:62.-500000"
    )
    _bind_refusal(
        door, "make_timestamp(2024, 1, 1, 0, 0, -0.5)", time_range + "0:0:0.-500000"
    )
    # The date is checked before the time.
    _bind_refusal(
        door, "make_timestamp(2024, 13, 1, 25, 1, 0)", date_range + "2024-13-1"
    )
    _bind_refusal(
        door,
        "make_timestamp(294247, 1, 11, 0, 0, 0)",
        "Conversion Error: Date and time not in timestamp range",
    )
    _bind_refusal(door, "make_timestamp(2024, 1, 1, 9223372036854775807, 1, 0)", int32)


def _execute_reason(mut door: SqlDoor, sql: String) raises -> String:
    """The message of libkomira's refusal of `sql` at its execute step; fails
    when the plan is run or refused at another step."""
    var r = door.refusal(door.bind(sql))
    assert_equal(r.step, REFUSED_AT_EXECUTE, sql)
    return r.message


def test_a_column_call_in_a_where_is_refused_by_the_filter_by_name() raises:
    # A call over columns is a CASE tree, and a filter refuses a predicate
    # holding a CASE (batch_eval/predicate_null_scope.mojo): the query is
    # refused by name, never answered with rows dropped. A call of constants
    # is a literal and filters (the corpus case make_date_in_where).
    var door = _context(1)
    var reason = _execute_reason(
        door,
        "SELECT k FROM t WHERE make_date(yr, mo, dy) >= DATE '2015-01-01'",
    )
    assert_true("`EXPR_WHEN` has no arm" in reason, reason)


# =============================================================================
# Stored values the corpus cannot hold
# =============================================================================
#
# DuckDB prints a date before year 1 with a "(BC)" suffix, which the answer
# reader refuses, so the day numbers are held to DuckDB's own
# (make_date(...) - DATE '1970-01-01').


def _single_row(mut door: SqlDoor, sql: String) raises -> RecordBatch:
    var out = door.ask(sql)
    if out.refused():
        assert_true(
            False,
            sql + " refused at " + out.step + ": " + out.reason,
        )
    assert_equal(out.table.value().num_chunks(), 1, sql)
    var batch = only_batch(out.table.take())
    assert_equal(batch.num_rows(), 1, sql)
    return batch^


def _day(batch: RecordBatch, col: Int) raises -> Int:
    assert_true(not batch.column_at(col).is_null_at(0), "NULL in column " + String(col))
    return Int(batch.column_at(col).as_primitive[DType.int32]().get(0))


def test_make_date_stored_day_numbers_at_the_edges() raises:
    var door = _context(1)
    var b = _single_row(
        door,
        "SELECT make_date(0, 1, 1), make_date(-1, 3, 1), make_date(-4, 2, 29),"
        " make_date(-5877641, 6, 25), make_date(5881580, 7, 10) FROM t WHERE k = 0",
    )
    assert_equal(_day(b, 0), -719528)
    assert_equal(_day(b, 1), -719834)
    assert_equal(_day(b, 2), -720930)
    assert_equal(_day(b, 3), -2147483646)
    assert_equal(_day(b, 4), 2147483646)
    # the same through columns: row k0 is year 0, which has a February 29
    var c = _single_row(
        door, "SELECT make_date(yr - 2024, mo, dy) FROM t WHERE k = 0"
    )
    assert_equal(_day(c, 0), -719469)


def test_make_date_in_a_year_without_the_leap_day_fails_at_execute() raises:
    var door = _context(1)
    var reason = _execute_reason(
        door, "SELECT make_date(yr * 0 - 1, mo, dy) FROM t WHERE k = 0"
    )
    assert_true("make_date: Date out of range" in reason, reason)


def test_make_timestamp_before_year_one_stores_duckdbs_microseconds() raises:
    var door = _context(1)
    var b = _single_row(
        door, "SELECT make_timestamp(-1, 3, 1, 12, 0, 0) FROM t WHERE k = 0"
    )
    # DuckDB: epoch_us(make_timestamp(-1, 3, 1, 12, 0, 0))
    assert_equal(
        Int(b.column_at(0).as_primitive[DType.int64]().get(0)),
        -62193614400000000,
    )


def test_last_day_of_an_infinite_timestamp_is_null() raises:
    # DuckDB answers NULL for last_day(TIMESTAMP 'infinity') and for
    # last_day(TIMESTAMP '-infinity'), the timestamps stored as the largest and
    # the smallest nonnegated microsecond count. The one-argument make_timestamp
    # labels a microsecond count, so these are those two timestamps.
    var door = _context(1)
    var b = _single_row(
        door,
        "SELECT last_day(make_timestamp(9223372036854775807)),"
        " last_day(make_timestamp(-9223372036854775807)) FROM t WHERE k = 0",
    )
    assert_true(b.column_at(0).is_null_at(0), "infinity")
    assert_true(b.column_at(1).is_null_at(0), "-infinity")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
