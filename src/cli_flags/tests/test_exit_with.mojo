# =============================================================================
# cli_flags/tests/test_exit_with.mojo — `exit_with` in a real process.
# =============================================================================
#
# `exit_with` ends the process, so it runs in a child: this test binary
# starts itself again (its own `argv()[0]`) with a marker argument, and its
# `main` then parses the arguments after the marker as a small program does
# (`parse`, and `exit_with` on any `CliError`). The parent reads the child's
# standard output, standard error and exit status through `supervisor`.
#
# Holds that a refused command line prints its text to standard error alone
# and exits 2; that `--help` and `--version` print to standard output alone
# and exit 0; that a program's own misuse prints to standard error and exits
# 1; and that a command line that parses does not reach `exit_with`.
# =============================================================================

from std.sys import argv
from std.testing import TestSuite, assert_equal, assert_true

from cli_flags import Command, Flag, exit_with
from supervisor import ChildSpec, Supervisor

comptime _CHILD = "--cli-flags-exit-with-child"
"""The marker that makes this binary run as the child program."""
comptime _MISUSE = "misuse"
"""After the marker: run a program whose declaration is wrong."""


def _program() -> Command:
    return (
        Command("store", "Serves the store")
        .with_version("1.2.0")
        .flag(Flag.switch("json", "Log as JSON"))
    )


def _misdeclared() -> Command:
    return Command("store").flag(Flag.switch("a", "")).flag(Flag.switch("a", ""))


def _child(args: List[String]):
    """The child program: parse `args`, and hand any error to `exit_with`."""
    var program = _misdeclared() if (
        len(args) > 0 and args[0] == _MISUSE
    ) else _program()
    try:
        _ = program.parse(args)
    except e:
        exit_with(e)
    print("parsed")


@fieldwise_init
struct _Run(Movable):
    var stdout: String
    var stderr: String
    var exit_code: Int
    var signal: Int


def _run(var args: List[String]) raises -> _Run:
    """Run this binary as the child program with `args`; wait for its end."""
    var spec = ChildSpec(String(argv()[0]))
    spec.with_arg(String(_CHILD))
    for i in range(len(args)):
        spec.with_arg(args[i])
    var sup = Supervisor()
    assert_true(sup.spawn(spec) > 0, "the child did not start")
    var out = sup.drain_pipe(sup.stdout_fd())
    var err = sup.drain_pipe(sup.stderr_fd())
    var info = sup.wait_exit()
    sup.close()
    return _Run(out^, err^, Int(info.exit_code), Int(info.signal))


def test_a_refused_command_line_goes_to_stderr_with_status_2() raises:
    var r = _run(["--jsno"])
    assert_equal(r.exit_code, 2)
    assert_equal(r.signal, -1)
    assert_equal(r.stdout, "")
    assert_equal(
        r.stderr,
        "error: unexpected argument '--jsno' found\n\n"
        "Usage: store [OPTIONS]\n\n"
        "For more information, try '--help'.\n",
    )


def test_the_help_goes_to_stdout_with_status_0() raises:
    var r = _run(["--help"])
    assert_equal(r.exit_code, 0)
    assert_equal(r.stderr, "")
    assert_equal(r.stdout, _program().help())
    assert_true(r.stdout.startswith("Serves the store\n\nUsage: store [OPTIONS]\n"))


def test_the_version_goes_to_stdout_with_status_0() raises:
    var r = _run(["-V"])
    assert_equal(r.exit_code, 0)
    assert_equal(r.stderr, "")
    assert_equal(r.stdout, "store 1.2.0\n")


def test_a_misuse_goes_to_stderr_with_status_1() raises:
    var r = _run([String(_MISUSE)])
    assert_equal(r.exit_code, 1)
    assert_equal(r.stdout, "")
    assert_equal(r.stderr, "error: 'store' declares '--a' twice\n")


def test_a_command_line_that_parses_does_not_exit() raises:
    var r = _run(["--json"])
    assert_equal(r.exit_code, 0)
    assert_equal(r.stderr, "")
    assert_equal(r.stdout, "parsed\n")


def main() raises:
    var args = argv()
    if len(args) > 1 and String(args[1]) == _CHILD:
        var rest = List[String]()
        for i in range(2, len(args)):
            rest.append(String(args[i]))
        _child(rest)
        return
    TestSuite.discover_tests[__functions_in_module()]().run()
