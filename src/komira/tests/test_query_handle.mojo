"""komira's query handle, `InProcessQuery`: against the stand-in of ABI 1.12
(standin/runs.c), whose komira_plan_stream_run answers by the context word,
the ABI 1.11 stand-in (standin/modes.mojo), and libkomira itself (a group_by
over a local Parquet file, written under the test's scratch directory as CSV
text and turned into Parquet with `scan_csv(...).sink_parquet(...)`).

What it holds, against the stand-ins:
- a run that holds until its handle is cancelled: `fetch` answers nothing
  while it holds, `progress` reads 0 of 1, and after `cancel` the fetch
  raises QUERY_CANCELLED at stage RUNTIME, step `execute`, with the message
  saying cancel() cancelled it and no status; `progress` is still 0 of 1;
- a cancel drops an answer: a run that answers at once, cancelled, raises
  QUERY_CANCELLED and never its answer;
- a run that answers: its answer is read (the stand-in's stream is released,
  so RESULT_NOT_READ at stage RUNTIME), `progress` is then 2 of 2, a second
  `fetch` or `fetch_blocking` is ARGUMENT_INVALID, and a cancel after the
  answer changes nothing;
- `fetch_blocking` on a run that has already returned reads its answer;
- a run that answers only once its progress was read twice: `fetch_blocking`
  waits for it, and `fetch` answers nothing at least once before it raises
  the run's answer, `progress` then 1 of 1;
- a refused run: its fetch raises the library's refusal (stage
  PHYSICAL_PLAN, step `lower`, status -3);
- dropping a handle cancels its run and returns, whether the run still holds,
  was cancelled first, or had returned with or without a cancel; and SIGINT's
  action is left as it was while the handle runs (no latch is taken);
- an ABI 1.11 library has no run handle: LIBRARY_VERSION_UNSUPPORTED at stage
  SETUP, naming komira_plan_stream_run, ABI 1.12 and the library.

Against libkomira itself:
- `collect_background` answers what `collect` answers, and its progress, read
  while it runs, never shrinks, never has `done` above `total`, and ends with
  `done` equal to `total` and more than 0;
- a cancelled query raises QUERY_CANCELLED at stage RUNTIME, step `execute`,
  and no rows; the context its run used then answers the same plan, and so
  does the next `collect`;
- a cancelled join raises QUERY_CANCELLED and no rows, and the next
  `collect` of it answers;
- a handle dropped while it runs leaves the next `collect` answering;
- an unknown column is refused by `collect_background` itself, before a
  handle exists.

No check waits on a clock: a held run waits for its cancel, and a loop waits
for the run's call to return or for its progress to be counted, at most
_SPINS looks, so a stand-in that never does fails the test.
"""

from std.ffi import external_call
from std.os import getenv, makedirs
from std.testing import TestSuite, assert_equal, assert_true

from komira import InProcessQuery, LazyFrame, QueryProgress, col, scan_csv, scan_parquet
from komira._lib import new_context, open_library
from komira._run import run_query, source_names
from komira._session import Session
from komira_error import KomiraError, Stage

comptime _RUNS = "standin/runs.lib"
comptime _MODES = "standin/modes.lib"

# The stand-in's context words (standin/runs.c). Its mode 4 raises SIGINT,
# which a query handle leaves to the program's action, so it is not used here.
comptime _ANSWERS = 1
comptime _HOLDS = 2
comptime _REFUSES = 3
comptime _ANSWERS_AFTER_A_READ = 5

comptime _CANCELLED = "QUERY_CANCELLED: execute: cancel() cancelled the run"
comptime _FETCHED = "the query's answer was already fetched"
comptime _RELEASED = "the result could not be read: from_arrow_c_stream: stream is already released"
comptime _LATCH: Int32 = 3
comptime _SPINS = 50_000_000
"""How many looks a loop takes for a stand-in's call to return or to count
its progress before the test fails: a bound on iterations, not on time."""
comptime _LEAVE: Int32 = -1


def _plan() -> List[UInt8]:
    """Bytes the stand-in takes as a plan (it reads none of them)."""
    return [UInt8(1), UInt8(2), UInt8(3)]


def _query(path: String, ctx_word: Int) raises KomiraError -> InProcessQuery:
    """A query handle over the plan bytes `_plan()` in a stand-in's context."""
    var lib = open_library(path)
    var ctx = new_context(lib, ctx_word, 0)
    return InProcessQuery(Session(lib=lib^, ctx=ctx), _plan())


def _blocking_refusal(mut query: InProcessQuery) -> KomiraError:
    try:
        _ = query.fetch_blocking()
    except e:
        return e^
    return KomiraError(Stage.SETUP, "answered")


def _fetch_refusal(mut query: InProcessQuery) -> KomiraError:
    try:
        _ = query.fetch()
    except e:
        return e^
    return KomiraError(Stage.SETUP, "answered or nothing")


def _assert_cancelled(e: KomiraError) raises:
    assert_equal(String(e), _CANCELLED)
    assert_true(e.stage == Stage.RUNTIME)
    assert_equal(e.code.value(), "QUERY_CANCELLED")
    assert_equal(e.step.value(), "execute")
    assert_true(not e.status)


def _assert_reading(p: QueryProgress, done: Int, total: Int) raises:
    assert_equal(String(p.done) + " of " + String(p.total), String(done) + " of " + String(total))


def _until_returned(mut query: InProcessQuery) raises:
    """Looks until the query's call returned, at most _SPINS times."""
    for _ in range(_SPINS):
        if query._returned():
            return
    raise Error("the stand-in's call did not return")


def _until_counted(mut query: InProcessQuery) raises:
    """Looks until the run's progress has a total, at most _SPINS times."""
    for _ in range(_SPINS):
        if query.progress().total != 0:
            return
    raise Error("the stand-in's run never counted its progress")


def test_a_cancelled_run_raises_query_cancelled() raises:
    var query = _query(_RUNS, _HOLDS)
    assert_true(not query.fetch())
    _until_counted(query)
    _assert_reading(query.progress(), 0, 1)
    query.cancel()
    query.cancel()
    _assert_cancelled(_blocking_refusal(query))
    _assert_reading(query.progress(), 0, 1)


def test_a_cancel_drops_an_answer() raises:
    var query = _query(_RUNS, _ANSWERS)
    query.cancel()
    _assert_cancelled(_blocking_refusal(query))


def test_a_run_that_answers_is_fetched_once() raises:
    var query = _query(_RUNS, _ANSWERS)
    var e = _blocking_refusal(query)
    assert_equal(String(e), _RELEASED)
    assert_true(e.stage == Stage.RUNTIME)
    assert_equal(e.code.value(), "RESULT_NOT_READ")
    _assert_reading(query.progress(), 2, 2)
    e = _fetch_refusal(query)
    assert_equal(String(e), _FETCHED)
    assert_true(e.stage == Stage.SETUP)
    assert_equal(e.code.value(), "ARGUMENT_INVALID")
    e = _blocking_refusal(query)
    assert_equal(String(e), _FETCHED)
    assert_equal(e.code.value(), "ARGUMENT_INVALID")
    query.cancel()
    _assert_reading(query.progress(), 2, 2)


def test_fetch_blocking_waits_for_the_run() raises:
    # The stand-in answers only once its progress was read twice, so the
    # first wait of fetch_blocking finds the call still running.
    var query = _query(_RUNS, _ANSWERS_AFTER_A_READ)
    var e = _blocking_refusal(query)
    assert_equal(String(e), _RELEASED)
    _assert_reading(query.progress(), 1, 1)


def test_fetch_answers_nothing_while_the_run_runs() raises:
    var query = _query(_RUNS, _ANSWERS_AFTER_A_READ)
    var nothing = 0
    var why = String("")
    while why == "":
        try:
            if query.fetch():
                why = "answered"
            else:
                nothing += 1
        except e:
            why = String(e)
    assert_equal(why, _RELEASED)
    assert_true(nothing >= 1, "fetch never answered nothing")
    _assert_reading(query.progress(), 1, 1)


def test_fetch_blocking_after_the_run_returned() raises:
    var query = _query(_RUNS, _ANSWERS)
    _until_returned(query)
    _assert_reading(query.progress(), 2, 2)
    var e = _blocking_refusal(query)
    assert_equal(String(e), _RELEASED)
    assert_equal(e.code.value(), "RESULT_NOT_READ")


def test_a_refused_run_raises_its_refusal() raises:
    var query = _query(_RUNS, _REFUSES)
    var e = _blocking_refusal(query)
    assert_equal(String(e), "lower: stand-in refusal")
    assert_true(e.stage == Stage.PHYSICAL_PLAN)
    assert_equal(e.step.value(), "lower")
    assert_equal(e.status.value(), -3)


def test_dropping_a_handle_cancels_its_run() raises:
    var before = external_call["komira_mojo_sigint_mode", Int32](_LEAVE)
    assert_true(before != _LATCH)
    var holding = _query(_RUNS, _HOLDS)
    assert_equal(external_call["komira_mojo_sigint_mode", Int32](_LEAVE), before)
    _ = holding^
    var cancelled = _query(_RUNS, _HOLDS)
    cancelled.cancel()
    _ = cancelled^
    var stopped = _query(_RUNS, _HOLDS)
    stopped.cancel()
    _until_returned(stopped)
    _ = stopped^
    var answered = _query(_RUNS, _ANSWERS)
    _until_returned(answered)
    _ = answered^
    assert_equal(external_call["komira_mojo_sigint_mode", Int32](_LEAVE), before)


def test_a_query_handle_needs_abi_1_12() raises:
    var why = String("")
    try:
        _ = _query(_MODES, 1000)
    except e:
        assert_true(e.stage == Stage.SETUP)
        assert_equal(e.code.value(), "LIBRARY_VERSION_UNSUPPORTED")
        why = String(e)
    assert_equal(
        why,
        "a query handle needs komira_plan_stream_run, libkomira ABI version 1.12; the library at"
        " standin/modes.lib is 1.11",
    )


def _scratch(name: String) raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    var dir = d + "/" + name
    makedirs(dir, exist_ok=True)
    return dir


def _trips(name: String) raises -> String:
    """A Parquet file of three trips, Paris 8.5 and Lyon 12.0 and 30.25."""
    var dir = _scratch(name)
    with open(dir + "/trips.csv", "w") as f:
        f.write("city,fare\nParis,8.5\nLyon,12.0\nLyon,30.25\n")
    var path = dir + "/trips.parquet"
    scan_csv(dir + "/trips.csv").sink_parquet(path)
    return path


def _groups(name: String) raises -> LazyFrame:
    """The fares summed by city, sorted: Lyon 42.25, Paris 8.5."""
    return scan_parquet(_trips(name)).group_by("city").agg(col("fare").sum().alias("total")).sort("city")


def test_progress_grows_and_ends_at_the_total() raises:
    var groups = _groups("progress")
    var query = groups.collect_background()
    var readings = List[QueryProgress]()
    var text = String("")
    while text == "":
        var answer = query.fetch()
        var now = query.progress()
        var seen = len(readings)
        if seen == 0 or now.done != readings[seen - 1].done or now.total != readings[seen - 1].total:
            readings.append(now)
        if answer:
            text = String(answer.take())
    assert_equal(text, String(groups.collect()))
    var n = len(readings)
    for i in range(n):
        assert_true(0 <= readings[i].done and readings[i].done <= readings[i].total)
        if i > 0:
            assert_true(readings[i].done >= readings[i - 1].done and readings[i].total >= readings[i - 1].total)
    assert_equal(readings[n - 1].done, readings[n - 1].total)
    assert_true(readings[n - 1].total > 0)


def test_a_cancelled_query_answers_no_rows_and_its_session_answers_after() raises:
    var groups = _groups("cancel")
    var expected = String(groups.collect())
    var query = groups.collect_background()
    query.cancel()
    _assert_cancelled(_blocking_refusal(query))
    var names = source_names(groups._query, query._session)
    var again = run_query(query._session._lib, query._session._ctx, groups._query, names)
    assert_equal(String(again), expected)
    assert_equal(String(groups.collect()), expected)


def test_a_cancelled_join_answers_no_rows() raises:
    var dir = _scratch("join")
    with open(dir + "/cities.csv", "w") as f:
        f.write("city,country\nLyon,FR\nParis,FR\n")
    scan_csv(dir + "/cities.csv").sink_parquet(dir + "/cities.parquet")
    var joined = scan_parquet(_trips("join")).join(scan_parquet(dir + "/cities.parquet"), on="city").sort("fare")
    var expected = String(joined.collect())
    var query = joined.collect_background()
    query.cancel()
    _assert_cancelled(_blocking_refusal(query))
    assert_equal(String(joined.collect()), expected)


def test_a_dropped_query_leaves_the_next_collect_answering() raises:
    var groups = _groups("drop")
    _ = groups.collect_background()
    assert_equal(groups.collect().num_rows(), 2)


def test_an_unknown_column_is_refused_before_a_handle_exists() raises:
    var frame = scan_parquet(_trips("unknown")).select("nosuch")
    var why = String("")
    try:
        _ = frame.collect_background()
    except e:
        assert_true(e.stage == Stage.BIND)
        assert_equal(e.code.value(), "COLUMN_NOT_FOUND")
        why = String(e)
    assert_equal(why, 'column "nosuch" not found; the columns are: city, fare')


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
