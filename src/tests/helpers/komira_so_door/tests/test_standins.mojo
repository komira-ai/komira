# SoDoor against libraries that are not the published libkomira: the wrong-row
# stand-in of this package (standin/wrong_row.mojo, staged once with its run
# calls and once without, standin/wrong_row_no_runs.lib) and those of src/komira
# (src/komira/tests/standin), staged as standin/<name>.lib. The `modes`
# stand-in answers by its context word, which is the worker count asked for:
# the ones digit is the error's step, the tens how the error's text is read,
# the hundreds how its code is, the thousands how a plan answers.
#
# What each test proves:
#   test_a_wrong_row_is_a_failed_comparison
#       a library of the expected ABI whose every call succeeds, and whose
#       answer has one wrong cell: the comparison with the committed answer
#       fails, naming that cell alone, and require_table_matches raises.
#   test_another_abi_version_is_refused
#       a library that reports 1.18 is refused, naming both versions, before a
#       context is made.
#   test_what_is_not_libkomira_is_refused
#       no file, no komira_abi_version, and a call missing are each a named
#       error.
#   test_a_run_handle_needs_its_calls
#       a library without the run calls (the wrong-row stand-in staged
#       without them) opens, and new_run() names the first one missing; the
#       wrong-row stand-in has them, and answers a plan under
#       a cancelled handle with its rows. A handle another opened library
#       made is refused before the plan is sent.
#   test_a_context_that_does_not_start_is_named
#   test_a_refusal_is_read_whole
#       status, step, code and message as the library gives them; an error with
#       no code has an empty one, and one with no text an empty message.
#   test_an_error_that_cannot_be_read_is_an_error
#       an error call that fails on the first or the second call, or whose
#       length changes between them, raises, naming the call.
#   test_an_ok_that_wrote_no_stream_is_named
#   test_a_stream_that_fails_when_read_is_an_error
#       a plan that was accepted and whose schema or rows then fail to read
#       raises the stream's error: never a table without the rows.
#   test_a_path_call_that_breaks_the_protocol_is_an_error
#       a library without the call, one whose second call fails and one whose
#       length changes between the two calls are each a named error.
#   test_the_refusing_stand_in_refuses_plans_and_paths
#       status, step, code and message of a plan's and of a path's refusal.
#   test_a_check_that_passes_on_a_wrong_library_is_named
#       require_each_fails names the check and the mode it passed in, a check
#       that ignores the library in both, and refuses lists that do not pair.
#   test_each_status_has_a_name
#       the name an error gives each status of the C ABI the shared calls know,
#       and the number of one they do not.
#   test_plan_hex_is_read_or_refused
#       hex digits of either case and white space are the plan's bytes; another
#       character, an odd digit and an empty text are refused.
from std.testing import TestSuite, assert_equal, assert_true

from komira_plan_harness import check_table, require_table_matches
from komira_plan_harness.door_ffi import code_name
from komira_so_door import (
    KOMIRA_ABI,
    WRONG_REFUSALS,
    WRONG_ROW,
    WRONG_ROW_ABI,
    Check,
    SoDoor,
    open_door,
    plan_from_hex,
    require_each_fails,
    stored_plan,
)

comptime MODES = "standin/modes.lib"
comptime MODES_ABI = 2000
"""What the stand-ins `modes` and `partial` report."""


def _open_error(path: String, expected_abi: Int, workers: Int = 0) -> String:
    try:
        _ = SoDoor.open_at(path, expected_abi=expected_abi, workers=workers)
    except e:
        return String(e)
    return path + " was opened"


def _any_plan() -> List[UInt8]:
    return [UInt8(1)]


def _refusal_error(workers: Int) raises -> String:
    var door = SoDoor.open_at(MODES, expected_abi=MODES_ABI, workers=workers)
    try:
        _ = door.refusal(_any_plan())
    except e:
        return String(e)
    return String("a refusal was read")


def test_a_wrong_row_is_a_failed_comparison() raises:
    var expected: String
    with open("trips_by_fare.tsv", "r") as f:
        expected = f.read()
    var door = SoDoor.open_at(WRONG_ROW, expected_abi=WRONG_ROW_ABI)
    var plan = stored_plan("trips_by_fare.hex")
    var report = check_table(expected, door.run(plan))
    assert_equal(report.count(), 1, String(report))
    assert_equal(report.count_of("cell"), 1, String(report))
    assert_equal(report.mismatches[0].row, 2)
    assert_equal(report.mismatches[0].column, "fare")
    var text = String("matched")
    try:
        require_table_matches(expected, door.run(plan))
    except e:
        text = String(e)
    assert_equal(text, String("canon: result differs: ") + String(report))


def test_another_abi_version_is_refused() raises:
    assert_equal(
        _open_error("standin/old_abi.lib", KOMIRA_ABI),
        String("SO_DOOR_ABI_MISMATCH: standin/old_abi.lib reports ABI version 1018, this test expects ")
        + String(KOMIRA_ABI),
    )


def test_what_is_not_libkomira_is_refused() raises:
    var missing = _open_error("standin/absent.lib", KOMIRA_ABI)
    assert_true(missing.startswith("SO_DOOR_NOT_LOADED: standin/absent.lib: "), missing)
    assert_equal(
        _open_error("standin/not_komira.lib", KOMIRA_ABI),
        "SO_DOOR_MISSING_CALL: standin/not_komira.lib has no komira_abi_version",
    )
    assert_equal(
        _open_error("standin/partial.lib", MODES_ABI),
        "SO_DOOR_MISSING_CALL: standin/partial.lib has no komira_ctx_new_with_options",
    )


def test_a_run_handle_needs_its_calls() raises:
    var without = SoDoor.open_at(
        "standin/wrong_row_no_runs.lib", expected_abi=WRONG_ROW_ABI
    )
    var text = String("a run handle was made")
    try:
        _ = without.new_run()
    except e:
        text = String(e)
    assert_equal(
        text,
        "SO_DOOR_MISSING_CALL: standin/wrong_row_no_runs.lib has no komira_run_new",
    )
    var door = SoDoor.open_at(WRONG_ROW, expected_abi=WRONG_ROW_ABI)
    var run = door.new_run()
    run.cancel()
    assert_equal(door.run(_any_plan(), run).num_rows(), 4)
    assert_equal(run.progress().done, 0)
    assert_equal(run.progress().total, 0)
    var other = SoDoor.open()
    try:
        _ = other.run(_any_plan(), run)
        text = String("a plan ran under another library's handle")
    except e:
        text = String(e)
    assert_equal(
        text,
        "PLAN_DOOR_FOREIGN_RUN: the run handle was made through another DoorLibrary than the session's",
    )


def test_a_context_that_does_not_start_is_named() raises:
    assert_equal(
        _open_error(MODES, MODES_ABI, workers=999),
        "SO_DOOR_NO_CONTEXT: standin/modes.lib: komira_ctx_new_with_options returned NULL for 999 workers"
        " and a budget of 0 bytes",
    )


def test_a_refusal_is_read_whole() raises:
    var coded = SoDoor.open_at(MODES, expected_abi=MODES_ABI, workers=104)
    var refusal = coded.refusal(_any_plan())
    assert_equal(refusal.status, -3)
    assert_equal(refusal.step, 4)
    assert_equal(refusal.code, "PLAN_WIRE_MALFORMED")
    assert_equal(refusal.message, "stand-in refusal")
    assert_equal(String(refusal), "status -3, step 4, code `PLAN_WIRE_MALFORMED`: stand-in refusal")
    var bare = SoDoor.open_at(MODES, expected_abi=MODES_ABI, workers=30)
    assert_equal(String(bare.refusal(_any_plan())), "status -3, step 0, code ``: ")


def test_an_error_that_cannot_be_read_is_an_error() raises:
    assert_equal(
        _refusal_error(10),
        "PLAN_DOOR_BAD_RETURN: komira_last_error returned DOOR_ERR_NULL_ARG to the probe (out NULL, cap 0)",
    )
    assert_equal(
        _refusal_error(40),
        "PLAN_DOOR_BAD_RETURN: komira_last_error returned DOOR_ERR_NULL_ARG to the fill (cap = the probe's length)",
    )
    assert_equal(
        _refusal_error(20),
        "PLAN_DOOR_LENGTH_MISMATCH: the probe of komira_last_error reported 16 bytes, the fill reported 17",
    )
    assert_equal(
        _refusal_error(200),
        "PLAN_DOOR_BAD_RETURN: komira_last_error_code returned DOOR_ERR_NULL_ARG to the probe (out NULL, cap 0)",
    )


def test_an_ok_that_wrote_no_stream_is_named() raises:
    var text = _refusal_error(1000)
    assert_true(text.startswith("PLAN_DOOR_OUT_NOT_WRITTEN: "), text)


def _stream_error(workers: Int) raises -> String:
    var door = SoDoor.open_at(WRONG_ROW, expected_abi=WRONG_ROW_ABI, workers=workers)
    try:
        _ = door.run(_any_plan())
    except e:
        return String(e)
    return String("a table was read")


def test_a_stream_that_fails_when_read_is_an_error() raises:
    var schema = _stream_error(1)
    assert_true("get_schema failed (rc=22)" in schema, schema)
    var rows = _stream_error(2)
    assert_true("get_next failed (rc=22)" in rows, rows)


def _binding_error(path: String, abi: Int, workers: Int) raises -> String:
    var door = SoDoor.open_at(path, expected_abi=abi, workers=workers)
    try:
        _ = door.arrow_binding("any.arrow")
    except e:
        return String(e)
    return String("a binding was read")


def test_a_path_call_that_breaks_the_protocol_is_an_error() raises:
    assert_equal(
        _binding_error(MODES, MODES_ABI, 1),
        "SO_DOOR_MISSING_CALL: standin/modes.lib has no komira_arrow_binding",
    )
    assert_equal(
        _binding_error(WRONG_ROW, WRONG_ROW_ABI, 3),
        "PLAN_DOOR_BAD_RETURN: komira_arrow_binding returned DOOR_ERR_NULL_ARG to the fill (cap = the probe's length)",
    )
    assert_equal(
        _binding_error(WRONG_ROW, WRONG_ROW_ABI, 4),
        "PLAN_DOOR_LENGTH_MISMATCH: the probe of komira_arrow_binding reported 15 bytes, the fill reported 16",
    )


def test_the_refusing_stand_in_refuses_plans_and_paths() raises:
    var door = open_door(WRONG_REFUSALS)
    var want = "status -3, step 2, code `WRONG_REFUSAL`: WRONG_REFUSAL: everything is refused"
    assert_equal(String(door.refusal(_any_plan())), want)
    assert_equal(String(door.arrow_binding_refusal("any")), want)
    assert_equal(String(door.orc_binding_refusal("any")), want)
    assert_equal(String(door.parquet_source_refusal("any", 0)), want)


def _needs_an_answer(library: Int) raises:
    var door = open_door(library)
    _ = door.arrow_binding("any")


def _needs_a_refusal(library: Int) raises:
    var door = open_door(library)
    _ = door.arrow_binding_refusal("any")


def _reads_nothing(library: Int) raises:
    pass


def _always_fails(library: Int) raises:
    raise Error("fails")


def _unheld(names: List[String], checks: List[Check]) -> String:
    try:
        require_each_fails(names, checks)
    except e:
        return String(e)
    return String("held")


def test_a_check_that_passes_on_a_wrong_library_is_named() raises:
    var names: List[String] = [String("answer"), String("refusal"), String("nothing"), String("fails")]
    var checks = List[Check]()
    checks.append(_needs_an_answer)
    checks.append(_needs_a_refusal)
    checks.append(_reads_nothing)
    checks.append(_always_fails)
    assert_equal(
        _unheld(names, checks),
        "passed on a wrong library: answer (wrong answers) refusal (wrong refusals)"
        " nothing (wrong answers) nothing (wrong refusals)",
    )
    var one = List[Check]()
    one.append(_always_fails)
    assert_equal(_unheld([String("fails")], one), "held")
    assert_equal(_unheld(names, one), "4 names for 1 checks: name each check, at least one")
    assert_equal(
        _unheld(List[String](), List[Check]()), "0 names for 0 checks: name each check, at least one"
    )


def test_each_status_has_a_name() raises:
    assert_equal(code_name(0), "DOOR_OK")
    assert_equal(code_name(-1), "DOOR_ERR_NULL_CTX")
    assert_equal(code_name(-2), "DOOR_ERR_NULL_ARG")
    assert_equal(code_name(-3), "DOOR_ERR_ENGINE")
    assert_equal(code_name(-4), "DOOR_ERR_BUFFER_TOO_SMALL")
    assert_equal(code_name(-9), "unknown code -9")


def _hex_error(text: String) -> String:
    try:
        _ = plan_from_hex(text)
    except e:
        return String(e)
    return String("read")


def test_plan_hex_is_read_or_refused() raises:
    var plan = plan_from_hex("08 0a\r\n\tFf\n")
    assert_equal(len(plan), 3)
    assert_equal(Int(plan[0]), 8)
    assert_equal(Int(plan[1]), 10)
    assert_equal(Int(plan[2]), 255)
    assert_equal(_hex_error("0g"), "SO_DOOR_PLAN_NOT_HEX: byte 103 at offset 1 is no hex digit")
    assert_equal(_hex_error("080"), "SO_DOOR_PLAN_NOT_HEX: 3 hex digit(s); a plan is an even count, at least 2")
    assert_equal(_hex_error(" \n"), "SO_DOOR_PLAN_NOT_HEX: 0 hex digit(s); a plan is an even count, at least 2")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
