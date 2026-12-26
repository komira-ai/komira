# =============================================================================
# test_iceberg_write_runner_program.mojo — the built iceberg_write_runner
#   program: its exit status and what it prints.
# =============================================================================
#
# A standalone test (src/iceberg_catalog/BUCK): the program is its data, and
# depends on the library, so a welded test that ran it would wait for itself.
# What the tables hold is test_iceberg_readback_tables's.
#
#   * test_a_run_exits_0_and_prints_nothing: with `--out-dir <dir>` both
#     outputs are empty, and the tables are in `<dir>`.
#   * test_an_error_exits_1_and_is_the_last_line_of_stderr: without the flag
#     the program ends with status 1, no stdout, and the runtime's report of
#     the error. (The runtime may print a line about stack traces before it,
#     by its environment, so only the last line is compared.)
# =============================================================================

from std.os.path import exists
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from runtime_paths import data_path, test_tmpdir
from supervisor import ChildSpec, RunOutput, run_with_timeout


def _run(*args: String) raises -> RunOutput:
    """Run the program to its end. The limit only stops a program that
    hangs."""
    var spec = ChildSpec(data_path("runner/bin/iceberg_write_runner"))
    for arg in args:
        spec.with_arg(String(arg))
    var ran = run_with_timeout(spec^, 600_000, 1 << 20)
    assert_false(ran.timed_out)
    return ran^


def test_a_run_exits_0_and_prints_nothing() raises:
    var out = test_tmpdir() + "/out"
    var ran = _run("--out-dir", out)
    assert_equal(ran.stderr, "")
    assert_equal(ran.stdout, "")
    assert_equal(Int(ran.exit.exit_code), 0)
    for table in ["appended", "overwritten", "emptied"]:
        var file = out + "/db/" + String(table) + "/metadata/v3.metadata.json"
        assert_true(exists(file), file)


def test_an_error_exits_1_and_is_the_last_line_of_stderr() raises:
    var ran = _run("--out-dir")
    assert_equal(Int(ran.exit.exit_code), 1, ran.stderr)
    assert_equal(ran.stdout, "")
    var lines = ran.stderr.split("\n")
    assert_true(len(lines) >= 2, ran.stderr)
    assert_equal(String(lines[len(lines) - 1]), "", ran.stderr)
    assert_equal(
        String(lines[len(lines) - 2]),
        "Unhandled exception caught during execution: iceberg_write_runner:"
        " missing --out-dir <value>",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
