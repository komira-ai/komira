# =============================================================================
# The shell's libkomira loader, against stand-in libraries
# =============================================================================
#
# Covers `sql_shell._libkomira` and `SqlShell`'s construction and plan runs
# against komira's stand-in libraries (src/komira/tests/standin, staged at
# `standin/<name>.lib`): the checks made before a library is used, and every
# way a refusal of komira_plan_stream is read. The `modes` stand-in answers by
# the context word, which is the worker count the shell asks for (its header
# lists the digits).
#
# What each test proves:
#   * test_a_missing_library_is_not_loaded: a path with no file is
#     LIBKOMIRA_NOT_LOADED, naming the path and the loader's own message.
#   * test_a_library_without_the_version_call_is_refused: a library with no
#     komira_abi_version is LIBKOMIRA_VERSION_UNSUPPORTED, exact message.
#   * test_an_older_major_is_refused: a 1.18 library is refused by its major,
#     naming both versions.
#   * test_a_library_missing_a_call_is_refused: a 2.0 library with only
#     komira_abi_version and komira_ctx_new lacks komira_ctx_new_with_options,
#     named in the message.
#   * test_the_abi_versions_the_shell_takes: 2.0 and later 2.x are taken;
#     1.18, 3.0 and a negative version are refused, each with its message.
#   * test_a_context_that_does_not_start: a NULL context is
#     LIBKOMIRA_CONTEXT_NOT_CREATED, naming the workers and the budget.
#   * test_a_refusal_names_its_step: each step number the library reports
#     reads as its name, an unknown one as no step, and the message is the
#     library's text unchanged.
#   * test_a_last_error_that_cannot_be_read: a first call that fails, a
#     length that changes between the calls, a second call that fails and an
#     empty text each give a message naming komira_plan_stream and its status.
#   * test_a_stream_that_cannot_be_read: KOMIRA_OK with a released stream is
#     RESULT_NOT_READ, with no step.
from std.ffi import OwnedDLHandle
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from sql_shell import ShellPlan, ShellRefusal, SqlShell
from sql_shell._libkomira import check_abi_version, open_libkomira

comptime _MODES = "standin/modes.lib"


def _open_refusal(path: String) -> String:
    try:
        _ = open_libkomira(path)
    except e:
        return String(e)
    return path + " was not refused"


def _shell_refusal(path: String, workers: Int) -> String:
    try:
        _ = SqlShell(path, workers)
    except e:
        return String(e)
    return path + " opened a shell"


def _run_refusal(workers: Int) raises -> ShellRefusal:
    """The refusal of a plan run on the `modes` stand-in whose context word
    is `workers`."""
    var shell = SqlShell(_MODES, workers)
    try:
        _ = shell.run_plan(ShellPlan([UInt8(1), UInt8(2)], False))
    except e:
        return e^
    raise Error("the stand-in answered for " + String(workers))


def test_a_missing_library_is_not_loaded() raises:
    var path = String("standin/absent.lib")
    var loader = String("")
    try:
        _ = OwnedDLHandle(path)
    except le:
        loader = String(le)
    var want = "LIBKOMIRA_NOT_LOADED: cannot open libkomira at " + path + ": " + loader
    assert_equal(_open_refusal(path), want)
    assert_equal(_shell_refusal(path, 0), want)


def test_a_library_without_the_version_call_is_refused() raises:
    assert_equal(
        _open_refusal("standin/not_komira.lib"),
        "LIBKOMIRA_VERSION_UNSUPPORTED: the library at standin/not_komira.lib"
        " has no komira_abi_version, so it is not libkomira",
    )


def test_an_older_major_is_refused() raises:
    assert_equal(
        _open_refusal("standin/old_abi.lib"),
        "LIBKOMIRA_VERSION_UNSUPPORTED: libkomira at standin/old_abi.lib has"
        " ABI version 1.18; the SQL shell needs 2.0 or a later 2.x",
    )


def test_a_library_missing_a_call_is_refused() raises:
    assert_equal(
        _open_refusal("standin/partial.lib"),
        "LIBKOMIRA_VERSION_UNSUPPORTED: libkomira at standin/partial.lib has"
        " ABI version 2.0 and no symbol komira_ctx_new_with_options",
    )
    var lib = open_libkomira(_MODES)
    assert_equal(lib.version, 2000)
    assert_equal(lib.path, String(_MODES))


def _version_refusal(version: Int) -> String:
    try:
        check_abi_version("lib.so", version)
    except e:
        return String(e)
    return String("")


def test_the_abi_versions_the_shell_takes() raises:
    assert_equal(_version_refusal(2000), "")
    assert_equal(_version_refusal(2012), "")
    assert_equal(
        _version_refusal(1018),
        "LIBKOMIRA_VERSION_UNSUPPORTED: libkomira at lib.so has ABI version"
        " 1.18; the SQL shell needs 2.0 or a later 2.x",
    )
    assert_equal(
        _version_refusal(3000),
        "LIBKOMIRA_VERSION_UNSUPPORTED: libkomira at lib.so has ABI version"
        " 3.0; the SQL shell needs 2.0 or a later 2.x",
    )
    assert_equal(
        _version_refusal(-1),
        "LIBKOMIRA_VERSION_UNSUPPORTED: libkomira at lib.so reports ABI"
        " version -1, which is not major * 1000 + minor",
    )


def test_a_context_that_does_not_start() raises:
    assert_equal(
        _shell_refusal(_MODES, 999),
        "LIBKOMIRA_CONTEXT_NOT_CREATED: komira_ctx_new_with_options returned"
        " NULL for 999 workers and a budget of 0 bytes",
    )


def test_a_refusal_names_its_step() raises:
    var names = ["parse", "bind", "optimize", "lower", "execute"]
    for step in range(1, 6):
        var r = _run_refusal(step)
        assert_equal(r.step, String(names[step - 1]))
        assert_equal(r.message, "stand-in refusal")
        assert_false(Bool(r.position), "a library refusal with a place")
    var unknown = _run_refusal(7)
    assert_equal(unknown.step, String(""))
    assert_equal(unknown.message, "stand-in refusal")


def test_a_last_error_that_cannot_be_read() raises:
    var lead = String("komira_plan_stream failed with status -3")
    var first = _run_refusal(13)
    assert_equal(first.step, "optimize")
    assert_equal(
        first.message,
        lead + "; its last error could not be read: komira_last_error returned status -2",
    )
    assert_equal(
        _run_refusal(23).message,
        lead + "; its last error could not be read: komira_last_error changed"
        " its length between the two calls",
    )
    assert_equal(
        _run_refusal(43).message,
        lead + "; its last error could not be read: komira_last_error returned"
        " status -2 for a buffer of its own length",
    )
    assert_equal(_run_refusal(33).message, lead + " and no message")


def test_a_stream_that_cannot_be_read() raises:
    var r = _run_refusal(1003)
    assert_equal(r.step, String(""))
    assert_true(
        r.message.startswith("RESULT_NOT_READ: the result could not be read: "),
        r.message,
    )


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_missing_library_is_not_loaded]()
    suite.test[test_a_library_without_the_version_call_is_refused]()
    suite.test[test_an_older_major_is_refused]()
    suite.test[test_a_library_missing_a_call_is_refused]()
    suite.test[test_the_abi_versions_the_shell_takes]()
    suite.test[test_a_context_that_does_not_start]()
    suite.test[test_a_refusal_names_its_step]()
    suite.test[test_a_last_error_that_cannot_be_read]()
    suite.test[test_a_stream_that_cannot_be_read]()
    suite^.run()
