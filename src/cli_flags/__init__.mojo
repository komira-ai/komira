# =============================================================================
# cli_flags — a flag parser for command-line programs.
# =============================================================================
#
#   * `Command(name, about)`: a program or one of its subcommands, with its
#     flags (`flag`), subcommands (`subcommand`), version (`with_version`)
#     and whether a subcommand is required (`requires_subcommand`).
#     `parse(args)` reads the arguments after the program's name; `help()` is
#     the help text (command.mojo).
#   * `Flag`: one `--name` flag: a switch, a string, a signed or unsigned
#     64-bit integer, or one of a list of words; with a value name, a
#     default, and whether it is required, repeatable or hidden, and which
#     flags it conflicts with or requires (flag.mojo).
#   * `Parsed`: the flags of a parsed command line, read by name through
#     typed accessors, and the parsed subcommand (parsed.mojo).
#   * `CliError`, `CliErrorKind`: what `parse` raises instead of returning:
#     the help or the version (exit status 0), a refused command line (exit
#     status 2), or the program's own misuse (exit status 1), with the whole
#     text to print. `exit_with` prints it and exits (error.mojo).
#
# The layout of the help and the text of each refusal follow `clap` 4, the
# Rust parser this package replaces, without its "a similar argument
# exists" tip. The package reads only the arguments it
# is given: no environment variable, file or clock.
#
# Deps: none beyond the standard library.
# =============================================================================

from cli_flags.command import Command
from cli_flags.error import (
    EXIT_MISUSE,
    EXIT_USAGE,
    CliError,
    CliErrorKind,
    exit_with,
    output_fd,
)
from cli_flags.flag import Flag, FlagKind
from cli_flags.parsed import Parsed
