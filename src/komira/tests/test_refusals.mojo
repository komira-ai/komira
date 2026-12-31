"""komira's refusals against libkomira itself, each with its stage, code, step
and status, reached through a frame or a plan the test builds.

What it holds:
- plan bytes that do not decode are PARSE (a `PLAN_WIRE_` code, status -3);
- a column that is not there is BIND (COLUMN_NOT_FOUND), refused before the
  plan is sent, so it has no status;
- a missing file and a glob that matches nothing are refused when the frame
  reads its source, at BIND, and so is a scheme the library does not read
  (STORAGE_URL_REFUSED), through a CSV frame and through the Parquet source
  call;
- a plan over a file removed after the plan was built fails at lowering,
  which is PHYSICAL_PLAN, naming the file, and a plan over its engine's memory
  budget is RUNTIME (MEMORY_BUDGET_EXCEEDED, step execute);
- an option below 1 and a NUL byte in a frame's or a sink's path are
  ARGUMENT_INVALID at SETUP, refused before the library is called, so they
  have no status.
"""

from std.os import getenv, makedirs, remove
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira import LazyFrame, col, scan_csv, scan_parquet
from komira._lib import parquet_source, run_plan
from komira._run import _plan_bytes, run_frame
from komira._session import Session
from komira_error import KomiraError, Stage


def _scratch(name: String) raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    var dir = d + "/" + name
    makedirs(dir, exist_ok=True)
    return dir


def _csv(dir: String, name: String, text: String) raises -> String:
    var path = dir + "/" + name + ".csv"
    with open(path, "w") as f:
        f.write(text)
    return path


def _collect_refusal(frame: LazyFrame) -> KomiraError:
    try:
        _ = frame.collect()
    except e:
        return e^
    return KomiraError(Stage.SETUP, "collected")


def _plan_refusal(session: Session, plan: List[UInt8]) -> KomiraError:
    try:
        _ = run_plan(session._lib, session._ctx, plan)
    except e:
        return e^
    return KomiraError(Stage.SETUP, "answered")


def _source_refusal(session: Session, path: String) -> KomiraError:
    try:
        _ = parquet_source(session._lib, session._ctx, path)
    except e:
        return e^
    return KomiraError(Stage.SETUP, "read: " + path)


def _run_refusal(session: Session, frame: LazyFrame) -> KomiraError:
    try:
        _ = run_frame(session._lib, session._ctx, frame._query.scan.value(), frame._query.verbs)
    except e:
        return e^
    return KomiraError(Stage.SETUP, "answered")


def _session_refusal(threads: Optional[Int], memory_limit: Optional[Int]) -> KomiraError:
    try:
        _ = Session(threads=threads, memory_limit=memory_limit)
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "a session was made")


def test_plan_bytes_that_do_not_decode_are_parse() raises:
    var session = Session()
    var e = _plan_refusal(session, [UInt8(0xFF), UInt8(0xFF), UInt8(0xFF)])
    assert_true(e.stage == Stage.PARSE, String(e))
    assert_true(e.code.value().startswith("PLAN_WIRE_"), String(e))
    assert_equal(e.status.value(), -3)


def test_a_column_that_is_not_there_is_bind() raises:
    var dir = _scratch("column")
    var e = _collect_refusal(scan_csv(_csv(dir, "t", "city\nLyon\n")).select("nosuch"))
    assert_true(e.stage == Stage.BIND, String(e))
    assert_equal(e.code.value(), "COLUMN_NOT_FOUND")
    assert_equal(String(e), 'column "nosuch" not found; the columns are: city')
    assert_false(Bool(e.status))


def test_a_missing_file_is_refused_at_bind() raises:
    var dir = _scratch("missing")
    var e = _collect_refusal(scan_parquet(dir + "/absent.parquet"))
    assert_true(e.stage == Stage.BIND, String(e))
    assert_equal(e.step.value(), "bind")
    assert_equal(e.status.value(), -3)
    assert_true(String(e).find(dir + "/absent.parquet").or_else(-1) >= 0, String(e))


def test_a_glob_that_matches_nothing_is_refused() raises:
    var dir = _scratch("nomatch")
    var e = _collect_refusal(scan_parquet(dir + "/*.parquet"))
    assert_true(e.stage == Stage.BIND, String(e))
    assert_equal(e.code.value(), "PARQUET_GLOB_NO_MATCH")
    assert_equal(String(e), "PARQUET_GLOB_NO_MATCH: no file matches '" + dir + "/*.parquet'")


def test_a_scheme_the_library_does_not_read_is_refused() raises:
    var e = _collect_refusal(scan_csv("http://example.com/trips.csv"))
    assert_true(e.stage == Stage.BIND, String(e))
    assert_equal(e.code.value(), "STORAGE_URL_REFUSED")
    assert_true(String(e).find("'http://'").or_else(-1) >= 0, String(e))
    var session = Session()
    e = _source_refusal(session, "http://example.com/trips.parquet")
    assert_true(e.stage == Stage.BIND, String(e))
    assert_equal(e.code.value(), "STORAGE_URL_REFUSED")
    assert_true(String(e).find("'http://'").or_else(-1) >= 0, String(e))


def test_a_plan_that_cannot_be_lowered_is_physical_plan() raises:
    var dir = _scratch("lower")
    var path = dir + "/gone.parquet"
    scan_csv(_csv(dir, "gone", "city\nLyon\n")).sink_parquet(path)
    var frame = scan_parquet(path)
    var session = Session()
    var plan = _plan_bytes(session._lib, session._ctx, frame._query.scan.value(), frame._query.verbs, None)
    remove(path)
    var e = _plan_refusal(session, plan)
    assert_true(e.stage == Stage.PHYSICAL_PLAN, String(e))
    assert_equal(e.step.value(), "lower")
    assert_true("gone.parquet" in String(e), String(e))


def test_a_plan_over_its_budget_is_runtime() raises:
    var dir = _scratch("budget")
    var frame = scan_csv(_csv(dir, "n", "n\n1\n2\n")).group_by("n").agg(col("n").count().alias("c")).sort("n")
    var session = Session(memory_limit=1)
    var e = _run_refusal(session, frame)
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


def _scan_refusal(path: String) -> KomiraError:
    try:
        _ = scan_csv(path)
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "scanned")


def _sink_refusal(frame: LazyFrame, path: String) -> KomiraError:
    try:
        frame.sink_csv(path)
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "written")


def test_a_nul_byte_is_refused_before_the_call() raises:
    var e = _scan_refusal("trips\0.csv")
    assert_true(e.stage == Stage.SETUP)
    assert_equal(e.code.value(), "ARGUMENT_INVALID")
    assert_equal(String(e), "location holds a NUL byte")
    assert_false(Bool(e.status))
    var dir = _scratch("nul")
    e = _sink_refusal(scan_csv(_csv(dir, "t", "city\nLyon\n")), dir + "/o\0.csv")
    assert_true(e.stage == Stage.SETUP)
    assert_equal(String(e), "location holds a NUL byte")
    assert_false(Bool(e.status))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
