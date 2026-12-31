# =============================================================================
# cli_flags/error.mojo — why a command line was not run, and what to print.
# =============================================================================
#
# `Command.parse` raises a `CliError` whenever it does not return the parsed
# flags: a command line it refuses (exit status 2), a request for the help or
# the version (exit status 0, the text goes to standard output), or a program
# that declared its flags wrongly or read a flag it did not declare (exit
# status 1). The error carries the whole text to print, so a program prints
# it as it is (`exit_with`).
# =============================================================================

from std.sys import exit, stderr, stdout

comptime EXIT_USAGE: Int = 2
"""The exit status of a command line that is refused, as `clap` exits."""
comptime EXIT_MISUSE: Int = 1
"""The exit status of a program that declared or read its flags wrongly."""


@fieldwise_init
struct CliErrorKind(Equatable, ImplicitlyCopyable, Writable):
    """What a `CliError` is: one of the values below. It writes its name
    (`UNKNOWN_ARGUMENT`, `MISSING_REQUIRED`, ...)."""

    var _value: Int

    comptime HELP = CliErrorKind(0)
    """`--help`, `-h` or the `help` subcommand: the text is the help, for
    standard output, and the exit status is 0."""
    comptime VERSION = CliErrorKind(1)
    """`--version` or `-V` on a command that has a version: the text is the
    name and the version, for standard output, and the exit status is 0."""
    comptime UNKNOWN_ARGUMENT = CliErrorKind(2)
    """An argument that is no declared flag: an unknown `--name`, a single
    dash form, or a word where the command takes no subcommand."""
    comptime UNKNOWN_SUBCOMMAND = CliErrorKind(3)
    """A word that names no subcommand of a command that has subcommands."""
    comptime MISSING_SUBCOMMAND = CliErrorKind(4)
    """A command that requires a subcommand was given none."""
    comptime MISSING_VALUE = CliErrorKind(5)
    """A flag that takes a value is last, or is followed by another flag."""
    comptime UNEXPECTED_VALUE = CliErrorKind(6)
    """A switch given a value with `=`."""
    comptime INVALID_VALUE = CliErrorKind(7)
    """A value that its flag's kind refuses, or that the program refused
    (`Parsed.value_error`)."""
    comptime GIVEN_TWICE = CliErrorKind(8)
    """A flag that is not repeatable was given more than once."""
    comptime MISSING_REQUIRED = CliErrorKind(9)
    """A required flag, or a flag that a given flag requires, is missing."""
    comptime CONFLICT = CliErrorKind(10)
    """Two flags that conflict were both given."""
    comptime MISUSE = CliErrorKind(11)
    """The program declared its flags wrongly or read a flag it did not
    declare, or as another kind: the exit status is 1."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("HELP")
        elif self._value == 1:
            writer.write("VERSION")
        elif self._value == 2:
            writer.write("UNKNOWN_ARGUMENT")
        elif self._value == 3:
            writer.write("UNKNOWN_SUBCOMMAND")
        elif self._value == 4:
            writer.write("MISSING_SUBCOMMAND")
        elif self._value == 5:
            writer.write("MISSING_VALUE")
        elif self._value == 6:
            writer.write("UNEXPECTED_VALUE")
        elif self._value == 7:
            writer.write("INVALID_VALUE")
        elif self._value == 8:
            writer.write("GIVEN_TWICE")
        elif self._value == 9:
            writer.write("MISSING_REQUIRED")
        elif self._value == 10:
            writer.write("CONFLICT")
        else:
            writer.write("MISUSE")


struct CliError(Copyable, Movable, Writable):
    """What `Command.parse` raises when it returns no flags. `kind` says why;
    `argument` is the argument it names as the user typed it (`--bogus`, a
    subcommand word, the first missing `--flag`), empty for the help, the
    version and a missing subcommand; `text` is the whole text to print,
    ending in a line end; `exit_status` is 0 for the help and the version, 2
    for a refused command line and 1 for a misuse. It writes `text`."""

    var kind: CliErrorKind
    var argument: String
    var text: String
    var exit_status: Int

    def __init__(
        out self,
        kind: CliErrorKind,
        var argument: String,
        var text: String,
        exit_status: Int,
    ):
        self.kind = kind
        self.argument = argument^
        self.text = text^
        self.exit_status = exit_status

    def to_stdout(self) -> Bool:
        """Whether the text goes to standard output (the help and the
        version) rather than standard error."""
        return self.exit_status == 0

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.text)


def _usage_error(
    kind: CliErrorKind, var argument: String, message: String, usage: String
) -> CliError:
    """A refused command line whose text names the usage, as `clap` writes
    it: the message, the usage line and the pointer to `--help`."""
    return CliError(
        kind,
        argument^,
        String(
            "error: ",
            message,
            "\n\nUsage: ",
            usage,
            "\n\nFor more information, try '--help'.\n",
        ),
        EXIT_USAGE,
    )


def _value_error(
    kind: CliErrorKind, var argument: String, message: String
) -> CliError:
    """A refused value: the message and the pointer to `--help`, without the
    usage, as `clap` writes an error about one value."""
    return CliError(
        kind,
        argument^,
        String("error: ", message, "\n\nFor more information, try '--help'.\n"),
        EXIT_USAGE,
    )


def _misuse(message: String) -> CliError:
    """A program's own mistake in declaring or reading its flags."""
    return CliError(
        CliErrorKind.MISUSE, String(), String("error: ", message, "\n"), EXIT_MISUSE
    )


def exit_with(error: CliError):
    """Print `error.text` (to standard output for the help and the version,
    to standard error otherwise) and end the process with
    `error.exit_status`. Does not return."""
    if output_fd(error) == 1:
        print(error.text, end="", file=stdout)
    else:
        print(error.text, end="", file=stderr)
    exit(error.exit_status)


def output_fd(error: CliError) -> Int:
    """The file descriptor `exit_with` prints `error` to: 1 for the help and
    the version, 2 otherwise."""
    if error.to_stdout():
        return 1
    return 2
