# =============================================================================
# cli_flags/command.mojo — a command, its flags and subcommands, the parser
# and the help.
# =============================================================================
#
# How `Command.parse` reads the arguments after the program's name, left to
# right, the way `clap` 4 reads them for the programs this package serves:
#
#   * `--help` or `-h` raises the help of the command reached so far (kind
#     HELP, exit status 0); `--version` or `-V` its version, when it has one.
#   * `--name=value` and `--name value` give a flag its value; the two forms
#     read the same. In the second form the next argument is the value unless
#     it starts with `-` and is longer than `-` alone: then the value is
#     missing, as in `clap` (write `--offset=-5` for a negative number).
#   * A switch takes no value: `--json=yes` is refused.
#   * A flag that is not repeatable may be given once.
#   * A word that is not a flag names a subcommand of a command that has
#     subcommands, or `help` followed by the words of a subcommand path,
#     which raises that command's help. Every argument after a subcommand
#     belongs to the subcommand. A command with no subcommands takes no
#     words: there are no positional arguments.
#   * After the last argument of a command (the subcommand's first, then its
#     parent's): a required subcommand that is missing; then two given flags
#     that conflict; then each required flag, and each flag a given flag
#     requires, that is missing, all named in one error; then each flag not
#     given takes its default.
#
# Before it reads an argument, `parse` checks the declaration once, down the
# whole tree, and raises a MISUSE (exit status 1) for: a name declared twice
# in one command, a flag named `help` (or `version` on a command with a
# version), a subcommand named `help`, a `conflicts_with` or `requires` that
# names no flag of its command, a default on a switch, and a default its
# flag's kind refuses.
#
# The refusals are `clap` 4's text without its "a similar argument exists"
# tip.
#
# The help is `clap` 4's default layout without wrapping: the about line, the
# usage line, the subcommands with the `help` subcommand last, and the visible
# flags with `-h, --help` (and `-V, --version`) last, each column aligned two
# spaces past its longest entry.
# =============================================================================

from cli_flags.error import (
    CliError,
    CliErrorKind,
    _misuse,
    _usage_error,
    _value_error,
)
from cli_flags.flag import Flag, FlagKind
from cli_flags.parsed import Parsed
from cli_flags.values import joined, possible_values, value_refusal

comptime _HELP_ABOUT = "Print this message or the help of the given subcommand(s)"


struct Command(Copyable, Movable):
    """A program or one of its subcommands: a name, a line of about text,
    flags and subcommands. Build it with `Command(name, about)`, then `flag`,
    `subcommand`, `with_version` and `requires_subcommand`, and read a
    command line with `parse`."""

    var name: String
    var about: String
    var version: String
    """Empty: the command has no `--version`."""
    var flags: List[Flag]
    var subcommands: List[Command]
    var subcommand_required: Bool

    def __init__(out self, name: String, about: String = ""):
        self.name = name.copy()
        self.about = about.copy()
        self.version = String()
        self.flags = List[Flag]()
        self.subcommands = List[Command]()
        self.subcommand_required = False

    def __init__(out self, *, copy: Self):
        """Deep copy, field by field. Spelled out so the copy of the
        recursive `subcommands` list is never a byte copy that shares the
        elements' heap buffers (the same pin as `toml.TomlValue`)."""
        self.name = copy.name.copy()
        self.about = copy.about.copy()
        self.version = copy.version.copy()
        self.flags = copy.flags.copy()
        self.subcommands = copy.subcommands.copy()
        self.subcommand_required = copy.subcommand_required

    # An explicit destructor breaks the Deinitable check on the recursive
    # `List[Command]` field (as in `toml.TomlValue`). Field destructors still
    # run.
    def __deinit__(deinit self):
        pass

    # =========================================================================
    # Declaring.
    # =========================================================================

    def flag(var self, var flag: Flag) -> Self:
        """Add a flag; the help lists flags in the order they are added."""
        self.flags.append(flag^)
        return self^

    def subcommand(var self, var command: Command) -> Self:
        """Add a subcommand; the help lists them in the order they are
        added."""
        self.subcommands.append(command^)
        return self^

    def with_version(var self, version: String) -> Self:
        """Accept `--version` and `-V`, which print `<name> <version>`."""
        self.version = version.copy()
        return self^

    def requires_subcommand(var self) -> Self:
        """A command line that names no subcommand is refused."""
        self.subcommand_required = True
        return self^

    # =========================================================================
    # Parsing.
    # =========================================================================

    def parse(self, args: List[String]) raises CliError -> Parsed:
        """Read `args`, the arguments after the program's name. Returns the
        flags of this command (and of the subcommand given, inside), or
        raises a `CliError`: the help or the version (exit status 0), a
        refused command line (exit status 2) or a misuse (exit status 1)."""
        self._check_declaration()
        return self._parse(args, 0, self.name)

    def _parse(
        self, args: List[String], start: Int, path: String
    ) raises CliError -> Parsed:
        var out = Parsed()
        for j in range(len(self.flags)):
            out._names.append(self.flags[j].name.copy())
            out._kinds.append(self.flags[j].kind)
            out._specs.append(self.flags[j].spec())
            out._values.append(List[String]())
            out._given.append(False)
        # The flags given, in the order each was first given.
        var order = List[Int]()
        var i = start
        while i < len(args):
            var arg = args[i].copy()
            if arg == "--help" or arg == "-h":
                raise self._help_error(path)
            if self.version.byte_length() > 0 and (
                arg == "--version" or arg == "-V"
            ):
                raise CliError(
                    CliErrorKind.VERSION,
                    String(),
                    String(self.name, " ", self.version, "\n"),
                    0,
                )
            if arg.startswith("--") and arg.byte_length() > 2:
                i = self._read_flag(args, i, path, out, order)
                continue
            if arg.startswith("-") or len(self.subcommands) == 0:
                raise _usage_error(
                    CliErrorKind.UNKNOWN_ARGUMENT,
                    arg.copy(),
                    String("unexpected argument '", arg, "' found"),
                    self._usage(path),
                )
            if arg == "help":
                raise self._help_of(args, i + 1, path)
            var k = self._find_subcommand(arg)
            if k < 0:
                raise _usage_error(
                    CliErrorKind.UNKNOWN_SUBCOMMAND,
                    arg.copy(),
                    String("unrecognized subcommand '", arg, "'"),
                    self._usage(path),
                )
            var sub = self.subcommands[k]._parse(
                args, i + 1, String(path, " ", arg)
            )
            out._sub_name = arg.copy()
            out._sub.append(sub^)
            break
        self._finish(out, order, path)
        return out^

    def _read_flag(
        self,
        args: List[String],
        i: Int,
        path: String,
        mut out: Parsed,
        mut order: List[Int],
    ) raises CliError -> Int:
        """Read the flag at `args[i]` into `out`; the index of the next
        argument."""
        var arg = args[i].copy()
        var eq = arg.find("=").or_else(-1)
        var name = String(arg[byte=2:]) if eq < 0 else String(arg[byte=2:eq])
        var j = self._find_flag(name)
        if j < 0:
            raise _usage_error(
                CliErrorKind.UNKNOWN_ARGUMENT,
                String("--", name),
                String("unexpected argument '--", name, "' found"),
                self._usage(path),
            )
        ref flag = self.flags[j]
        if out._given[j] and not flag.is_repeatable:
            raise _usage_error(
                CliErrorKind.GIVEN_TWICE,
                String("--", name),
                String("the argument '", flag.spec(), "' cannot be used multiple times"),
                self._usage(path),
            )
        if not out._given[j]:
            order.append(j)
        out._given[j] = True
        if not flag.takes_value():
            if eq >= 0:
                raise _usage_error(
                    CliErrorKind.UNEXPECTED_VALUE,
                    String("--", name),
                    String(
                        "unexpected value '",
                        String(arg[byte = eq + 1 :]),
                        "' for '",
                        flag.spec(),
                        "' found; no more were expected",
                    ),
                    self._usage(path),
                )
            return i + 1
        var value: String
        var next = i + 1
        if eq >= 0:
            value = String(arg[byte = eq + 1 :])
        elif i + 1 < len(args) and not (
            args[i + 1].startswith("-") and args[i + 1].byte_length() > 1
        ):
            value = args[i + 1].copy()
            next = i + 2
        else:
            var message = String(
                "a value is required for '", flag.spec(), "' but none was supplied"
            )
            if flag.kind == FlagKind.CHOICE:
                message += String("\n  ", possible_values(flag))
            raise _value_error(CliErrorKind.MISSING_VALUE, String("--", name), message)
        var refusal = value_refusal(flag, value)
        if refusal.byte_length() > 0:
            raise _value_error(
                CliErrorKind.INVALID_VALUE,
                String("--", name),
                String("invalid value '", value, "' for '", flag.spec(), "'", refusal),
            )
        out._values[j].append(value^)
        return next

    def _finish(
        self, mut out: Parsed, order: List[Int], path: String
    ) raises CliError:
        """The checks after the last argument of this command, then the
        defaults."""
        if (
            self.subcommand_required
            and len(self.subcommands) > 0
            and len(out._sub) == 0
        ):
            raise _usage_error(
                CliErrorKind.MISSING_SUBCOMMAND,
                String(),
                String(
                    "'",
                    path,
                    "' requires a subcommand but one was not provided\n  [subcommands: ",
                    joined(self._subcommand_names(), ", "),
                    "]",
                ),
                self._usage(path),
            )
        # Conflicts, in the order the flags were given: the later flag is
        # named first.
        for a in range(len(order)):
            for b in range(a + 1, len(order)):
                ref first = self.flags[order[a]]
                ref later = self.flags[order[b]]
                if _names(first.conflicting, later.name) or _names(
                    later.conflicting, first.name
                ):
                    raise _usage_error(
                        CliErrorKind.CONFLICT,
                        String("--", later.name),
                        String(
                            "the argument '",
                            later.spec(),
                            "' cannot be used with '",
                            first.spec(),
                            "'",
                        ),
                        self._usage(path),
                    )
        # Missing flags, in the order they were declared.
        var missing = List[Int]()
        for j in range(len(self.flags)):
            if out._given[j]:
                continue
            var wanted = self.flags[j].is_required
            for g in range(len(order)):
                if _names(self.flags[order[g]].required_with, self.flags[j].name):
                    wanted = True
            if wanted:
                missing.append(j)
        if len(missing) > 0:
            var lines = String()
            for m in range(len(missing)):
                lines += String("\n  ", self.flags[missing[m]].spec())
            raise _usage_error(
                CliErrorKind.MISSING_REQUIRED,
                String("--", self.flags[missing[0]].name),
                String("the following required arguments were not provided:", lines),
                self._usage(path),
            )
        for j in range(len(self.flags)):
            if not out._given[j] and self.flags[j].default_value:
                out._values[j].append(self.flags[j].default_value.value().copy())

    def _help_of(self, args: List[String], start: Int, path: String) -> CliError:
        """The help the `help` subcommand asks for: of this command, or of
        the subcommand that the words after `help` name."""
        if start >= len(args):
            return self._help_error(path)
        var k = self._find_subcommand(args[start])
        if k < 0:
            return _usage_error(
                CliErrorKind.UNKNOWN_SUBCOMMAND,
                args[start].copy(),
                String("unrecognized subcommand '", args[start], "'"),
                self._usage(path),
            )
        return self.subcommands[k]._help_of(
            args, start + 1, String(path, " ", args[start])
        )

    def _check_declaration(self) raises CliError:
        for j in range(len(self.flags)):
            ref flag = self.flags[j]
            for k in range(j):
                if self.flags[k].name == flag.name:
                    raise _misuse(
                        String("'", self.name, "' declares '--", flag.name, "' twice")
                    )
            if flag.name == "help" or (
                flag.name == "version" and self.version.byte_length() > 0
            ):
                raise _misuse(
                    String("'", self.name, "' declares '--", flag.name, "', which the parser owns")
                )
            for k in range(len(flag.conflicting)):
                self._check_named(flag, flag.conflicting[k])
            for k in range(len(flag.required_with)):
                self._check_named(flag, flag.required_with[k])
            if flag.default_value:
                ref default = flag.default_value.value()
                if not flag.takes_value():
                    raise _misuse(
                        String("'", self.name, "' gives the switch '--", flag.name, "' a default")
                    )
                if value_refusal(flag, default).byte_length() > 0:
                    raise _misuse(
                        String(
                            "'",
                            self.name,
                            "' gives '--",
                            flag.name,
                            "' the default '",
                            default,
                            "', which its kind refuses",
                        )
                    )
        for j in range(len(self.subcommands)):
            ref sub = self.subcommands[j]
            for k in range(j):
                if self.subcommands[k].name == sub.name:
                    raise _misuse(
                        String("'", self.name, "' declares the subcommand '", sub.name, "' twice")
                    )
            if sub.name == "help":
                raise _misuse(
                    String("'", self.name, "' declares the subcommand 'help', which the parser owns")
                )
            sub._check_declaration()

    def _check_named(self, flag: Flag, other: String) raises CliError:
        if self._find_flag(other) < 0:
            raise _misuse(
                String(
                    "'--",
                    flag.name,
                    "' of '",
                    self.name,
                    "' names '--",
                    other,
                    "', which '",
                    self.name,
                    "' does not declare",
                )
            )

    def _find_flag(self, name: String) -> Int:
        for j in range(len(self.flags)):
            if self.flags[j].name == name:
                return j
        return -1

    def _find_subcommand(self, name: String) -> Int:
        for k in range(len(self.subcommands)):
            if self.subcommands[k].name == name:
                return k
        return -1

    def _subcommand_names(self) -> List[String]:
        var names = List[String]()
        for k in range(len(self.subcommands)):
            names.append(self.subcommands[k].name.copy())
        names.append(String("help"))
        return names^

    # =========================================================================
    # Usage and help.
    # =========================================================================

    def help(self) -> String:
        """The help of this command as the program: what `--help` prints."""
        return self._help(self.name)

    def _help_error(self, path: String) -> CliError:
        return CliError(CliErrorKind.HELP, String(), self._help(path), 0)

    def _usage(self, path: String) -> String:
        """`<path> [OPTIONS]`, each visible required flag, and `<COMMAND>`
        (or `[COMMAND]` when a subcommand is optional)."""
        var out = String(path, " [OPTIONS]")
        for j in range(len(self.flags)):
            if self.flags[j].is_required and not self.flags[j].is_hidden:
                out += String(" ", self.flags[j].spec())
        if len(self.subcommands) > 0:
            if self.subcommand_required:
                out += " <COMMAND>"
            else:
                out += " [COMMAND]"
        return out^

    def _help(self, path: String) -> String:
        var out = String()
        if self.about.byte_length() > 0:
            out += String(self.about, "\n\n")
        out += String("Usage: ", self._usage(path), "\n")
        if len(self.subcommands) > 0:
            var names = List[String]()
            var abouts = List[String]()
            for k in range(len(self.subcommands)):
                names.append(String("  ", self.subcommands[k].name))
                abouts.append(self.subcommands[k].about.copy())
            names.append(String("  help"))
            abouts.append(String(_HELP_ABOUT))
            out += String("\nCommands:\n", _columns(names, abouts))
        var specs = List[String]()
        var helps = List[String]()
        for j in range(len(self.flags)):
            ref flag = self.flags[j]
            if flag.is_hidden:
                continue
            specs.append(String("      ", flag.spec()))
            var notes = List[String]()
            if flag.help.byte_length() > 0:
                notes.append(flag.help.copy())
            if flag.default_value:
                notes.append(String("[default: ", flag.default_value.value(), "]"))
            if flag.kind == FlagKind.CHOICE:
                notes.append(possible_values(flag))
            helps.append(joined(notes, " "))
        specs.append(String("  -h, --help"))
        helps.append(String("Print help"))
        if self.version.byte_length() > 0:
            specs.append(String("  -V, --version"))
            helps.append(String("Print version"))
        out += String("\nOptions:\n", _columns(specs, helps))
        return out^


def _names(names: List[String], name: String) -> Bool:
    """Whether `names` holds `name`."""
    for i in range(len(names)):
        if names[i] == name:
            return True
    return False


def _columns(lefts: List[String], rights: List[String]) -> String:
    """One line per row: the left text, padded to two spaces past the widest
    left text, then the right text; a row with no right text ends at its
    left text."""
    var width = 0
    for i in range(len(lefts)):
        width = max(width, lefts[i].byte_length())
    var out = String()
    for i in range(len(lefts)):
        out += lefts[i]
        if rights[i].byte_length() > 0:
            for _ in range(width - lefts[i].byte_length() + 2):
                out += " "
            out += rights[i]
        out += "\n"
    return out^
