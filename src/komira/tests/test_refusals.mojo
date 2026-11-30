"""komira's refusals against libkomira itself, each with its stage, code, step
and status.

What it holds:
- a SQL syntax error is PARSE (code SQL_SYNTAX_ERROR, step parse, status -3),
  its message naming the line and column;
- an unknown table is BIND;
- a missing file, a glob that matches nothing, a scheme the library does not
  read (STORAGE_URL_REFUSED) and a remote file with no credential
  (CREDENTIALS_NOT_FOUND) are refused when bound, at BIND, and leave the
  session's tables as they were;
- a query over a file removed after it was bound fails at lowering, which is
  PHYSICAL_PLAN, naming the file, and a query over its memory
  budget is RUNTIME (MEMORY_BUDGET_EXCEEDED, step execute);
- an option below 1 and a NUL byte in the SQL text or a table name are
  ARGUMENT_INVALID at SETUP, refused before the library is called, so they
  have no status.
"""

from std.os import getenv, makedirs, remove
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira import Files, Session, files
from komira_error import KomiraError, Stage


def _scratch(name: String) raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    var dir = d + "/" + name
    makedirs(dir, exist_ok=True)
    return dir


def _sql_refusal(mut session: Session, query: String) -> KomiraError:
    try:
        _ = session.sql(query)
    except e:
        return e^
    return KomiraError(Stage.SETUP, "answered: " + query)


def _bind_refusal(mut session: Session, name: String, source: Files) -> KomiraError:
    try:
        session.add_sql_binding(name, source)
    except e:
        return e^
    return KomiraError(Stage.SETUP, "bound: " + name)


def _session_refusal(threads: Optional[Int], memory_limit: Optional[Int]) -> KomiraError:
    try:
        _ = Session(threads=threads, memory_limit=memory_limit)
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "a session was made")


def test_a_syntax_error_is_parse() raises:
    var session = Session()
    var e = _sql_refusal(session, "SELEC 1")
    assert_true(e.stage == Stage.PARSE, String(e))
    assert_equal(e.code.value(), "SQL_SYNTAX_ERROR")
    assert_equal(e.step.value(), "parse")
    assert_equal(e.status.value(), -3)
    assert_true(String(e).startswith("parse: SQL syntax error: "), String(e))
    assert_true(String(e).endswith(" at line 1, column 1"), String(e))


def test_an_unknown_table_is_bind() raises:
    var session = Session()
    var e = _sql_refusal(session, "SELECT * FROM nosuch")
    assert_true(e.stage == Stage.BIND, String(e))
    assert_equal(e.step.value(), "bind")
    assert_equal(e.status.value(), -3)
    assert_true(String(e).startswith("bind: "), String(e))


def test_a_missing_file_is_refused_when_bound() raises:
    var dir = _scratch("missing")
    var session = Session()
    var e = _bind_refusal(session, "trips", files(dir + "/absent.parquet"))
    assert_true(e.stage == Stage.BIND, String(e))
    assert_equal(e.step.value(), "bind")
    assert_equal(e.status.value(), -3)
    assert_true(String(e).find(dir + "/absent.parquet") >= 0, String(e))
    var after = _sql_refusal(session, "SELECT * FROM trips")
    assert_true(after.stage == Stage.BIND, String(after))


def test_a_glob_that_matches_nothing_is_refused() raises:
    var dir = _scratch("nomatch")
    var session = Session()
    var e = _bind_refusal(session, "trips", files(dir + "/*.parquet"))
    assert_true(e.stage == Stage.BIND, String(e))
    assert_equal(e.code.value(), "PARQUET_GLOB_NO_MATCH")
    assert_equal(String(e), "PARQUET_GLOB_NO_MATCH: no file matches '" + dir + "/*.parquet'")


def test_a_scheme_the_library_does_not_read_is_refused() raises:
    var session = Session()
    var e = _bind_refusal(session, "trips", files("http://example.com/trips.parquet"))
    assert_true(e.stage == Stage.BIND, String(e))
    assert_equal(e.code.value(), "STORAGE_URL_REFUSED")
    assert_equal(
        String(e),
        "STORAGE_URL_REFUSED: add_sql_binding name=trips: no store of this library reads 'http://' locations; s3://, gs:// and az:// (abfs://, abfss://) are read",
    )


def test_a_remote_file_with_no_credential_is_refused() raises:
    var session = Session()
    var e = _bind_refusal(session, "trips", files("s3://bucket/trips.parquet"))
    assert_true(e.stage == Stage.BIND, String(e))
    assert_equal(e.code.value(), "CREDENTIALS_NOT_FOUND")
    assert_equal(
        String(e),
        "CREDENTIALS_NOT_FOUND: add_sql_binding name=trips: the source names no credential, or ambient, which this library does not resolve; name a sealed credential",
    )


def test_a_plan_that_cannot_be_lowered_is_physical_plan() raises:
    var dir = _scratch("lower")
    var session = Session()
    _ = session.sql("COPY (SELECT 'Lyon' AS city) TO '" + dir + "/gone.parquet'")
    session.add_sql_binding("t", files(dir + "/gone.parquet"))
    remove(dir + "/gone.parquet")
    var e = _sql_refusal(session, "SELECT * FROM t")
    assert_true(e.stage == Stage.PHYSICAL_PLAN, String(e))
    assert_equal(e.step.value(), "lower")
    assert_true("gone.parquet" in String(e), String(e))


def test_a_query_over_its_budget_is_runtime() raises:
    var session = Session(memory_limit=1)
    var e = _sql_refusal(session, "SELECT n % 7 AS k, count(*) AS c FROM (SELECT 1 AS n UNION ALL SELECT 2) GROUP BY k ORDER BY k")
    assert_true(e.stage == Stage.RUNTIME, String(e))
    assert_equal(e.code.value(), "MEMORY_BUDGET_EXCEEDED")
    assert_equal(e.step.value(), "execute")
    assert_equal(e.status.value(), -3)


def test_an_option_below_one_is_refused() raises:
    var e = _session_refusal(0, None)
    assert_true(e.stage == Stage.SETUP)
    assert_equal(e.code.value(), "ARGUMENT_INVALID")
    assert_equal(String(e), "threads must be at least 1, not 0")
    assert_false(Bool(e.status))
    e = _session_refusal(None, 0)
    assert_equal(String(e), "memory_limit must be at least 1, not 0")


def test_a_nul_byte_is_refused_before_the_call() raises:
    var session = Session()
    var e = _sql_refusal(session, "SELECT 1\0")
    assert_true(e.stage == Stage.SETUP)
    assert_equal(e.code.value(), "ARGUMENT_INVALID")
    assert_equal(String(e), "query holds a NUL byte")
    assert_false(Bool(e.status))
    e = _bind_refusal(session, "t\0x", files("/data/trips.parquet"))
    assert_equal(String(e), "name holds a NUL byte")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
