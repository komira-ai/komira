# =============================================================================
# cli_flags/parsed.mojo — the flags of a command line, read by name.
# =============================================================================
#
# `Command.parse` returns a `Parsed` for the command and, when a subcommand
# was given, one for the subcommand inside it (`subcommand()`), and so on
# down. Each flag is read by its name without dashes, through the accessor of
# its kind; a flag that was not given reads as its default. Reading a name
# the command did not declare, reading a flag through another kind's
# accessor, or reading the value of a flag that has none is the program's
# own mistake: it raises a `CliError` of kind `MISUSE` (exit status 1).
# =============================================================================

from cli_flags.error import CliError, CliErrorKind, _misuse, _value_error
from cli_flags.flag import FlagKind
from cli_flags.values import read_int64, read_uint64


struct Parsed(Copyable, Movable):
    """The flags of one command of a parsed command line, and the parsed
    subcommand, if any."""

    var _names: List[String]
    var _kinds: List[FlagKind]
    var _specs: List[String]
    # Per flag: the values given, in order, or its default alone.
    var _values: List[List[String]]
    var _given: List[Bool]
    var _sub_name: String
    # Zero or one element: the subcommand's flags.
    var _sub: List[Parsed]

    def __init__(out self):
        """No flags and no subcommand: `Command.parse` fills it in."""
        self._names = List[String]()
        self._kinds = List[FlagKind]()
        self._specs = List[String]()
        self._values = List[List[String]]()
        self._given = List[Bool]()
        self._sub_name = String()
        self._sub = List[Parsed]()

    def __init__(out self, *, copy: Self):
        """Deep copy, field by field. Spelled out so the copy of the
        recursive `_sub` list is never a byte copy that shares the elements'
        heap buffers (the same pin as `toml.TomlValue`)."""
        self._names = copy._names.copy()
        self._kinds = copy._kinds.copy()
        self._specs = copy._specs.copy()
        self._values = copy._values.copy()
        self._given = copy._given.copy()
        self._sub_name = copy._sub_name.copy()
        self._sub = copy._sub.copy()

    # An explicit destructor breaks the Deinitable check on the recursive
    # `List[Parsed]` field (as in `toml.TomlValue`). Field destructors still
    # run.
    def __deinit__(deinit self):
        pass

    # =========================================================================
    # Subcommands.
    # =========================================================================

    def subcommand_name(self) -> String:
        """The name of the subcommand given, or the empty text when none
        was."""
        return self._sub_name.copy()

    def subcommand(
        self,
    ) raises CliError -> ref [origin_of(self._sub[0])] Parsed:
        """The flags of the subcommand given. A misuse when none was."""
        if len(self._sub) == 0:
            raise _misuse("no subcommand was given")
        return self._sub[0]

    # =========================================================================
    # Flags.
    # =========================================================================

    def given(self, name: String) raises CliError -> Bool:
        """Whether `--<name>` was given on the command line (a default is not
        given)."""
        return self._given[self._index(name)]

    def has(self, name: String) raises CliError -> Bool:
        """Whether `--<name>` has a value: it was given, or it has a
        default."""
        return len(self._values[self._index(name)]) > 0

    def switch(self, name: String) raises CliError -> Bool:
        """Whether the switch `--<name>` was given."""
        return self._given[self._typed(name, FlagKind.SWITCH, FlagKind.SWITCH)]

    def string(self, name: String) raises CliError -> String:
        """The value of the string or choice flag `--<name>`: the one given
        (the first, for a repeatable flag), or its default."""
        var i = self._typed(name, FlagKind.STRING, FlagKind.CHOICE)
        return self._first(i)

    def strings(self, name: String) raises CliError -> List[String]:
        """Every value of the string or choice flag `--<name>`, in the order
        given, or its default alone, or none."""
        return self._values[
            self._typed(name, FlagKind.STRING, FlagKind.CHOICE)
        ].copy()

    def integer(self, name: String) raises CliError -> Int64:
        """The value of the integer flag `--<name>` (the first, for a
        repeatable flag)."""
        var i = self._typed(name, FlagKind.INTEGER, FlagKind.INTEGER)
        var reason = String()
        return read_int64(self._first(i), reason)

    def integers(self, name: String) raises CliError -> List[Int64]:
        """Every value of the integer flag `--<name>`, in order."""
        var i = self._typed(name, FlagKind.INTEGER, FlagKind.INTEGER)
        var out = List[Int64]()
        var reason = String()
        for j in range(len(self._values[i])):
            out.append(read_int64(self._values[i][j], reason))
        return out^

    def unsigned(self, name: String) raises CliError -> UInt64:
        """The value of the unsigned flag `--<name>` (the first, for a
        repeatable flag)."""
        var i = self._typed(name, FlagKind.UNSIGNED, FlagKind.UNSIGNED)
        var reason = String()
        return read_uint64(self._first(i), reason)

    def unsigneds(self, name: String) raises CliError -> List[UInt64]:
        """Every value of the unsigned flag `--<name>`, in order."""
        var i = self._typed(name, FlagKind.UNSIGNED, FlagKind.UNSIGNED)
        var out = List[UInt64]()
        var reason = String()
        for j in range(len(self._values[i])):
            out.append(read_uint64(self._values[i][j], reason))
        return out^

    def value_error(self, name: String, reason: String) raises CliError -> CliError:
        """The error for a value of `--<name>` that the program refuses after
        the parse (a duration, a path that must exist), written as the
        parser writes a refused value: `invalid value '<value>' for
        '--<name> <VALUE>': <reason>`, exit status 2. The value named is the
        first one given, or the default."""
        var i = self._index(name)
        var value = self._first(i)
        return _value_error(
            CliErrorKind.INVALID_VALUE,
            String("--", name),
            String(
                "invalid value '", value, "' for '", self._specs[i], "': ", reason
            ),
        )

    # =========================================================================
    # Lookups.
    # =========================================================================

    def _index(self, name: String) raises CliError -> Int:
        for i in range(len(self._names)):
            if self._names[i] == name:
                return i
        raise _misuse(String("the program read '--", name, "', which it did not declare"))

    def _typed(
        self, name: String, kind: FlagKind, other: FlagKind
    ) raises CliError -> Int:
        """The index of `--<name>`, which must be of `kind` or `other`."""
        var i = self._index(name)
        if not (self._kinds[i] == kind or self._kinds[i] == other):
            raise _misuse(
                String(
                    "the program read the ",
                    self._kinds[i],
                    " flag '--",
                    name,
                    "' with the ",
                    kind,
                    " accessor",
                )
            )
        return i

    def _first(self, i: Int) raises CliError -> String:
        """The first value of flag `i`; a misuse when it has none."""
        var n = len(self._values[i])
        if n == 0:
            raise _misuse(
                String(
                    "the program read '--",
                    self._names[i],
                    "', which was not given and has no default",
                )
            )
        return self._values[i][0].copy()
