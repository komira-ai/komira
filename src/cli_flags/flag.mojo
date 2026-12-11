# =============================================================================
# cli_flags/flag.mojo — one declared flag: its name, kind and rules.
# =============================================================================
#
# A flag is `--name`, long only, as every `clap` flag of the programs this
# package serves. A switch takes no value; every other kind takes one, as
# `--name value` or `--name=value`. A flag is declared with one of the
# constructors below and then shaped by the builder methods, each of which
# takes the flag and returns it:
#
#     Flag.unsigned("port", "The port to listen on").value("PORT").default("7300")
#
# The rules a declaration must follow (a default only on a flag that takes a
# value, a default its kind accepts, a name once per command) are checked by
# `Command.parse` before it reads an argument.
# =============================================================================


@fieldwise_init
struct FlagKind(Equatable, ImplicitlyCopyable, Writable):
    """What a flag takes: one of the values below. It writes its name in
    lower case (`switch`, `string`, ...), as a misuse message names it."""

    var _value: Int

    comptime SWITCH = FlagKind(0)
    """No value: the flag is given or it is not."""
    comptime STRING = FlagKind(1)
    """Any text, the empty text included."""
    comptime INTEGER = FlagKind(2)
    """A signed 64-bit integer in decimal, read as Rust's `i64` reads text."""
    comptime UNSIGNED = FlagKind(3)
    """An unsigned 64-bit integer in decimal, read as Rust's `u64` reads
    text."""
    comptime CHOICE = FlagKind(4)
    """One of a fixed list of words, matched exactly."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("switch")
        elif self._value == 1:
            writer.write("string")
        elif self._value == 2:
            writer.write("integer")
        elif self._value == 3:
            writer.write("unsigned")
        else:
            writer.write("choice")


struct Flag(Copyable, Movable):
    """One declared flag. Build it with `switch`, `string`, `integer`,
    `unsigned` or `choice`, then `value`, `default`, `required`,
    `repeatable`, `hidden`, `conflicts_with` and `requires` as needed."""

    var name: String
    """The name without its dashes: `token-file` for `--token-file`."""
    var kind: FlagKind
    var help: String
    """One line of help, shown in the help text."""
    var value_name: String
    """The placeholder of the value in the help and the messages:
    `--server <URL>`. By default the name in upper case with `-` written
    `_`, as `clap` names it."""
    var default_value: Optional[String]
    """The value when the flag is not given, as text."""
    var choices: List[String]
    """The words a `CHOICE` flag accepts, in the order the help lists them."""
    var is_required: Bool
    var is_repeatable: Bool
    var is_hidden: Bool
    var conflicting: List[String]
    """The names of the flags that may not be given with this one."""
    var required_with: List[String]
    """The names of the flags that must be given when this one is."""

    def __init__(out self, name: String, kind: FlagKind, help: String):
        """A flag of `kind`, with no default, optional, once, shown."""
        self.name = name.copy()
        self.kind = kind
        self.help = help.copy()
        self.value_name = name.upper().replace("-", "_")
        self.default_value = None
        self.choices = List[String]()
        self.is_required = False
        self.is_repeatable = False
        self.is_hidden = False
        self.conflicting = List[String]()
        self.required_with = List[String]()

    @staticmethod
    def switch(name: String, help: String) -> Self:
        """A flag that takes no value: `--json`."""
        return Self(name, FlagKind.SWITCH, help)

    @staticmethod
    def string(name: String, help: String) -> Self:
        """A flag whose value is any text."""
        return Self(name, FlagKind.STRING, help)

    @staticmethod
    def integer(name: String, help: String) -> Self:
        """A flag whose value is a signed 64-bit integer."""
        return Self(name, FlagKind.INTEGER, help)

    @staticmethod
    def unsigned(name: String, help: String) -> Self:
        """A flag whose value is an unsigned 64-bit integer."""
        return Self(name, FlagKind.UNSIGNED, help)

    @staticmethod
    def choice(name: String, help: String, var choices: List[String]) -> Self:
        """A flag whose value is one of `choices`."""
        var flag = Self(name, FlagKind.CHOICE, help)
        flag.choices = choices^
        return flag^

    def value(var self, value_name: String) -> Self:
        """Name the value's placeholder: `value("URL")` shows
        `--server <URL>`."""
        self.value_name = value_name.copy()
        return self^

    def default(var self, value: String) -> Self:
        """The value when the flag is not given. Shown in the help as
        `[default: <value>]`."""
        self.default_value = Optional[String](value.copy())
        return self^

    def required(var self) -> Self:
        """The flag must be given on the command line."""
        self.is_required = True
        return self^

    def repeatable(var self) -> Self:
        """The flag may be given more than once; every value is kept, in
        order."""
        self.is_repeatable = True
        return self^

    def hidden(var self) -> Self:
        """The flag is read but not shown in the help or the usage."""
        self.is_hidden = True
        return self^

    def conflicts_with(var self, other: String) -> Self:
        """`--<other>` may not be given with this flag (either way round)."""
        self.conflicting.append(other.copy())
        return self^

    def requires(var self, other: String) -> Self:
        """When this flag is given, `--<other>` must be given too."""
        self.required_with.append(other.copy())
        return self^

    def takes_value(self) -> Bool:
        """Whether the flag takes a value (every kind but a switch)."""
        return not (self.kind == FlagKind.SWITCH)

    def spec(self) -> String:
        """How messages name the flag: `--server <URL>`, or `--json` for a
        switch."""
        if self.takes_value():
            return String("--", self.name, " <", self.value_name, ">")
        return String("--", self.name)
