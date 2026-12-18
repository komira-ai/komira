# =============================================================================
# cli_flags/tests/test_unknown_flags.mojo — arguments that are no flag.
# =============================================================================
#
# Holds that an unknown flag is refused with exit status 2, for standard
# error, naming the flag as typed (without any `=value`), in the exact text
# `clap` writes; that the first unknown argument is the one named, after
# valid flags too; that a single-dash form, `--` alone and a word on a
# command without subcommands are unknown arguments; that a hidden flag is
# known; and that the arguments are read left to right, so an unknown flag
# before `--help` is refused and one after it is never reached.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from cli_flags import CliError, CliErrorKind, Command, Flag, output_fd


def _cmd() -> Command:
    return (
        Command("prog")
        .flag(Flag.string("a", "A string"))
        .flag(Flag.switch("secret", "Not shown").hidden())
    )


def _refused(var args: List[String]) raises -> CliError:
    """The error `parse` raises for `args`; fails if it accepts them."""
    try:
        _ = _cmd().parse(args)
    except e:
        return e^
    raise Error("the command line was accepted")


def _unexpected(word: String) -> String:
    return String(
        "error: unexpected argument '",
        word,
        "' found\n\nUsage: prog [OPTIONS]\n\nFor more information, try '--help'.\n",
    )


def test_an_unknown_flag_exits_2_with_its_name() raises:
    var e = _refused(["--bogus"])
    assert_true(e.kind == CliErrorKind.UNKNOWN_ARGUMENT)
    assert_equal(e.exit_status, 2)
    assert_equal(e.argument, "--bogus")
    assert_equal(e.text, _unexpected("--bogus"))
    assert_equal(String(e), e.text)
    assert_false(e.to_stdout())
    assert_equal(output_fd(e), 2)


def test_an_unknown_flag_with_a_value_is_named_without_it() raises:
    var e = _refused(["--bogus=1"])
    assert_true(e.kind == CliErrorKind.UNKNOWN_ARGUMENT)
    assert_equal(e.argument, "--bogus")
    assert_equal(e.text, _unexpected("--bogus"))


def test_the_first_unknown_argument_is_named() raises:
    var e = _refused(["--a", "x", "--one", "--two"])
    assert_equal(e.argument, "--one")
    assert_equal(e.exit_status, 2)
    # A flag's name is matched whole: a prefix of a flag is unknown.
    assert_equal(_refused(["--secre"]).argument, "--secre")
    assert_equal(_refused(["--A=x"]).argument, "--A")


def test_other_forms_are_unknown_arguments() raises:
    var words: List[String] = ["-x", "-a", "-", "--", "extra", "help", "-help"]
    for i in range(len(words)):
        var e = _refused([words[i]])
        assert_true(e.kind == CliErrorKind.UNKNOWN_ARGUMENT, words[i])
        assert_equal(e.argument, words[i])
        assert_equal(e.exit_status, 2)
        assert_equal(e.text, _unexpected(words[i]))


def test_a_hidden_flag_is_known() raises:
    assert_true(_cmd().parse(["--secret"]).switch("secret"))


def test_arguments_are_read_left_to_right() raises:
    var refused = _refused(["--bogus", "--help"])
    assert_true(refused.kind == CliErrorKind.UNKNOWN_ARGUMENT)
    var helped = _refused(["--help", "--bogus"])
    assert_true(helped.kind == CliErrorKind.HELP)
    assert_equal(helped.exit_status, 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
