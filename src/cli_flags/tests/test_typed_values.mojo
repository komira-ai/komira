# =============================================================================
# cli_flags/tests/test_typed_values.mojo — values read as their kind.
# =============================================================================
#
# Holds that signed and unsigned integers are read at both ends of their
# range and refused one past each, with Rust's reason in `clap`'s text; that
# each malformed number gives the reason Rust gives (an empty text, a sign
# alone, a `-` on an unsigned value, a stray character, an overflow found
# before a later stray character); that a choice accepts its words exactly
# and lists them when it refuses one; that defaults are read as their kind;
# that `has` and `given` tell a given value from a default and from none;
# and that `value_error` writes a program's own refusal as the parser writes
# one, exit status 2.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from cli_flags import CliError, CliErrorKind, Command, Flag, Parsed


def _cmd() -> Command:
    var modes: List[String] = ["fast", "safe"]
    return (
        Command("prog")
        .flag(Flag.integer("n", "A signed number"))
        .flag(Flag.unsigned("u", "An unsigned number"))
        .flag(Flag.choice("mode", "A mode", modes^))
        .flag(Flag.integer("level", "").default("-1"))
        .flag(Flag.unsigned("retries", "").default("3"))
        .flag(Flag.string("wait", "").value("DURATION").default("30s"))
        .flag(Flag.string("name", ""))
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


def _assert_reason(arg: String, flag: String, value: String, reason: String) raises:
    """`arg` (a `--flag=value` argument) is refused with `reason`."""
    var e = _refused([arg])
    assert_true(e.kind == CliErrorKind.INVALID_VALUE, arg)
    assert_equal(e.argument, flag, arg)
    assert_equal(e.exit_status, 2, arg)
    assert_equal(
        e.text,
        String(
            "error: invalid value '",
            value,
            "' for '",
            flag,
            " <",
            String(flag[byte=2:]).upper(),
            ">': ",
            reason,
            "\n\nFor more information, try '--help'.\n",
        ),
        arg,
    )


comptime _EMPTY = "cannot parse integer from empty string"
comptime _DIGIT = "invalid digit found in string"
comptime _LARGE = "number too large to fit in target type"
comptime _SMALL = "number too small to fit in target type"


def test_signed_integers_at_the_ends_of_their_range() raises:
    assert_equal(_ok(["--n=9223372036854775807"]).integer("n"), Int64.MAX)
    assert_equal(_ok(["--n=-9223372036854775808"]).integer("n"), Int64.MIN)
    assert_equal(_ok(["--n=+5"]).integer("n"), 5)
    assert_equal(_ok(["--n", "0"]).integer("n"), 0)
    assert_equal(_ok(["--n=-0"]).integer("n"), 0)
    assert_equal(_ok(["--n=007"]).integer("n"), 7)
    _assert_reason("--n=9223372036854775808", "--n", "9223372036854775808", _LARGE)
    _assert_reason("--n=-9223372036854775809", "--n", "-9223372036854775809", _SMALL)
    _assert_reason("--n=92233720368547758070", "--n", "92233720368547758070", _LARGE)
    _assert_reason("--n=-92233720368547758080", "--n", "-92233720368547758080", _SMALL)


def test_unsigned_integers_at_the_ends_of_their_range() raises:
    assert_equal(_ok(["--u=18446744073709551615"]).unsigned("u"), UInt64.MAX)
    assert_equal(_ok(["--u=0"]).unsigned("u"), 0)
    assert_equal(_ok(["--u=+7"]).unsigned("u"), 7)
    _assert_reason("--u=18446744073709551616", "--u", "18446744073709551616", _LARGE)
    _assert_reason("--u=184467440737095516150", "--u", "184467440737095516150", _LARGE)


def test_each_malformed_number_gives_the_rust_reason() raises:
    _assert_reason("--n=", "--n", "", _EMPTY)
    _assert_reason("--n=-", "--n", "-", _DIGIT)
    _assert_reason("--n=+", "--n", "+", _DIGIT)
    _assert_reason("--n=1x", "--n", "1x", _DIGIT)
    _assert_reason("--n= 1", "--n", " 1", _DIGIT)
    _assert_reason("--n=1.5", "--n", "1.5", _DIGIT)
    _assert_reason("--n=--1", "--n", "--1", _DIGIT)
    _assert_reason("--n=99999999999999999999x", "--n", "99999999999999999999x", _LARGE)
    _assert_reason("--u=", "--u", "", _EMPTY)
    _assert_reason("--u=+", "--u", "+", _DIGIT)
    _assert_reason("--u=-1", "--u", "-1", _DIGIT)
    _assert_reason("--u=-", "--u", "-", _DIGIT)
    _assert_reason("--u=0x10", "--u", "0x10", _DIGIT)
    _assert_reason("--u=99999999999999999999x", "--u", "99999999999999999999x", _LARGE)


def test_a_choice_accepts_its_words_exactly() raises:
    assert_equal(_ok(["--mode", "safe"]).string("mode"), "safe")
    var e = _refused(["--mode", "slow"])
    assert_true(e.kind == CliErrorKind.INVALID_VALUE)
    assert_equal(e.argument, "--mode")
    assert_equal(e.exit_status, 2)
    assert_equal(
        e.text,
        "error: invalid value 'slow' for '--mode <MODE>'\n"
        "  [possible values: fast, safe]\n\n"
        "For more information, try '--help'.\n",
    )
    assert_true(_refused(["--mode=FAST"]).kind == CliErrorKind.INVALID_VALUE)
    assert_true(_refused(["--mode="]).kind == CliErrorKind.INVALID_VALUE)
    # The words of a choice are read through `strings` too.
    assert_equal(len(_ok(["--mode=fast"]).strings("mode")), 1)


def test_defaults_are_read_as_their_kind() raises:
    var p = _ok(List[String]())
    assert_equal(p.integer("level"), -1)
    assert_equal(p.unsigned("retries"), 3)
    assert_equal(p.string("wait"), "30s")
    var given = _ok(["--level", "4", "--retries=0"])
    assert_equal(given.integer("level"), 4)
    assert_equal(given.unsigned("retries"), 0)


def test_has_and_given_tell_a_value_from_a_default_and_from_none() raises:
    var p = _ok(["--name", "x"])
    assert_true(p.given("name"))
    assert_true(p.has("name"))
    assert_false(p.given("wait"))
    assert_true(p.has("wait"))
    assert_false(p.given("n"))
    assert_false(p.has("n"))


def test_value_error_writes_the_programs_refusal_as_the_parser_does() raises:
    var p = _ok(["--wait", "90x"])
    var e = p.value_error("wait", "is not a duration such as 90s or 15m")
    assert_true(e.kind == CliErrorKind.INVALID_VALUE)
    assert_equal(e.argument, "--wait")
    assert_equal(e.exit_status, 2)
    assert_equal(
        e.text,
        "error: invalid value '90x' for '--wait <DURATION>': "
        "is not a duration such as 90s or 15m\n\n"
        "For more information, try '--help'.\n",
    )
    # Of a default, it names the default.
    assert_true(
        _ok(List[String]())
        .value_error("wait", "no")
        .text.startswith("error: invalid value '30s' for '--wait <DURATION>': no\n")
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
