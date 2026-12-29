# =============================================================================
# cli_flags/tests/test_help_text.mojo — the help, the usage and the version.
# =============================================================================
#
# Holds that the help of a program and of one of its subcommands equal their
# golden files (tests/golden/), which are written in `clap` 4's default
# layout: about, usage with the required flags and `<COMMAND>`, the
# subcommands with `help` last, the visible flags with their defaults and
# possible values, `-h, --help` and `-V, --version` last, columns aligned two
# spaces past the widest entry, hidden flags left out. Holds too that
# `--help`, `-h`, `help` and `help <subcommand>` each raise that text with
# exit status 0 for standard output; that `help` with an unknown word is
# refused; that `--version` and `-V` print the name and the version, and are
# unknown where no version is declared; and the shortest forms of the layout.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from cli_flags import CliError, CliErrorKind, Command, Flag, output_fd

comptime _GOLDEN = "src/cli_flags/tests/golden/"


def _jobs() -> Command:
    var modes: List[String] = ["fast", "safe"]
    return (
        Command("jobs", "Runs and reads jobs")
        .with_version("1.0.0")
        .flag(Flag.string("server", "The server to call").value("URL").required())
        .flag(
            Flag.string("token-file", "A file holding the bearer token").value("PATH")
        )
        .flag(Flag.switch("json", "Print one JSON object per line"))
        .flag(
            Flag.unsigned("retries", "Times a failed call is tried again").default("3")
        )
        .flag(Flag.choice("mode", "How calls are made", modes^).default("safe"))
        .flag(Flag.string("label", "A label to add; may repeat").repeatable())
        .flag(Flag.switch("trace-wire", "Dump every frame").hidden())
        .subcommand(
            Command("run", "Starts a job")
            .flag(Flag.string("image", "The image to run").required())
            .flag(Flag.integer("priority", "The job's priority").default("0"))
        )
        .subcommand(
            Command("get", "Shows one job").flag(
                Flag.string("id", "The job's id").required()
            )
        )
        .requires_subcommand()
    )


def _golden(name: String) raises -> String:
    with open(String(_GOLDEN, name), "r") as f:
        return f.read()


def _raised(cmd: Command, var args: List[String]) raises -> CliError:
    """The error `parse` raises for `args`; fails if it returns."""
    try:
        _ = cmd.parse(args)
    except e:
        return e^
    raise Error("the command line was accepted")


def _assert_help(e: CliError, want: String) raises:
    assert_true(e.kind == CliErrorKind.HELP)
    assert_equal(e.exit_status, 0)
    assert_true(e.to_stdout())
    assert_equal(output_fd(e), 1)
    assert_equal(e.argument, "")
    assert_equal(e.text, want)


def test_help_text_matches_the_golden_file() raises:
    var want = _golden("jobs_help.txt")
    assert_equal(_jobs().help(), want)
    _assert_help(_raised(_jobs(), ["--help"]), want)
    _assert_help(_raised(_jobs(), ["-h"]), want)
    _assert_help(_raised(_jobs(), ["help"]), want)
    # After other flags, and with a required flag missing, `--help` still
    # answers: it is read before the checks at the end of the line.
    _assert_help(_raised(_jobs(), ["--json", "--help"]), want)
    assert_false("trace-wire" in want)


def test_subcommand_help_matches_its_golden_file() raises:
    var want = _golden("jobs_run_help.txt")
    _assert_help(_raised(_jobs(), ["run", "--help"]), want)
    _assert_help(_raised(_jobs(), ["--server", "s", "run", "-h"]), want)
    _assert_help(_raised(_jobs(), ["help", "run"]), want)
    _assert_help(_raised(_jobs(), ["run", "--image", "i", "--help"]), want)


def test_help_of_an_unknown_subcommand_is_refused() raises:
    var e = _raised(_jobs(), ["help", "list"])
    assert_true(e.kind == CliErrorKind.UNKNOWN_SUBCOMMAND)
    assert_equal(e.argument, "list")
    assert_equal(e.exit_status, 2)
    assert_equal(
        e.text,
        "error: unrecognized subcommand 'list'\n\n"
        "Usage: jobs [OPTIONS] --server <URL> <COMMAND>\n\n"
        "For more information, try '--help'.\n",
    )
    # A word past a command with no subcommands names none of them.
    var deeper = _raised(_jobs(), ["help", "run", "more"])
    assert_equal(
        deeper.text,
        "error: unrecognized subcommand 'more'\n\n"
        "Usage: jobs run [OPTIONS] --image <IMAGE>\n\n"
        "For more information, try '--help'.\n",
    )


def test_version_prints_the_name_and_the_version() raises:
    var long = _raised(_jobs(), ["--version"])
    assert_true(long.kind == CliErrorKind.VERSION)
    assert_equal(long.exit_status, 0)
    assert_true(long.to_stdout())
    assert_equal(long.text, "jobs 1.0.0\n")
    assert_equal(_raised(_jobs(), ["-V"]).text, "jobs 1.0.0\n")
    # A subcommand declares no version of its own.
    var sub = _raised(_jobs(), ["run", "--version"])
    assert_true(sub.kind == CliErrorKind.UNKNOWN_ARGUMENT)
    assert_equal(sub.argument, "--version")
    # A command without a version has no `-V` and no `--version`.
    var bare = _raised(Command("bare"), ["-V"])
    assert_true(bare.kind == CliErrorKind.UNKNOWN_ARGUMENT)


def test_the_shortest_help_forms() raises:
    assert_equal(
        Command("bare").help(),
        "Usage: bare [OPTIONS]\n\nOptions:\n  -h, --help  Print help\n",
    )
    # A flag with no help text and no notes ends at its name; an optional
    # subcommand is `[COMMAND]`; a subcommand with no about ends at its name.
    var cmd = (
        Command("tool")
        .flag(Flag.switch("quiet", ""))
        .subcommand(Command("sync"))
    )
    assert_equal(
        cmd.help(),
        "Usage: tool [OPTIONS] [COMMAND]\n\n"
        "Commands:\n"
        "  sync\n"
        "  help  Print this message or the help of the given subcommand(s)\n\n"
        "Options:\n"
        "      --quiet\n"
        "  -h, --help   Print help\n",
    )
    # Notes alone, with no help text: the default and the possible values.
    var levels: List[String] = ["low", "high"]
    assert_equal(
        Command("x").flag(Flag.choice("level", "", levels^).default("low")).help(),
        "Usage: x [OPTIONS]\n\n"
        "Options:\n"
        "      --level <LEVEL>  [default: low] [possible values: low, high]\n"
        "  -h, --help           Print help\n",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
