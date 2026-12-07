"""komira._lib's run of a plan under a run handle, against the stand-in of
ABI 1.12 (standin/runs.c), whose komira_plan_stream_run answers by the context
word, and the ABI 1.11 stand-in (standin/modes.mojo).

What it holds:
- a run that answers at once is given to the callback as its one last reading
  (2 of 2), and its answer is read (the stand-in's stream is released, so
  RESULT_NOT_READ at stage RUNTIME), with a callback and without one;
- a KomiraError the callback raises on that last reading is raised as it was
  raised, and the answer is dropped;
- a run that holds until it is cancelled: the callback is given its reading
  while it holds (0 of 1), and a KomiraError it raises then cancels the run
  and is raised; a SIGINT that came in the callback cancels it too, and the
  run raises QUERY_CANCELLED at stage RUNTIME, step `execute`, with the
  message saying Ctrl-C cancelled it, and SIGINT's action before the run (the
  handler the Mojo program started with) is back after it;
- a SIGINT that reaches the process while the call runs (the stand-in raises
  it on its own thread once its progress was read twice) cancels the run,
  with a callback and without one: QUERY_CANCELLED, the callback given its
  one reading, and SIGINT's action before the run back after it;
- a SIGINT that comes in the callback's last reading drops the answer and
  raises QUERY_CANCELLED;
- a reading the callback was given is not given again: neither on a later
  poll that finds it unchanged nor as the last reading once the run
  answered;
- a refused run raises the library's refusal (stage PHYSICAL_PLAN, step
  `lower`, status -3), with a callback and without one, and never calls the
  callback;
- runs that overlap share the SIGINT latch: it is the latch's handler while
  any of them holds it and the action before it once the last gives it up,
  and a ticket sees no SIGINT until one comes;
- an ABI 1.11 library has no run handle: a progress is LIBRARY_VERSION_UNSUPPORTED
  at stage SETUP, naming komira_plan_stream_run, ABI 1.12 and the library,
  before the plan is given to it.

No check waits on a clock: the held run waits for its cancel.
"""

from std.ffi import external_call
from std.testing import TestSuite, assert_equal, assert_true

from komira import Progress
from komira._lib import new_context, open_library, run_plan, run_plan_reporting
from komira_error import KomiraError, Stage

comptime _RUNS = "standin/runs.lib"
comptime _MODES = "standin/modes.lib"

# The stand-in's context words (standin/runs.c).
comptime _ANSWERS = 1
comptime _HOLDS = 2
comptime _REFUSES = 3
comptime _SIGINT_AFTER_TWO_READS = 4
comptime _ANSWERS_AFTER_A_READ = 5

comptime _RELEASED = "the result could not be read: from_arrow_c_stream: stream is already released"
comptime _INTERRUPTED = "QUERY_CANCELLED: execute: Ctrl-C (SIGINT) cancelled the run"

# What a _Readings does besides recording each reading.
comptime _RECORD = 0
comptime _CTRL_C = 1
comptime _RAISE = 2


struct _Readings(Movable, Progress):
    """A Progress that records each (done, total) it is given and, by `then`,
    does nothing more, raises SIGINT in the calling thread, or raises a
    KomiraError."""

    var seen: List[String]
    var then: Int

    def __init__(out self, then: Int = _RECORD):
        self.seen = List[String]()
        self.then = then

    def __call__(mut self, done: Int, total: Int) raises KomiraError:
        self.seen.append(String(done) + " of " + String(total))
        if self.then == _CTRL_C:
            _ = external_call["komira_mojo_sigint_raise", Int32]()
        elif self.then == _RAISE:
            raise KomiraError(Stage.RUNTIME, "the callback stopped the run")


def _plan() -> List[UInt8]:
    """Bytes the stand-in takes as a plan (it reads none of them)."""
    return [UInt8(1), UInt8(2), UInt8(3)]


def _reporting_refusal(path: String, ctx_word: Int, mut readings: _Readings) raises -> KomiraError:
    var lib = open_library(path)
    var ctx = new_context(lib, ctx_word, 0)
    try:
        _ = run_plan_reporting(lib, ctx, _plan(), readings)
    except e:
        return e^
    return KomiraError(Stage.SETUP, "answered")


def _silent_refusal(ctx_word: Int) raises -> KomiraError:
    var lib = open_library(_RUNS)
    var ctx = new_context(lib, ctx_word, 0)
    try:
        _ = run_plan(lib, ctx, _plan())
    except e:
        return e^
    return KomiraError(Stage.SETUP, "answered")


def test_a_run_that_answers_gives_its_last_reading() raises:
    var readings = _Readings()
    var e = _reporting_refusal(_RUNS, _ANSWERS, readings)
    assert_equal(String(e), _RELEASED)
    assert_true(e.stage == Stage.RUNTIME)
    assert_equal(e.code.value(), "RESULT_NOT_READ")
    assert_equal(readings.seen, ["2 of 2"])
    e = _silent_refusal(_ANSWERS)
    assert_equal(String(e), _RELEASED)


def test_an_error_on_the_last_reading_drops_the_answer() raises:
    var readings = _Readings(_RAISE)
    var e = _reporting_refusal(_RUNS, _ANSWERS, readings)
    assert_equal(String(e), "the callback stopped the run")
    assert_true(e.stage == Stage.RUNTIME)
    assert_true(not e.code)
    assert_equal(readings.seen, ["2 of 2"])


def test_an_error_while_the_run_holds_cancels_it() raises:
    var readings = _Readings(_RAISE)
    var e = _reporting_refusal(_RUNS, _HOLDS, readings)
    assert_equal(String(e), "the callback stopped the run")
    assert_equal(readings.seen, ["0 of 1"])


def test_a_ctrl_c_while_the_run_holds_cancels_it() raises:
    var before = external_call["komira_mojo_sigint_mode", Int32](Int32(-1))
    assert_true(before != 1 and before != 3)
    var readings = _Readings(_CTRL_C)
    var e = _reporting_refusal(_RUNS, _HOLDS, readings)
    assert_equal(String(e), _INTERRUPTED)
    assert_true(e.stage == Stage.RUNTIME)
    assert_equal(e.code.value(), "QUERY_CANCELLED")
    assert_equal(e.step.value(), "execute")
    assert_true(not e.status)
    assert_equal(readings.seen, ["0 of 1"])
    assert_equal(external_call["komira_mojo_sigint_mode", Int32](Int32(-1)), before)


def test_a_sigint_from_outside_cancels_a_run() raises:
    var before = external_call["komira_mojo_sigint_mode", Int32](Int32(-1))
    assert_true(before != 1 and before != 3)
    var e = _silent_refusal(_SIGINT_AFTER_TWO_READS)
    assert_equal(String(e), _INTERRUPTED)
    assert_equal(e.code.value(), "QUERY_CANCELLED")
    var readings = _Readings()
    e = _reporting_refusal(_RUNS, _SIGINT_AFTER_TWO_READS, readings)
    assert_equal(String(e), _INTERRUPTED)
    assert_equal(readings.seen, ["0 of 1"])
    assert_equal(external_call["komira_mojo_sigint_mode", Int32](Int32(-1)), before)


def test_a_ctrl_c_on_the_last_reading_drops_the_answer() raises:
    var readings = _Readings(_CTRL_C)
    var e = _reporting_refusal(_RUNS, _ANSWERS, readings)
    assert_equal(String(e), _INTERRUPTED)
    assert_true(e.stage == Stage.RUNTIME)
    assert_equal(readings.seen, ["2 of 2"])


def test_a_reading_already_given_is_not_given_again() raises:
    var readings = _Readings()
    var e = _reporting_refusal(_RUNS, _ANSWERS_AFTER_A_READ, readings)
    assert_equal(String(e), _RELEASED)
    assert_equal(e.code.value(), "RESULT_NOT_READ")
    assert_equal(readings.seen, ["1 of 1"])


def test_overlapping_runs_share_the_latch() raises:
    var before = external_call["komira_mojo_sigint_mode", Int32](Int32(-1))
    var first = external_call["komira_mojo_sigint_take", Int64]()
    var second = external_call["komira_mojo_sigint_take", Int64]()
    assert_true(first >= 0 and second >= 0)
    assert_equal(external_call["komira_mojo_sigint_since", Int32](first), 0)
    external_call["komira_mojo_sigint_give", NoneType](first)
    assert_equal(external_call["komira_mojo_sigint_mode", Int32](Int32(-1)), 3)
    external_call["komira_mojo_sigint_give", NoneType](second)
    assert_equal(external_call["komira_mojo_sigint_mode", Int32](Int32(-1)), before)


def test_a_refused_run_raises_its_refusal() raises:
    var readings = _Readings()
    var e = _reporting_refusal(_RUNS, _REFUSES, readings)
    assert_equal(String(e), "lower: stand-in refusal")
    assert_true(e.stage == Stage.PHYSICAL_PLAN)
    assert_equal(e.step.value(), "lower")
    assert_equal(e.status.value(), -3)
    assert_equal(len(readings.seen), 0)
    e = _silent_refusal(_REFUSES)
    assert_equal(String(e), "lower: stand-in refusal")
    assert_equal(e.status.value(), -3)


def test_progress_needs_abi_1_12() raises:
    var readings = _Readings()
    var e = _reporting_refusal(_MODES, 1000, readings)
    assert_equal(
        String(e),
        "komira_plan_stream_run needs libkomira ABI version 1.12; the library at standin/modes.lib is 1.11",
    )
    assert_true(e.stage == Stage.SETUP)
    assert_equal(e.code.value(), "LIBRARY_VERSION_UNSUPPORTED")
    assert_equal(len(readings.seen), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
