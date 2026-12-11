# =============================================================================
# cli_flags/tests/test_repeated_flags.mojo — flags given more than once.
# =============================================================================
#
# Holds that a repeatable flag keeps every value in the order given, in both
# forms and between other flags, for strings, integers and unsigned integers;
# that a repeatable flag not given reads as its default alone, and that given
# values replace the default; and that a flag that is not repeatable, a
# switch included, is refused the second time by name.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from cli_flags import CliError, CliErrorKind, Command, Flag, Parsed


def _cmd() -> Command:
    return (
        Command("prog")
        .flag(Flag.string("label", "A label").repeatable())
        .flag(Flag.integer("offset", "An offset").repeatable())
        .flag(Flag.unsigned("port", "A port").repeatable())
        .flag(Flag.string("zone", "A zone").repeatable().default("main"))
        .flag(Flag.string("a", "Once"))
        .flag(Flag.switch("json", "Once"))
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


def _assert_strings(got: List[String], want: List[String]) raises:
    assert_equal(len(got), len(want), "count of values")
    for i in range(len(want)):
        assert_equal(got[i], want[i])


def test_a_repeated_flag_keeps_every_value_in_order() raises:
    var p = _ok(
        ["--label", "b", "--json", "--label=a", "--a", "x", "--label", "c"]
    )
    _assert_strings(p.strings("label"), ["b", "a", "c"])
    # The other flags between them are read as usual.
    assert_equal(p.string("a"), "x")
    assert_true(p.switch("json"))
    # The same value twice is kept twice.
    _assert_strings(_ok(["--label=b", "--label=b"]).strings("label"), ["b", "b"])


def test_repeated_numbers_keep_every_value_in_order() raises:
    var p = _ok(
        ["--offset", "3", "--port=80", "--offset=-1", "--port", "443", "--offset", "0"]
    )
    var offsets = p.integers("offset")
    assert_equal(len(offsets), 3)
    assert_equal(offsets[0], 3)
    assert_equal(offsets[1], -1)
    assert_equal(offsets[2], 0)
    var ports = p.unsigneds("port")
    assert_equal(len(ports), 2)
    assert_equal(ports[0], 80)
    assert_equal(ports[1], 443)
    # The single accessors read the first value.
    assert_equal(p.integer("offset"), 3)
    assert_equal(p.unsigned("port"), 80)
    assert_equal(_ok(["--label", "b", "--label", "c"]).string("label"), "b")


def test_a_repeatable_flag_not_given_has_its_default_or_nothing() raises:
    var p = _ok(List[String]())
    _assert_strings(p.strings("zone"), ["main"])
    _assert_strings(p.strings("label"), List[String]())
    assert_equal(len(p.integers("offset")), 0)
    assert_equal(len(p.unsigneds("port")), 0)
    # Given values replace the default; it is not kept beside them.
    _assert_strings(
        _ok(["--zone", "east", "--zone=west"]).strings("zone"), ["east", "west"]
    )


def test_a_flag_that_is_not_repeatable_is_refused_the_second_time() raises:
    var e = _refused(["--a", "x", "--a=y"])
    assert_true(e.kind == CliErrorKind.GIVEN_TWICE)
    assert_equal(e.argument, "--a")
    assert_equal(e.exit_status, 2)
    assert_equal(
        e.text,
        "error: the argument '--a <A>' cannot be used multiple times\n\n"
        "Usage: prog [OPTIONS]\n\n"
        "For more information, try '--help'.\n",
    )
    var same = _refused(["--a=x", "--a=x"])
    assert_true(same.kind == CliErrorKind.GIVEN_TWICE)
    var switch = _refused(["--json", "--label", "b", "--json"])
    assert_true(switch.kind == CliErrorKind.GIVEN_TWICE)
    assert_equal(switch.argument, "--json")
    assert_equal(
        switch.text,
        "error: the argument '--json' cannot be used multiple times\n\n"
        "Usage: prog [OPTIONS]\n\n"
        "For more information, try '--help'.\n",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
