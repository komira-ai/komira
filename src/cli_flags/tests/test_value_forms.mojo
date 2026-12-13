# =============================================================================
# cli_flags/tests/test_value_forms.mojo — `--flag value` and `--flag=value`.
# =============================================================================
#
# Holds that the two forms give a flag the same value, for every kind that
# takes one; that `=` splits at its first occurrence and may give an empty
# value; that a separate value that starts with `-` (and is not `-` alone) is
# a missing value, as in `clap`, while `=` takes any text; that a flag last on
# the line has no value; and that a switch takes none.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from cli_flags import CliError, CliErrorKind, Command, Flag, Parsed


def _cmd() -> Command:
    var modes: List[String] = ["fast", "safe"]
    return (
        Command("prog")
        .flag(Flag.string("a", "A string"))
        .flag(Flag.integer("n", "A signed number"))
        .flag(Flag.unsigned("u", "An unsigned number"))
        .flag(Flag.choice("mode", "A mode", modes^))
        .flag(Flag.switch("json", "A switch"))
    )


def _ok(var args: List[String]) raises -> Parsed:
    return _cmd().parse(args)


def _refused(var args: List[String]) raises -> CliError:
    """The error `parse` raises for `args`; fails if it accepts them."""
    try:
        _ = _cmd().parse(args)
    except e:
        return e^
    raise Error("the command line was accepted")


def test_space_and_equals_forms_give_the_same_value() raises:
    assert_equal(_ok(["--a", "b"]).string("a"), "b")
    assert_equal(_ok(["--a=b"]).string("a"), "b")
    assert_equal(_ok(["--n", "42"]).integer("n"), 42)
    assert_equal(_ok(["--n=42"]).integer("n"), 42)
    assert_equal(_ok(["--u", "7"]).unsigned("u"), 7)
    assert_equal(_ok(["--u=7"]).unsigned("u"), 7)
    assert_equal(_ok(["--mode", "fast"]).string("mode"), "fast")
    assert_equal(_ok(["--mode=fast"]).string("mode"), "fast")
    # Each form beside the other flags reads the same.
    var spaced = _ok(["--json", "--a", "b", "--u", "7"])
    var joined = _ok(["--json", "--a=b", "--u=7"])
    assert_equal(spaced.string("a"), joined.string("a"))
    assert_equal(spaced.unsigned("u"), joined.unsigned("u"))
    assert_equal(spaced.switch("json"), joined.switch("json"))


def test_equals_splits_at_its_first_occurrence() raises:
    assert_equal(_ok(["--a=x=y"]).string("a"), "x=y")
    assert_equal(_ok(["--a="]).string("a"), "")
    assert_equal(_ok(["--a", ""]).string("a"), "")
    assert_equal(_ok(["--a", "x=y"]).string("a"), "x=y")


def test_equals_takes_a_value_that_starts_with_a_dash() raises:
    assert_equal(_ok(["--a=-v"]).string("a"), "-v")
    assert_equal(_ok(["--a=--json"]).string("a"), "--json")
    assert_equal(_ok(["--n=-5"]).integer("n"), -5)
    # `-` alone is a value in either form.
    assert_equal(_ok(["--a", "-"]).string("a"), "-")
    assert_equal(_ok(["--a=-"]).string("a"), "-")


def test_a_separate_value_that_looks_like_a_flag_is_missing() raises:
    var e = _refused(["--a", "--json"])
    assert_true(e.kind == CliErrorKind.MISSING_VALUE)
    assert_equal(e.argument, "--a")
    assert_equal(e.exit_status, 2)
    assert_equal(
        e.text,
        "error: a value is required for '--a <A>' but none was supplied\n\n"
        "For more information, try '--help'.\n",
    )
    var negative = _refused(["--n", "-5"])
    assert_true(negative.kind == CliErrorKind.MISSING_VALUE)
    assert_equal(negative.argument, "--n")
    var short = _refused(["--a", "-v"])
    assert_true(short.kind == CliErrorKind.MISSING_VALUE)


def test_a_flag_last_on_the_line_has_no_value() raises:
    var e = _refused(["--json", "--a"])
    assert_true(e.kind == CliErrorKind.MISSING_VALUE)
    assert_equal(e.argument, "--a")
    var choice = _refused(["--mode"])
    assert_equal(
        choice.text,
        "error: a value is required for '--mode <MODE>' but none was supplied\n"
        "  [possible values: fast, safe]\n\n"
        "For more information, try '--help'.\n",
    )


def test_a_switch_takes_no_value() raises:
    assert_true(_ok(["--json"]).switch("json"))
    assert_false(_ok(List[String]()).switch("json"))
    # The word after a switch is not its value.
    var e = _refused(["--json", "yes"])
    assert_true(e.kind == CliErrorKind.UNKNOWN_ARGUMENT)
    assert_equal(e.argument, "yes")
    var given = _refused(["--json=yes"])
    assert_true(given.kind == CliErrorKind.UNEXPECTED_VALUE)
    assert_equal(given.argument, "--json")
    assert_equal(given.exit_status, 2)
    assert_equal(
        given.text,
        "error: unexpected value 'yes' for '--json' found; no more were expected\n\n"
        "Usage: prog [OPTIONS]\n\n"
        "For more information, try '--help'.\n",
    )
    var empty = _refused(["--json="])
    assert_true(empty.kind == CliErrorKind.UNEXPECTED_VALUE)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
