# =============================================================================
# cli_flags/tests/test_misuse.mojo — a program's own mistakes, and the names
# the package writes.
# =============================================================================
#
# Holds that each wrong declaration is refused as a MISUSE with exit status 1
# and its exact message, before any argument is read and in a subcommand as
# in the program; that a flag named `version` is the program's own only when
# the command has no version; that reading an undeclared flag, a flag through
# another kind's accessor, or a flag with no value is a MISUSE; and that
# every error kind and flag kind writes its name and the exit statuses are 2
# and 1.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from cli_flags import (
    EXIT_MISUSE,
    EXIT_USAGE,
    CliError,
    CliErrorKind,
    Command,
    Flag,
    FlagKind,
    Parsed,
    output_fd,
)


def _misuse_of(cmd: Command, var args: List[String]) raises -> String:
    """The text of the MISUSE `parse` raises; fails on anything else."""
    try:
        _ = cmd.parse(args)
    except e:
        assert_true(e.kind == CliErrorKind.MISUSE, e.text)
        assert_equal(e.exit_status, 1)
        assert_equal(e.argument, "")
        assert_equal(output_fd(e), 2)
        return e.text
    raise Error("the command line was accepted")


def _declared(cmd: Command) raises -> String:
    return _misuse_of(cmd, List[String]())


def test_each_wrong_declaration_is_a_misuse() raises:
    assert_equal(
        _declared(Command("prog").flag(Flag.string("a", "")).flag(Flag.switch("a", ""))),
        "error: 'prog' declares '--a' twice\n",
    )
    assert_equal(
        _declared(Command("prog").flag(Flag.switch("help", ""))),
        "error: 'prog' declares '--help', which the parser owns\n",
    )
    assert_equal(
        _declared(
            Command("prog").with_version("1").flag(Flag.switch("version", ""))
        ),
        "error: 'prog' declares '--version', which the parser owns\n",
    )
    assert_equal(
        _declared(Command("prog").flag(Flag.switch("a", "").conflicts_with("zz"))),
        "error: '--a' of 'prog' names '--zz', which 'prog' does not declare\n",
    )
    assert_equal(
        _declared(Command("prog").flag(Flag.switch("a", "").requires("zz"))),
        "error: '--a' of 'prog' names '--zz', which 'prog' does not declare\n",
    )
    assert_equal(
        _declared(Command("prog").flag(Flag.switch("json", "").default("true"))),
        "error: 'prog' gives the switch '--json' a default\n",
    )
    assert_equal(
        _declared(Command("prog").flag(Flag.integer("n", "").default("x"))),
        "error: 'prog' gives '--n' the default 'x', which its kind refuses\n",
    )
    assert_equal(
        _declared(Command("prog").flag(Flag.unsigned("n", "").default("-1"))),
        "error: 'prog' gives '--n' the default '-1', which its kind refuses\n",
    )
    var modes: List[String] = ["fast"]
    assert_equal(
        _declared(Command("prog").flag(Flag.choice("m", "", modes^).default("slow"))),
        "error: 'prog' gives '--m' the default 'slow', which its kind refuses\n",
    )
    assert_equal(
        _declared(Command("prog").subcommand(Command("a")).subcommand(Command("a"))),
        "error: 'prog' declares the subcommand 'a' twice\n",
    )
    assert_equal(
        _declared(Command("prog").subcommand(Command("help"))),
        "error: 'prog' declares the subcommand 'help', which the parser owns\n",
    )


def test_a_wrong_declaration_is_found_first_and_in_a_subcommand() raises:
    var cmd = Command("prog").subcommand(
        Command("sub").flag(Flag.string("a", "")).flag(Flag.string("a", ""))
    )
    # Found before `--help` or an unknown flag is read, and before the
    # subcommand is reached.
    assert_equal(_misuse_of(cmd, ["--help"]), "error: 'sub' declares '--a' twice\n")
    assert_equal(_misuse_of(cmd, ["--bogus"]), "error: 'sub' declares '--a' twice\n")


def test_a_flag_named_version_is_the_programs_own_without_a_version() raises:
    var p = Command("prog").flag(Flag.switch("version", "")).parse(["--version"])
    assert_true(p.switch("version"))


def _read_misuse(p: Parsed, how: Int) raises -> String:
    """The text of the MISUSE one accessor raises on `p`."""
    try:
        if how == 0:
            _ = p.string("zz")
        elif how == 1:
            _ = p.string("json")
        elif how == 2:
            _ = p.integer("a")
        elif how == 3:
            _ = p.unsigned("n")
        elif how == 4:
            _ = p.switch("a")
        elif how == 5:
            _ = p.strings("n")
        elif how == 6:
            _ = p.integers("a")
        elif how == 7:
            _ = p.unsigneds("a")
        elif how == 8:
            _ = p.string("a")
        elif how == 9:
            _ = p.given("zz")
        elif how == 10:
            _ = p.has("zz")
        else:
            _ = p.value_error("zz", "no")
    except e:
        assert_true(e.kind == CliErrorKind.MISUSE)
        assert_equal(e.exit_status, EXIT_MISUSE)
        return e.text
    raise Error(String("accessor ", how, " did not raise"))


def test_reading_a_flag_wrongly_is_a_misuse() raises:
    var p = (
        Command("prog")
        .flag(Flag.string("a", ""))
        .flag(Flag.integer("n", ""))
        .flag(Flag.switch("json", ""))
        .parse(List[String]())
    )
    var undeclared = "error: the program read '--zz', which it did not declare\n"
    assert_equal(_read_misuse(p, 0), undeclared)
    assert_equal(
        _read_misuse(p, 1),
        "error: the program read the switch flag '--json' with the string accessor\n",
    )
    assert_equal(
        _read_misuse(p, 2),
        "error: the program read the string flag '--a' with the integer accessor\n",
    )
    assert_equal(
        _read_misuse(p, 3),
        "error: the program read the integer flag '--n' with the unsigned accessor\n",
    )
    assert_equal(
        _read_misuse(p, 4),
        "error: the program read the string flag '--a' with the switch accessor\n",
    )
    assert_equal(
        _read_misuse(p, 5),
        "error: the program read the integer flag '--n' with the string accessor\n",
    )
    assert_equal(
        _read_misuse(p, 6),
        "error: the program read the string flag '--a' with the integer accessor\n",
    )
    assert_equal(
        _read_misuse(p, 7),
        "error: the program read the string flag '--a' with the unsigned accessor\n",
    )
    assert_equal(
        _read_misuse(p, 8),
        "error: the program read '--a', which was not given and has no default\n",
    )
    assert_equal(_read_misuse(p, 9), undeclared)
    assert_equal(_read_misuse(p, 10), undeclared)
    assert_equal(_read_misuse(p, 11), undeclared)


def test_every_kind_writes_its_name() raises:
    var kinds: List[CliErrorKind] = [
        CliErrorKind.HELP,
        CliErrorKind.VERSION,
        CliErrorKind.UNKNOWN_ARGUMENT,
        CliErrorKind.UNKNOWN_SUBCOMMAND,
        CliErrorKind.MISSING_SUBCOMMAND,
        CliErrorKind.MISSING_VALUE,
        CliErrorKind.UNEXPECTED_VALUE,
        CliErrorKind.INVALID_VALUE,
        CliErrorKind.GIVEN_TWICE,
        CliErrorKind.MISSING_REQUIRED,
        CliErrorKind.CONFLICT,
        CliErrorKind.MISUSE,
    ]
    var names: List[String] = [
        "HELP",
        "VERSION",
        "UNKNOWN_ARGUMENT",
        "UNKNOWN_SUBCOMMAND",
        "MISSING_SUBCOMMAND",
        "MISSING_VALUE",
        "UNEXPECTED_VALUE",
        "INVALID_VALUE",
        "GIVEN_TWICE",
        "MISSING_REQUIRED",
        "CONFLICT",
        "MISUSE",
    ]
    for i in range(len(kinds)):
        assert_equal(String(kinds[i]), names[i])
        for j in range(len(kinds)):
            assert_equal(kinds[i] == kinds[j], i == j)
    var flag_kinds: List[FlagKind] = [
        FlagKind.SWITCH,
        FlagKind.STRING,
        FlagKind.INTEGER,
        FlagKind.UNSIGNED,
        FlagKind.CHOICE,
    ]
    var flag_names: List[String] = ["switch", "string", "integer", "unsigned", "choice"]
    for i in range(len(flag_kinds)):
        assert_equal(String(flag_kinds[i]), flag_names[i])
    assert_equal(EXIT_USAGE, 2)
    assert_equal(EXIT_MISUSE, 1)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
