# =============================================================================
# cli_flags/tests/test_subcommands.mojo — subcommands, nested.
# =============================================================================
#
# Holds that each command reads its own flags and the subcommand given is
# read by name and through `subcommand()`; that every argument after a
# subcommand belongs to it, so a parent's flag there is unknown; that a
# required subcommand that is missing is refused with the list of
# subcommands, and an unknown word is refused as an unrecognized subcommand;
# that the subcommand's own checks run before its parent's; that subcommands
# nest, with their path in the usage and the help; that an optional
# subcommand may be left out; that a copy of a command and of a parse
# result reads the same after the original is gone; and that requiring a
# subcommand of a command with none refuses nothing.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from cli_flags import CliError, CliErrorKind, Command, Flag, Parsed


def _jobs() -> Command:
    return (
        Command("jobs", "Runs and reads jobs")
        .flag(Flag.string("server", "The server").value("URL").required())
        .subcommand(
            Command("run", "Starts a job")
            .flag(Flag.string("image", "The image").required())
            .flag(Flag.integer("priority", "The priority").default("0"))
        )
        .subcommand(Command("get", "Shows one job").flag(Flag.string("id", "")))
        .requires_subcommand()
    )


def _tool() -> Command:
    return Command("tool").subcommand(
        Command("job")
        .subcommand(
            Command("get", "Shows one job").flag(Flag.string("id", "").required())
        )
        .requires_subcommand()
    )


def _refused(cmd: Command, var args: List[String]) raises -> CliError:
    """The error `parse` raises for `args`; fails if it accepts them."""
    try:
        _ = cmd.parse(args)
    except e:
        return e^
    raise Error("the command line was accepted")


def test_each_command_reads_its_own_flags() raises:
    var p = _jobs().parse(["--server", "s", "run", "--image=i", "--priority", "5"])
    assert_equal(p.string("server"), "s")
    assert_equal(p.subcommand_name(), "run")
    ref run = p.subcommand()
    assert_equal(run.string("image"), "i")
    assert_equal(run.integer("priority"), 5)
    assert_equal(run.subcommand_name(), "")
    var get = _jobs().parse(["--server=s", "get", "--id", "7"])
    assert_equal(get.subcommand_name(), "get")
    assert_equal(get.subcommand().string("id"), "7")
    # The subcommand's defaults are applied too.
    var plain = _jobs().parse(["--server=s", "run", "--image", "i"])
    assert_equal(plain.subcommand().integer("priority"), 0)


def test_a_parents_flag_after_the_subcommand_is_unknown() raises:
    var e = _refused(_jobs(), ["run", "--image", "i", "--server", "s"])
    assert_true(e.kind == CliErrorKind.UNKNOWN_ARGUMENT)
    assert_equal(e.argument, "--server")
    assert_equal(
        e.text,
        "error: unexpected argument '--server' found\n\n"
        "Usage: jobs run [OPTIONS] --image <IMAGE>\n\n"
        "For more information, try '--help'.\n",
    )
    # A second subcommand word is a word the first does not take.
    var twice = _refused(_jobs(), ["--server", "s", "get", "run"])
    assert_equal(twice.argument, "run")
    assert_true(twice.kind == CliErrorKind.UNKNOWN_ARGUMENT)


def test_a_missing_required_subcommand_is_refused_with_the_list() raises:
    var e = _refused(_jobs(), ["--server", "s"])
    assert_true(e.kind == CliErrorKind.MISSING_SUBCOMMAND)
    assert_equal(e.argument, "")
    assert_equal(e.exit_status, 2)
    assert_equal(
        e.text,
        "error: 'jobs' requires a subcommand but one was not provided\n"
        "  [subcommands: run, get, help]\n\n"
        "Usage: jobs [OPTIONS] --server <URL> <COMMAND>\n\n"
        "For more information, try '--help'.\n",
    )


def test_an_unknown_subcommand_is_refused_by_name() raises:
    var e = _refused(_jobs(), ["--server", "s", "list"])
    assert_true(e.kind == CliErrorKind.UNKNOWN_SUBCOMMAND)
    assert_equal(e.argument, "list")
    assert_equal(e.exit_status, 2)
    assert_equal(
        e.text,
        "error: unrecognized subcommand 'list'\n\n"
        "Usage: jobs [OPTIONS] --server <URL> <COMMAND>\n\n"
        "For more information, try '--help'.\n",
    )
    # A flag-looking word is a flag, not a subcommand.
    assert_true(
        _refused(_jobs(), ["-run"]).kind == CliErrorKind.UNKNOWN_ARGUMENT
    )


def test_the_subcommands_checks_run_before_its_parents() raises:
    var child = _refused(_jobs(), ["run"])
    assert_true(child.kind == CliErrorKind.MISSING_REQUIRED)
    assert_equal(child.argument, "--image")
    assert_equal(
        child.text,
        "error: the following required arguments were not provided:\n"
        "  --image <IMAGE>\n\n"
        "Usage: jobs run [OPTIONS] --image <IMAGE>\n\n"
        "For more information, try '--help'.\n",
    )
    var parent = _refused(_jobs(), ["run", "--image", "i"])
    assert_true(parent.kind == CliErrorKind.MISSING_REQUIRED)
    assert_equal(parent.argument, "--server")
    assert_true(
        parent.text.endswith(
            "Usage: jobs [OPTIONS] --server <URL> <COMMAND>\n\n"
            "For more information, try '--help'.\n"
        )
    )


def test_subcommands_nest() raises:
    var p = _tool().parse(["job", "get", "--id", "7"])
    assert_equal(p.subcommand_name(), "job")
    assert_equal(p.subcommand().subcommand_name(), "get")
    assert_equal(p.subcommand().subcommand().string("id"), "7")
    var missing = _refused(_tool(), ["job"])
    assert_true(missing.kind == CliErrorKind.MISSING_SUBCOMMAND)
    assert_equal(
        missing.text,
        "error: 'tool job' requires a subcommand but one was not provided\n"
        "  [subcommands: get, help]\n\n"
        "Usage: tool job [OPTIONS] <COMMAND>\n\n"
        "For more information, try '--help'.\n",
    )
    var help = _refused(_tool(), ["help", "job", "get"])
    assert_true(help.kind == CliErrorKind.HELP)
    assert_equal(
        help.text,
        "Shows one job\n\n"
        "Usage: tool job get [OPTIONS] --id <ID>\n\n"
        "Options:\n"
        "      --id <ID>\n"
        "  -h, --help     Print help\n",
    )
    assert_equal(_refused(_tool(), ["job", "help", "get"]).text, help.text)
    assert_equal(_refused(_tool(), ["job", "get", "--help"]).text, help.text)


def test_an_optional_subcommand_may_be_left_out() raises:
    var p = _tool().parse(List[String]())
    assert_equal(p.subcommand_name(), "")
    var e: Optional[CliError] = None
    try:
        _ = p.subcommand()
    except err:
        e = err^
    assert_true(e.value().kind == CliErrorKind.MISUSE)
    assert_equal(e.value().text, "error: no subcommand was given\n")
    assert_equal(e.value().exit_status, 1)


def test_a_copied_command_and_result_stand_alone() raises:
    var original = _jobs().with_version("2.0.0")
    var copied = original.copy()
    var help = original.help()
    # The original is replaced, so its buffers are freed before the copy is read.
    original = Command("other")
    assert_equal(copied.help(), help)
    assert_equal(_refused(copied, ["--version"]).text, "jobs 2.0.0\n")
    assert_true(
        _refused(copied, ["--server", "s"]).kind == CliErrorKind.MISSING_SUBCOMMAND
    )
    var p = copied.parse(["--server", "s", "run", "--image", "i"])
    var q = p.copy()
    p = Parsed()
    assert_equal(q.string("server"), "s")
    assert_true(q.given("server"))
    assert_equal(q.subcommand_name(), "run")
    assert_equal(q.subcommand().string("image"), "i")
    assert_equal(q.subcommand().integer("priority"), 0)


def test_requiring_a_subcommand_of_a_command_without_any_is_no_rule() raises:
    var p = Command("leaf").requires_subcommand().parse(List[String]())
    assert_equal(p.subcommand_name(), "")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
