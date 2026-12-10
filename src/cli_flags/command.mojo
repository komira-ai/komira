# =============================================================================
# cli_flags/command.mojo — a command, its flags and subcommands, the parser
# and the help.
# =============================================================================
#
# The declaration only: the parser and the help are not written yet. `parse`
# returns no flags and `help` no text.
# =============================================================================

from cli_flags.error import CliError
from cli_flags.flag import Flag
from cli_flags.parsed import Parsed


struct Command(Copyable, Movable):
    """A program or one of its subcommands: a name, a line of about text,
    flags and subcommands."""

    var name: String
    var about: String
    var version: String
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

    def flag(var self, var flag: Flag) -> Self:
        self.flags.append(flag^)
        return self^

    def subcommand(var self, var command: Command) -> Self:
        self.subcommands.append(command^)
        return self^

    def with_version(var self, version: String) -> Self:
        self.version = version.copy()
        return self^

    def requires_subcommand(var self) -> Self:
        self.subcommand_required = True
        return self^

    def parse(self, args: List[String]) raises CliError -> Parsed:
        """Not written yet: no flags."""
        return Parsed()

    def help(self) -> String:
        """Not written yet: no text."""
        return String()
