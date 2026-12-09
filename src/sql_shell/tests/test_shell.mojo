# =============================================================================
# SqlShell against libkomira, held to the engine's own run_sql
# =============================================================================
#
# Covers `SqlShell` over libkomira itself (found by name on the loader's
# search path, which the build gives the test): each statement runs through
# the shell (bind and encode here, then the plan door) and through
# `sdk_exec.engine_sql.run_sql` in this process on a context with the same
# tables, and the two must give the same answer (its canonical text,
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
#     no file raises the engine's registration text, naming the path, and
#     registers nothing.
from std.os import remove
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.table import Table
from komira_plan_harness import CanonPolicy, render_batch, render_table
from runtime_paths import test_tmpdir
from sdk_exec.engine_catalog import register_parquet
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import SqlOutcome
from sdk_exec.engine_sql import run_sql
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


def _old_text(outcome: SqlOutcome) -> String:
    """run_sql's refusal as libkomira's SQL call writes it."""
    ref r = outcome.refusal.value()
    var reason = r.reason
    if r.position:
        reason += " at " + String(r.position.value())
    return r.step + ": " + reason


def _old(mut ctx: EngineContext, sql: String) raises -> String:
    """run_sql's answer as canonical text, or its refusal text."""
    var out = run_sql(ctx, sql)
    if out.refusal:
        return "refused " + _old_text(out)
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
    """The engine's context and a shell, with the same tables."""

    var ctx: EngineContext
    var shell: SqlShell

    def __init__(out self) raises:
        self.ctx = EngineContext(EngineOptions(worker_count=_WORKERS))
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
    """Table `<stem>` registered on both: a Parquet file the engine wrote from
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
        "SELECT g, median(v) FROM refused GROUP BY g",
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


def main() raises:
    var suite = TestSuite()
    suite.test[test_queries_answer_what_run_sql_answers]()
    suite.test[test_a_copy_writes_what_run_sql_writes]()
    suite.test[test_refusals_are_run_sqls_text]()
    suite.test[test_a_removed_file_is_refused_and_the_shell_runs_on]()
    suite.test[test_a_missing_file_is_not_registered]()
    suite^.run()
