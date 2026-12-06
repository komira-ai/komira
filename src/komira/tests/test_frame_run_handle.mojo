"""komira's LazyFrame.collect under a run handle, against libkomira itself (ABI
1.12 or later): a group_by over a local Parquet file written with SQL's
`COPY (...) TO` under the test's scratch directory.

What it holds:
- `collect(progress=p)` gives `p` the run's readings: at least one, each with
  `done` at most `total`, growing, none twice, the last with `done` equal to
  `total` and more than 0; and the answer is the two groups;
- a Ctrl-C (SIGINT raised in the calling thread from inside the callback, as
  a Ctrl-C at the terminal delivers it while collect waits) cancels the run:
  collect raises QUERY_CANCELLED at stage RUNTIME, step `execute`, with the
  message saying Ctrl-C cancelled it, SIGINT's action before it (the
  handler the Mojo program started with) is back after it, and the next
  collect answers, twice in a row;
- a KomiraError the callback raises is raised from collect as it was raised,
  and the next collect answers;
- with SIGINT ignored, collect leaves it so: the Ctrl-C does not cancel the
  run, the answer stands, and SIGINT is still ignored after collect;
- with SIGINT handled by the program's own handler, collect sets it aside
  while it waits: the Ctrl-C cancels the run, the program's handler counts no
  SIGINT, and it is SIGINT's handler again after collect.

The SIGINT helpers are the package's C (native/komira_mojo_run.c):
`komira_mojo_sigint_raise`, `komira_mojo_sigint_mode` (0 default, 1
ignored, 2 the program's own handler, 3 the latch's; 5 puts back the action
the last set replaced, so each test leaves SIGINT as it found it) and
`komira_mojo_sigint_program_count`.
"""

from std.ffi import external_call
from std.os import getenv, makedirs
from std.testing import TestSuite, assert_equal, assert_true

from komira import LazyFrame, Progress, Session, col, scan_parquet
from komira_error import KomiraError, Stage

comptime _DEFAULT: Int32 = 0
comptime _LATCH: Int32 = 3
comptime _IGNORED: Int32 = 1
comptime _PROGRAM: Int32 = 2
comptime _LEAVE: Int32 = -1
comptime _PUT_BACK: Int32 = 5

comptime _INTERRUPTED = "QUERY_CANCELLED: execute: Ctrl-C (SIGINT) cancelled the run"


def _scratch(name: String) raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    var dir = d + "/" + name
    makedirs(dir, exist_ok=True)
    return dir


def _groups(name: String) raises -> LazyFrame:
    """The fares of three trips summed by city, sorted: Lyon 42.25, Paris 8.5."""
    var path = _scratch(name) + "/trips.parquet"
    var session = Session()
    _ = session.sql(
        "COPY (SELECT 'Paris' AS city, CAST(8.5 AS DOUBLE) AS fare"
        + " UNION ALL SELECT 'Lyon', CAST(12.0 AS DOUBLE)"
        + " UNION ALL SELECT 'Lyon', CAST(30.25 AS DOUBLE)) TO '"
        + path
        + "'"
    )
    return scan_parquet(path).group_by("city").agg(col("fare").sum().alias("total")).sort("city")


def _sigint_mode(mode: Int32) -> Int32:
    return external_call["komira_mojo_sigint_mode", Int32](mode)


# What a _Readings does besides recording each reading.
comptime _RECORD = 0
comptime _CTRL_C = 1
comptime _RAISE = 2


struct _Readings(Movable, Progress):
    """A Progress that records each (done, total) it is given and, by `then`,
    does nothing more, raises SIGINT in the calling thread, or raises a
    KomiraError."""

    var done: List[Int]
    var total: List[Int]
    var then: Int

    def __init__(out self, then: Int = _RECORD):
        self.done = List[Int]()
        self.total = List[Int]()
        self.then = then

    def __call__(mut self, done: Int, total: Int) raises KomiraError:
        self.done.append(done)
        self.total.append(total)
        if self.then == _CTRL_C:
            _ = external_call["komira_mojo_sigint_raise", Int32]()
        elif self.then == _RAISE:
            raise KomiraError(Stage.RUNTIME, "the callback stopped the run")


def _refusal[P: Progress](frame: LazyFrame, mut progress: P) -> KomiraError:
    try:
        _ = frame.collect(progress=progress)
    except e:
        return e^
    return KomiraError(Stage.SETUP, "collected")


def test_collect_gives_each_reading_of_its_progress() raises:
    var groups = _groups("progress")
    var readings = _Readings()
    var result = groups.collect(progress=readings)
    assert_equal(result.num_rows(), 2)
    var n = len(readings.done)
    assert_true(n >= 1, "the progress was never given")
    for i in range(n):
        assert_true(0 <= readings.done[i] and readings.done[i] <= readings.total[i])
        if i > 0:
            assert_true(readings.done[i] >= readings.done[i - 1] and readings.total[i] >= readings.total[i - 1])
            assert_true(readings.done[i] != readings.done[i - 1] or readings.total[i] != readings.total[i - 1])
    assert_equal(readings.done[n - 1], readings.total[n - 1])
    assert_true(readings.total[n - 1] > 0)


def test_a_ctrl_c_during_collect_cancels_it() raises:
    var groups = _groups("ctrl_c")
    var before = _sigint_mode(_LEAVE)
    assert_true(before != _IGNORED and before != _LATCH)
    for _ in range(2):
        var readings = _Readings(_CTRL_C)
        var e = _refusal(groups, readings)
        assert_equal(String(e), _INTERRUPTED)
        assert_true(e.stage == Stage.RUNTIME)
        assert_equal(e.code.value(), "QUERY_CANCELLED")
        assert_equal(e.step.value(), "execute")
        assert_true(len(readings.done) >= 1)
        assert_equal(_sigint_mode(_LEAVE), before)
        assert_equal(groups.collect().num_rows(), 2)


def test_an_error_from_progress_cancels_collect() raises:
    var groups = _groups("raises")
    var readings = _Readings(_RAISE)
    var e = _refusal(groups, readings)
    assert_equal(String(e), "the callback stopped the run")
    assert_true(e.stage == Stage.RUNTIME)
    assert_true(not e.code)
    assert_equal(len(readings.done), 1)
    assert_equal(groups.collect().num_rows(), 2)


def test_an_ignored_sigint_is_left_ignored() raises:
    var groups = _groups("ignored")
    _ = _sigint_mode(_IGNORED)
    var readings = _Readings(_CTRL_C)
    var rows = groups.collect(progress=readings).num_rows()
    var after = _sigint_mode(_PUT_BACK)
    assert_equal(rows, 2)
    assert_equal(after, _IGNORED)
    assert_true(len(readings.done) >= 1)


def test_a_program_sigint_handler_is_set_aside_and_put_back() raises:
    var groups = _groups("handled")
    _ = _sigint_mode(_PROGRAM)
    var before = external_call["komira_mojo_sigint_program_count", Int64]()
    var readings = _Readings(_CTRL_C)
    var e = _refusal(groups, readings)
    var counted = external_call["komira_mojo_sigint_program_count", Int64]() - before
    var after = _sigint_mode(_PUT_BACK)
    assert_equal(String(e), _INTERRUPTED)
    assert_equal(counted, 0)
    assert_equal(after, _PROGRAM)
    assert_true(len(readings.done) >= 1)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
