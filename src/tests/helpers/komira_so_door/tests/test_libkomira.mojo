# SoDoor against libkomira itself, the shared library the build makes, loaded
# by its file name from the directory `lib_dirs` gives the run. This file
# imports no engine code, so only libkomira's bytes decide the answers.
#
# What each test proves:
#   test_a_stored_plan_gives_its_committed_answer
#       trips_by_fare.txtpb (encoded by protoc in the build) runs through
#       komira_plan_stream and its rows, types and nullability are those of the
#       committed trips_by_fare.tsv; a second run on the same session too.
#   test_the_library_is_the_abi_this_client_expects
#       the library loaded reports KOMIRA_ABI; a client that expects the next
#       version refuses the same library by name, naming both versions.
#   test_a_malformed_plan_is_refused_with_its_code_and_message
#       bytes that are no plan come back as status -3 with libkomira's own code
#       and message; run() raises the same text; the session then answers.
#   test_an_empty_plan_is_refused_before_the_call
#   test_the_context_options_reach_the_engine
#       one worker gives the committed answer; a budget of one byte is
#       libkomira's MEMORY_BUDGET_EXCEEDED at execute; a negative worker count
#       is no context, a named error.
#   test_a_refusal_expected_of_a_plan_that_answers_is_an_error
#       refusal() raises when the plan answers, so a test that expects a
#       refusal cannot pass on an answer; under a run handle too.
#   test_a_run_handle_counts_and_cancels
#       a plan under a new handle gives the committed answer and leaves every
#       segment it counted finished; under a cancelled one it is refused with
#       status -6, step 5 and code QUERY_CANCELLED, run() raising the same text;
#       the session then answers.
#   test_a_path_is_described_or_refused
#       two_columns.parquet has a schema and is its own one path; it is no
#       Arrow IPC and no ORC file: each refusal has status -3, step bind and
#       libkomira's message, and the raising call gives the same text; a
#       refusal asked of a path that is described is a named error.
from std.testing import TestSuite, assert_equal, assert_true

from komira_plan_harness import require_table_matches
from komira_so_door import (
    KOMIRA_ABI,
    REFUSED_AT_EXECUTE,
    STATUS_CANCELLED,
    SoDoor,
    stored_plan,
)

comptime PLAN = "trips_by_fare.hex"
comptime ANSWER = "trips_by_fare.tsv"
comptime PARQUET = "two_columns.parquet"


def _answer() raises -> String:
    with open(ANSWER, "r") as f:
        return f.read()


def _run_error(mut door: SoDoor, plan: List[UInt8]) -> String:
    try:
        _ = door.run(plan)
    except e:
        return String(e)
    return String("the plan answered")


def test_a_stored_plan_gives_its_committed_answer() raises:
    var door = SoDoor.open()
    var plan = stored_plan(PLAN)
    require_table_matches(_answer(), door.run(plan))
    require_table_matches(_answer(), door.run(plan))


def test_the_library_is_the_abi_this_client_expects() raises:
    var door = SoDoor.open()
    assert_equal(door.abi_version, KOMIRA_ABI)
    var text = String("opened")
    try:
        _ = SoDoor.open(expected_abi=KOMIRA_ABI + 1)
    except e:
        text = String(e)
    assert_equal(
        text,
        String("SO_DOOR_ABI_MISMATCH: ") + door.path + " reports ABI version " + String(KOMIRA_ABI)
        + ", this test expects " + String(KOMIRA_ABI + 1),
    )


def test_a_malformed_plan_is_refused_with_its_code_and_message() raises:
    var door = SoDoor.open()
    var garbage: List[UInt8] = [0xFF, 0xFF, 0xFF]
    var refusal = door.refusal(garbage)
    assert_equal(refusal.status, -3)
    assert_equal(refusal.step, 0)
    assert_equal(refusal.code, "PLAN_WIRE_MALFORMED", String(refusal))
    assert_true(refusal.message.startswith("decode: "), String(refusal))
    assert_true(refusal.code in refusal.message, String(refusal))
    assert_equal(_run_error(door, garbage), String("SO_DOOR_REFUSED: ") + String(refusal))
    require_table_matches(_answer(), door.run(stored_plan(PLAN)))


def test_an_empty_plan_is_refused_before_the_call() raises:
    var door = SoDoor.open()
    assert_true(_run_error(door, List[UInt8]()).startswith("PLAN_DOOR_EMPTY_PLAN: "))


def test_the_context_options_reach_the_engine() raises:
    var one = SoDoor.open(workers=1, memory_budget_bytes=1 << 30)
    require_table_matches(_answer(), one.run(stored_plan(PLAN)))
    var starved = SoDoor.open(memory_budget_bytes=1)
    var refusal = starved.refusal(stored_plan(PLAN))
    assert_equal(refusal.status, -3)
    assert_equal(refusal.step, 5)
    assert_equal(refusal.code, "MEMORY_BUDGET_EXCEEDED")
    var text = String("opened")
    try:
        _ = SoDoor.open(workers=-1)
    except e:
        text = String(e)
    assert_equal(
        text,
        String("SO_DOOR_NO_CONTEXT: ") + one.path
        + ": komira_ctx_new_with_options returned NULL for -1 workers and a budget of 0 bytes",
    )


def test_a_refusal_expected_of_a_plan_that_answers_is_an_error() raises:
    var door = SoDoor.open()
    var text = String("refused")
    try:
        _ = door.refusal(stored_plan(PLAN))
    except e:
        text = String(e)
    assert_equal(text, "SO_DOOR_ANSWERED: the plan was expected to be refused and answered 4 row(s)")
    text = String("refused")
    try:
        _ = door.refusal(stored_plan(PLAN), door.new_run())
    except e:
        text = String(e)
    assert_equal(text, "SO_DOOR_ANSWERED: the plan was expected to be refused and answered 4 row(s)")


def test_a_run_handle_counts_and_cancels() raises:
    var door = SoDoor.open(workers=2)
    var run = door.new_run()
    assert_equal(run.progress().total, 0)
    require_table_matches(_answer(), door.run(stored_plan(PLAN), run))
    var counted = run.progress()
    assert_true(counted.total > 0)
    assert_equal(counted.done, counted.total)
    var cancelled = door.new_run()
    cancelled.cancel()
    var refusal = door.refusal(stored_plan(PLAN), cancelled)
    assert_equal(refusal.status, STATUS_CANCELLED)
    assert_equal(refusal.step, REFUSED_AT_EXECUTE)
    assert_equal(refusal.code, "QUERY_CANCELLED")
    assert_equal(cancelled.progress().done, 0)
    var text = String("answered")
    try:
        _ = door.run(stored_plan(PLAN), cancelled)
    except e:
        text = String(e)
    assert_equal(text, String("SO_DOOR_REFUSED: ") + String(refusal))
    require_table_matches(_answer(), door.run(stored_plan(PLAN)))


def _contains(bytes: List[UInt8], text: String) -> Bool:
    var want = text.as_bytes()
    for i in range(len(bytes) - len(want) + 1):
        var same = True
        for j in range(len(want)):
            if bytes[i + j] != want[j]:
                same = False
                break
        if same:
            return True
    return False


def test_a_path_is_described_or_refused() raises:
    var door = SoDoor.open()
    assert_true(_contains(door.parquet_schema(PARQUET), "i64"))
    assert_true(_contains(door.parquet_source(PARQUET, 0), PARQUET))
    var arrow = door.arrow_binding_refusal(PARQUET)
    assert_equal(arrow.status, -3)
    assert_equal(arrow.step, 2)
    assert_equal(arrow.code, "")
    assert_true(arrow.message.startswith("arrow ipc: 'two_columns.parquet' is not an Arrow IPC file"), arrow.message)
    var raised = String("described")
    try:
        _ = door.arrow_binding(PARQUET)
    except e:
        raised = String(e)
    assert_equal(raised, String("SO_DOOR_REFUSED: ") + String(arrow))
    var orc = door.orc_binding_refusal(PARQUET)
    assert_equal(orc.status, -3)
    assert_equal(orc.step, 2)
    assert_equal(orc.code, "SQL_BIND_ERROR")
    raised = String("described")
    try:
        _ = door.orc_binding(PARQUET)
    except e:
        raised = String(e)
    assert_equal(raised, String("SO_DOOR_REFUSED: ") + String(orc))
    raised = String("refused")
    try:
        _ = door.parquet_source_refusal(PARQUET, 0)
    except e:
        raised = String(e)
    assert_true(
        raised.startswith(
            "SO_DOOR_ANSWERED: komira_parquet_source was expected to refuse 'two_columns.parquet' and answered "
        ),
        raised,
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
