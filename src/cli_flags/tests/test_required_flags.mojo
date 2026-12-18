# =============================================================================
# cli_flags/tests/test_required_flags.mojo — required, requiring and
# conflicting flags.
# =============================================================================
#
# Holds that a missing required flag is refused by name, with exit status 2,
# in the exact text `clap` writes, and that every missing one is listed in
# the order declared; that a required switch and a hidden required flag are
# refused the same way, the hidden one left out of the usage; that a flag
# that requires another is refused without it, one way only, and that a
# default does not stand in for it; that two conflicting flags are refused
# whichever declared the conflict, the later one named first; and that a
# conflict is reported before a missing flag.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from cli_flags import CliError, CliErrorKind, Command, Flag, Parsed


def _cmd() -> Command:
    return (
        Command("prog")
        .flag(Flag.string("server", "The server").value("URL").required())
        .flag(Flag.string("token", "A token"))
        .flag(Flag.string("cert", "A certificate").requires("key"))
        .flag(Flag.string("key", "A key"))
        .flag(Flag.switch("json", "JSON").conflicts_with("text"))
        .flag(Flag.switch("text", "Text"))
    )


def _refused(cmd: Command, var args: List[String]) raises -> CliError:
    """The error `parse` raises for `args`; fails if it accepts them."""
    try:
        _ = cmd.parse(args)
    except e:
        return e^
    raise Error("the command line was accepted")


def test_a_missing_required_flag_is_refused_by_name() raises:
    var e = _refused(_cmd(), ["--token", "t"])
    assert_true(e.kind == CliErrorKind.MISSING_REQUIRED)
    assert_equal(e.argument, "--server")
    assert_equal(e.exit_status, 2)
    assert_equal(
        e.text,
        "error: the following required arguments were not provided:\n"
        "  --server <URL>\n\n"
        "Usage: prog [OPTIONS] --server <URL>\n\n"
        "For more information, try '--help'.\n",
    )
    # Given in either form, it is read.
    assert_equal(_cmd().parse(["--server", "s"]).string("server"), "s")
    assert_equal(_cmd().parse(["--server=s"]).string("server"), "s")


def test_every_missing_required_flag_is_listed_in_declared_order() raises:
    var cmd = (
        Command("prog")
        .flag(Flag.string("b", "").required())
        .flag(Flag.string("a", "").required())
        .flag(Flag.switch("force", "").required())
    )
    var e = _refused(cmd, ["--a", "x"])
    assert_equal(e.argument, "--b")
    assert_equal(
        e.text,
        "error: the following required arguments were not provided:\n"
        "  --b <B>\n"
        "  --force\n\n"
        "Usage: prog [OPTIONS] --b <B> --a <A> --force\n\n"
        "For more information, try '--help'.\n",
    )
    var none = _refused(cmd, List[String]())
    assert_equal(none.argument, "--b")
    assert_true(none.text.startswith(
        "error: the following required arguments were not provided:\n"
        "  --b <B>\n  --a <A>\n  --force\n\n"
    ))


def test_a_hidden_required_flag_is_refused_but_not_shown_in_the_usage() raises:
    var cmd = Command("prog").flag(Flag.string("secret", "").hidden().required())
    var e = _refused(cmd, List[String]())
    assert_true(e.kind == CliErrorKind.MISSING_REQUIRED)
    assert_equal(
        e.text,
        "error: the following required arguments were not provided:\n"
        "  --secret <SECRET>\n\n"
        "Usage: prog [OPTIONS]\n\n"
        "For more information, try '--help'.\n",
    )


def test_a_flag_that_requires_another_is_refused_without_it() raises:
    var e = _refused(_cmd(), ["--server", "s", "--cert", "c"])
    assert_true(e.kind == CliErrorKind.MISSING_REQUIRED)
    assert_equal(e.argument, "--key")
    assert_equal(
        e.text,
        "error: the following required arguments were not provided:\n"
        "  --key <KEY>\n\n"
        "Usage: prog [OPTIONS] --server <URL>\n\n"
        "For more information, try '--help'.\n",
    )
    var both = _cmd().parse(["--server", "s", "--key", "k", "--cert", "c"])
    assert_equal(both.string("cert"), "c")
    # The rule runs one way: the key alone is fine.
    assert_equal(_cmd().parse(["--server", "s", "--key", "k"]).string("key"), "k")


def test_a_default_does_not_stand_in_for_a_required_flag() raises:
    var cmd = (
        Command("prog")
        .flag(Flag.string("cert", "").requires("key"))
        .flag(Flag.string("key", "").default("default.pem"))
    )
    var e = _refused(cmd, ["--cert", "c"])
    assert_true(e.kind == CliErrorKind.MISSING_REQUIRED)
    assert_equal(e.argument, "--key")
    assert_equal(cmd.parse(List[String]()).string("key"), "default.pem")


def test_conflicting_flags_are_refused_the_later_named_first() raises:
    var e = _refused(_cmd(), ["--server", "s", "--json", "--text"])
    assert_true(e.kind == CliErrorKind.CONFLICT)
    assert_equal(e.argument, "--text")
    assert_equal(e.exit_status, 2)
    assert_equal(
        e.text,
        "error: the argument '--text' cannot be used with '--json'\n\n"
        "Usage: prog [OPTIONS] --server <URL>\n\n"
        "For more information, try '--help'.\n",
    )
    # Declared on `--json` only, the rule holds the other way round too.
    var reversed = _refused(_cmd(), ["--text", "--server", "s", "--json"])
    assert_true(reversed.kind == CliErrorKind.CONFLICT)
    assert_equal(reversed.argument, "--json")
    assert_true(reversed.text.startswith(
        "error: the argument '--json' cannot be used with '--text'\n"
    ))
    # Each alone is fine.
    assert_true(_cmd().parse(["--server", "s", "--json"]).switch("json"))
    assert_true(_cmd().parse(["--server", "s", "--text"]).switch("text"))


def test_a_conflict_with_a_valued_flag_names_both_with_their_values() raises:
    var cmd = (
        Command("prog")
        .flag(Flag.string("file", "").conflicts_with("url"))
        .flag(Flag.string("url", "").value("URL"))
    )
    var e = _refused(cmd, ["--url", "u", "--file", "f"])
    assert_equal(
        e.text,
        "error: the argument '--file <FILE>' cannot be used with '--url <URL>'\n\n"
        "Usage: prog [OPTIONS]\n\n"
        "For more information, try '--help'.\n",
    )


def test_a_conflict_is_reported_before_a_missing_flag() raises:
    var e = _refused(_cmd(), ["--json", "--text"])
    assert_true(e.kind == CliErrorKind.CONFLICT)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
