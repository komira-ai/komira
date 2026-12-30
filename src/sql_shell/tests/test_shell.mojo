# =============================================================================
# SqlShell against libkomira, held to run_sql over its own catalog (sql_run)
# =============================================================================
#
# Covers `SqlShell` over libkomira itself (found by name on the loader's
# search path, which the build gives the test): each statement runs through
# the shell (bind and encode here, then the plan door) and through sql_run's
# `run_sql` in this process (the SQL bound against sql_run's own catalog, with
# the same tables, and the plan run with sdk_exec's run_plan_with), and the two
# must give the same answer (its canonical text,
# komira_plan_harness) or the same refusal text, `<step>: <reason>`, built from
# run_sql's refusal as libkomira's SQL call builds it (` at <place>` after a
# parse refusal's reason).
#
# What each test proves:
#   * test_queries_answer_what_run_sql_answers: a filter with a sort, a
#     grouped aggregate, a self-join and a read_csv relation give run_sql's
#     answer; the plan bytes of a query carry no write target.
#   * test_a_copy_writes_what_run_sql_writes: COPY to a CSV, a JSON and a
#     Parquet file answers run_sql's `Count` row, and each file holds the
#     bytes run_sql's file holds.
#   * test_refusals_are_run_sqls_text: a parse error on line 2, a bind error,
#     CREATE TABLE AS, a COPY to a URL, a CSV COPY with lz4 and a query the
#     engine refuses at `execute` are each refused at run_sql's step with
#     run_sql's text, word for word.
#   * test_a_removed_file_is_refused_and_the_shell_runs_on: a table whose file
#     is removed after it was registered is refused with run_sql's step and
#     text, naming the file, and the same shell then answers a query over
#     another table.
#   * test_a_missing_file_is_not_registered: register_parquet of a path with
#     no file raises sql_run's registration text, naming the path, and
#     registers nothing.
#   * test_a_from_less_select_answers_its_row: SELECT 1 AS n, with no FROM,
#     runs through libkomira and is one row, an INT32 column `n` that is not
#     NULL, holding 1.
#   * test_from_less_literal_columns_keep_their_types: one row of an integer
#     (INT32 42), a decimal (DECIMAL(4, 2) 2.50), a string ("x"), a boolean
#     (true) and a NULL (a CASE with no branch taken: INT64, NULL), each with
#     its value and its type.
#   * test_a_union_all_of_literal_rows: three FROM-less SELECTs joined by
#     UNION ALL are three rows (1, a), (2, b), (3, c) of an INT32 and a STRING
#     column.
#   * test_a_copy_of_a_from_less_select_reads_back: COPY of a UNION ALL of
#     literal rows to a CSV file writes run_sql's bytes, `n,s`, `1,x`, `2,y`;
#     COPY of typed literals (an INTEGER cast, a DECIMAL(4, 2), a string, a
#     boolean) to a Parquet file reads back through the shell with each
#     column's type and value.
#   * test_from_less_refusals_stay_refusals: SELECT * with no FROM (DuckDB's
#     "* expression without FROM clause") and a bare NULL column (a NULL
#     literal with no type) are still refused at `bind` with run_sql's text,
#     each naming its reason.
from std.os import remove
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.record_batch import RecordBatch
from arrow.table import Table
from komira_plan_harness import CanonPolicy, render_batch, render_table
from runtime_paths import test_tmpdir
from sdk_exec.engine_options import EngineOptions
from sql_run.sql_run import SqlEngine, SqlOutcome, register_parquet, run_sql
from sql_shell import SqlShell

comptime _WORKERS = 2


def _write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _scratch(name: String) raises -> String:
    return test_tmpdir() + "/" + name


def _old_text(ctx: SqlEngine, outcome: SqlOutcome) -> String:
    """run_sql's refusal, with the place a parse refusal stopped at."""
    ref r = outcome.refusal.value()
    var reason = r.reason
    if ctx.parse_position:
        reason += " at " + String(ctx.parse_position.value())
    return r.step + ": " + reason


def _old(mut ctx: SqlEngine, sql: String) raises -> String:
    """run_sql's answer as canonical text, or its refusal text."""
    var out = run_sql(ctx, sql)
    if out.refusal:
        return "refused " + _old_text(ctx, out)
    assert_equal(len(out.batches), 1)
    return render_batch(out.batches[0], CanonPolicy.total()).to_text()


def _new(mut shell: SqlShell, sql: String) raises -> String:
    """The shell's answer as canonical text, or its refusal text."""
    var table: Table
    try:
        table = shell.run(sql)
    except e:
        return "refused " + e.message
    return render_table(table, CanonPolicy.total()).to_text()


struct _Pair(Movable):
    """The in-process SQL engine (sql_run) and a shell, with the same tables."""

    var ctx: SqlEngine
    var shell: SqlShell

    def __init__(out self) raises:
        self.ctx = SqlEngine(EngineOptions(worker_count=_WORKERS))
        self.shell = SqlShell(workers=_WORKERS)

    def register(mut self, name: String, path: String) raises:
        register_parquet(self.ctx, name, path)
        self.shell.register_parquet(name, path)

    def same(mut self, sql: String) raises -> String:
        """The answer both give to `sql`; fails naming both when they
        differ."""
        var old = _old(self.ctx, sql)
        var new = _new(self.shell, sql)
        assert_equal(new, old, msg=sql)
        return old^


def _sales(mut pair: _Pair, stem: String) raises -> String:
    """Table `<stem>` registered on both: a Parquet file the in-process engine wrote from
    a CSV of a STRING column `g` and a DOUBLE column `v`. Returns its path."""
    var csv = _scratch(stem + ".csv")
    _write(csv, "g,v\na,1.5\nb,2.25\na,3.0\nc,0.5\n")
    var parquet = _scratch(stem + ".parquet")
    var wrote = run_sql(
        pair.ctx,
        "COPY (SELECT * FROM read_csv('" + csv + "')) TO '" + parquet + "'",
    )
    assert_true(wrote.ok(), "the table was not written")
    pair.register(stem, parquet)
    return parquet^


def test_queries_answer_what_run_sql_answers() raises:
    var pair = _Pair()
    _ = _sales(pair, "sales")
    var answer = pair.same("SELECT g, v FROM sales WHERE v > 1 ORDER BY v DESC")
    assert_true("2.25" in answer, answer)
    _ = pair.same("SELECT g, sum(v) AS total, count(*) AS n FROM sales GROUP BY g ORDER BY g")
    _ = pair.same(
        "SELECT a.g, b.v FROM sales a JOIN sales b ON a.g = b.g ORDER BY a.g, b.v"
    )
    var csv = _scratch("plain.csv")
    _write(csv, "k\n3\n1\n2\n")
    _ = pair.same("SELECT k FROM read_csv('" + csv + "') ORDER BY k")
    assert_false(pair.shell.plan_bytes("SELECT g FROM sales").writes)


def test_a_copy_writes_what_run_sql_writes() raises:
    var pair = _Pair()
    _ = _sales(pair, "copied")
    for ext in ["csv", "json", "parquet"]:
        var old_path = _scratch("old." + String(ext))
        var new_path = _scratch("new." + String(ext))
        var query = String("(SELECT g, v FROM copied ORDER BY v) TO '")
        var old = _old(pair.ctx, "COPY " + query + old_path + "'")
        var new = _new(pair.shell, "COPY " + query + new_path + "'")
        assert_equal(new, old)
        assert_true("4" in old, old)
        assert_true(pair.shell.plan_bytes("COPY " + query + new_path + "'").writes)
        var new_bytes = _read(new_path)
        assert_true(len(new_bytes) > 0, String(ext))
        assert_true(new_bytes == _read(old_path), String(ext) + ": the files differ")


def test_refusals_are_run_sqls_text() raises:
    var pair = _Pair()
    _ = _sales(pair, "refused")
    var lz4 = "COPY refused TO '" + _scratch("out.csv") + "' (COMPRESSION lz4)"
    var statements: List[String] = [
        "SELECT g\nFRM refused",
        "SELECT nope FROM refused",
        "CREATE TABLE u AS SELECT g FROM refused",
        "COPY refused TO 's3://bucket/out.parquet'",
        lz4,
        "SELECT min(g) FROM refused",
    ]
    var steps = ["parse", "bind", "bind", "bind", "bind", "execute"]
    for i in range(len(statements)):
        var sql = String(statements[i])
        var old = _old(pair.ctx, sql)
        assert_true(old.startswith("refused " + String(steps[i]) + ": "), old)
        assert_equal(_new(pair.shell, sql), old, msg=sql)
        var step = String("")
        try:
            _ = pair.shell.run(sql)
        except e:
            step = e.step
        assert_equal(step, String(steps[i]), msg=sql)


def test_a_removed_file_is_refused_and_the_shell_runs_on() raises:
    var pair = _Pair()
    var path = _sales(pair, "gone")
    _ = _sales(pair, "kept")
    remove(path)
    var old = pair.same("SELECT g FROM gone")
    assert_true(old.startswith("refused "), old)
    assert_true("gone.parquet" in old, old)
    var answer = pair.same("SELECT count(*) AS n FROM kept")
    assert_true("4" in answer, answer)


def test_a_missing_file_is_not_registered() raises:
    var pair = _Pair()
    var path = _scratch("absent.parquet")
    var old = String("")
    try:
        register_parquet(pair.ctx, "absent", path)
    except e:
        old = String(e)
    var new = String("")
    try:
        pair.shell.register_parquet("absent", path)
    except e:
        new = String(e)
    assert_true("absent.parquet" in new, new)
    assert_equal(new, old)
    assert_false(pair.shell.catalog.has("absent"), "a missing file was registered")


def _answer(mut pair: _Pair, sql: String) raises -> RecordBatch:
    """The shell's answer to `sql` as one batch, after checking that run_sql
    answers the same."""
    var old = pair.same(sql)
    assert_false(old.startswith("refused "), old)
    return pair.shell.run(sql).to_record_batch()


def test_a_from_less_select_answers_its_row() raises:
    var pair = _Pair()
    var batch = _answer(pair, "SELECT 1 AS n")
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.num_columns(), 1)
    assert_equal(batch.schema.field_name(0), "n")
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.INT32)
    assert_false(batch.schema.field_nullable(0))
    assert_equal(batch.column_at(0).as_primitive[DType.int32]().get(0), Int32(1))


def test_from_less_literal_columns_keep_their_types() raises:
    var pair = _Pair()
    var batch = _answer(
        pair,
        "SELECT 42 AS i, CAST('2.5' AS DECIMAL(4, 2)) AS d, 'x' AS s, true AS b,"
        " CASE WHEN 1 = 0 THEN CAST(7 AS BIGINT) END AS z",
    )
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.num_columns(), 5)
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.INT32)
    assert_equal(batch.column_at(0).as_primitive[DType.int32]().get(0), Int32(42))
    assert_true(batch.schema.field_arrow_type(1) == ArrowType.DECIMAL128)
    assert_equal(batch.schema.field_decimal_precision(1), 4)
    assert_equal(batch.schema.field_decimal_scale(1), 2)
    assert_equal(batch.column_at(1).as_decimal128().get_as_int(0), 250)
    assert_true(batch.schema.field_arrow_type(2) == ArrowType.STRING)
    assert_equal(String(batch.column_as_string(2).get(0)), "x")
    assert_true(batch.schema.field_arrow_type(3) == ArrowType.BOOL)
    assert_true(batch.column_as_boolean(3).get(0))
    assert_true(batch.schema.field_arrow_type(4) == ArrowType.INT64)
    assert_true(batch.schema.field_nullable(4))
    assert_true(batch.column_at(4).is_null_at(0))


def test_a_union_all_of_literal_rows() raises:
    var pair = _Pair()
    var batch = _answer(
        pair,
        "SELECT 1 AS n, 'a' AS s UNION ALL SELECT 2, 'b' UNION ALL SELECT 3, 'c'"
        " ORDER BY n",
    )
    assert_equal(batch.num_rows(), 3)
    assert_equal(batch.schema.field_name(0), "n")
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.INT32)
    assert_equal(batch.schema.field_name(1), "s")
    assert_true(batch.schema.field_arrow_type(1) == ArrowType.STRING)
    var names = ["a", "b", "c"]
    for r in range(3):
        assert_equal(
            batch.column_at(0).as_primitive[DType.int32]().get(r), Int32(r + 1)
        )
        assert_equal(String(batch.column_as_string(1).get(r)), String(names[r]))


def test_a_copy_of_a_from_less_select_reads_back() raises:
    var pair = _Pair()
    var rows = String(
        "(SELECT 1 AS n, 'x' AS s UNION ALL SELECT 2, 'y' ORDER BY n) TO '"
    )
    var old_csv = _scratch("old_literals.csv")
    var new_csv = _scratch("new_literals.csv")
    var old = _old(pair.ctx, "COPY " + rows + old_csv + "'")
    assert_equal(_new(pair.shell, "COPY " + rows + new_csv + "'"), old)
    assert_true(pair.shell.plan_bytes("COPY " + rows + new_csv + "'").writes)
    var written = _read(new_csv)
    assert_true(written == _read(old_csv), "the CSV files differ")
    assert_equal(String(unsafe_from_utf8=Span(written)), "n,s\n1,x\n2,y\n")
    var parquet = _scratch("literals.parquet")
    _ = _new(
        pair.shell,
        "COPY (SELECT CAST(42 AS INTEGER) AS i, CAST('2.5' AS DECIMAL(4, 2))"
        " AS d, 'x' AS s, true AS b) TO '" + parquet + "'",
    )
    var back = _answer(
        pair, "SELECT i, d, s, b FROM read_parquet('" + parquet + "')"
    )
    assert_equal(back.num_rows(), 1)
    assert_true(back.schema.field_arrow_type(0) == ArrowType.INT32)
    assert_equal(back.column_at(0).as_primitive[DType.int32]().get(0), Int32(42))
    assert_true(back.schema.field_arrow_type(1) == ArrowType.DECIMAL128)
    assert_equal(back.schema.field_decimal_precision(1), 4)
    assert_equal(back.schema.field_decimal_scale(1), 2)
    assert_equal(back.column_at(1).as_decimal128().get_as_int(0), 250)
    assert_true(back.schema.field_arrow_type(2) == ArrowType.STRING)
    assert_equal(String(back.column_as_string(2).get(0)), "x")
    assert_true(back.schema.field_arrow_type(3) == ArrowType.BOOL)
    assert_true(back.column_as_boolean(3).get(0))


def test_from_less_refusals_stay_refusals() raises:
    var pair = _Pair()
    var star = pair.same("SELECT *")
    assert_equal(
        star,
        "refused bind: SQL bind error: * expression without FROM clause (a"
        " FROM-less SELECT has no columns to expand)",
    )
    var null = pair.same("SELECT NULL AS z")
    assert_true(
        null.startswith("refused bind: SQL not supported: a NULL literal "),
        null,
    )


def main() raises:
    var suite = TestSuite()
    suite.test[test_queries_answer_what_run_sql_answers]()
    suite.test[test_a_copy_writes_what_run_sql_writes]()
    suite.test[test_refusals_are_run_sqls_text]()
    suite.test[test_a_removed_file_is_refused_and_the_shell_runs_on]()
    suite.test[test_a_missing_file_is_not_registered]()
    suite.test[test_a_from_less_select_answers_its_row]()
    suite.test[test_from_less_literal_columns_keep_their_types]()
    suite.test[test_a_union_all_of_literal_rows]()
    suite.test[test_a_copy_of_a_from_less_select_reads_back]()
    suite.test[test_from_less_refusals_stay_refusals]()
    suite^.run()
