# =============================================================================
# toml/error.mojo — why a TOML document was refused, and where.
# =============================================================================
#
# Every refusal of the package is a `TomlError`: a `TomlRefusal` that names the
# rule broken, the 1-based line and column of the byte that broke it, and a
# message. The column counts characters (code points), not bytes. A refusal
# raised by an accessor of a parsed value (`WRONG_KIND`, `NO_SUCH_KEY`,
# `INDEX_OUT_OF_RANGE`) is not tied to a place in a document: its line and
# column are 0.
# =============================================================================


@fieldwise_init
struct TomlRefusal(Equatable, ImplicitlyCopyable, Writable):
    """The rule a document or an access broke: one of the values below. It
    writes its name (`DUPLICATE_KEY`, `BAD_ESCAPE`, ...)."""

    var _value: Int

    comptime NOT_UTF8 = TomlRefusal(0)
    """The document is not UTF-8 (RFC 3629: no overlong form, no surrogate,
    nothing above U+10FFFF, no cut sequence)."""
    comptime CONTROL_CHARACTER = TomlRefusal(1)
    """A control character where TOML allows none: in a string, a comment or
    between tokens. Tab is allowed; a carriage return only before a line
    feed."""
    comptime SYNTAX = TomlRefusal(2)
    """A character the grammar does not allow at that place."""
    comptime UNTERMINATED_STRING = TomlRefusal(3)
    """A string with no closing quote: the end of the document, or a line end
    inside a one-line string."""
    comptime BAD_ESCAPE = TomlRefusal(4)
    """An escape TOML 1.0.0 does not define, or a `\\u`/`\\U` escape that is
    not a Unicode scalar value."""
    comptime BAD_NUMBER = TomlRefusal(5)
    """An integer or a float that does not follow the grammar: a leading zero,
    an underscore not between two digits, a bad digit for its base."""
    comptime INTEGER_OVERFLOW = TomlRefusal(6)
    """An integer outside the 64-bit signed range."""
    comptime BAD_DATETIME = TomlRefusal(7)
    """A date or time that does not follow RFC 3339 as TOML uses it, or names
    a day, hour, minute, second or offset that does not exist."""
    comptime DUPLICATE_KEY = TomlRefusal(8)
    """A key or a table defined twice, or a definition that would change a
    value already defined: a table over a value, a table header naming a
    table that dotted keys defined, an inline table or a static array
    extended."""
    comptime NESTING_TOO_DEEP = TomlRefusal(9)
    """Tables and arrays nested deeper than `MAX_NESTING`."""
    comptime WRONG_KIND = TomlRefusal(10)
    """An accessor called on a value of another kind."""
    comptime NO_SUCH_KEY = TomlRefusal(11)
    """`get` of a key the table does not hold."""
    comptime INDEX_OUT_OF_RANGE = TomlRefusal(12)
    """`at` of an index the array does not hold."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("NOT_UTF8")
        elif self._value == 1:
            writer.write("CONTROL_CHARACTER")
        elif self._value == 2:
            writer.write("SYNTAX")
        elif self._value == 3:
            writer.write("UNTERMINATED_STRING")
        elif self._value == 4:
            writer.write("BAD_ESCAPE")
        elif self._value == 5:
            writer.write("BAD_NUMBER")
        elif self._value == 6:
            writer.write("INTEGER_OVERFLOW")
        elif self._value == 7:
            writer.write("BAD_DATETIME")
        elif self._value == 8:
            writer.write("DUPLICATE_KEY")
        elif self._value == 9:
            writer.write("NESTING_TOO_DEEP")
        elif self._value == 10:
            writer.write("WRONG_KIND")
        elif self._value == 11:
            writer.write("NO_SUCH_KEY")
        else:
            writer.write("INDEX_OUT_OF_RANGE")


struct TomlError(Copyable, Movable, Writable):
    """The error every call of the package raises. `refusal` is the rule
    broken; `line` and `column` (1-based, the column in characters) point at
    the byte that broke it, and are 0 for an accessor's refusal. It writes
    `line L, column C: <message>`, or the message alone when there is no
    place."""

    var refusal: TomlRefusal
    var line: Int
    var column: Int
    var message: String

    def __init__(
        out self,
        refusal: TomlRefusal,
        line: Int,
        column: Int,
        var message: String,
    ):
        self.refusal = refusal
        self.line = line
        self.column = column
        self.message = message^

    def write_to(self, mut writer: Some[Writer]):
        if self.line > 0:
            writer.write("line ", self.line, ", column ", self.column, ": ")
        writer.write(self.message)


def _quoted(text: String) -> String:
    """`text` in double quotes, with `"`, `\\` and each control character
    escaped as a TOML basic string writes them (`\\"`, `\\\\`, `\\u001B`), so a
    message shows a key whole and on one line."""
    var out = List[UInt8]()
    out.append(0x22)
    for b in text.as_bytes():
        if b == 0x22 or b == 0x5C:
            out.append(0x5C)
            out.append(b)
        elif b < 0x20 or b == 0x7F:
            for c in "\\u00".as_bytes():
                out.append(c)
            out.append(_hex_digit(b >> 4))
            out.append(_hex_digit(b & 0x0F))
        else:
            out.append(b)
    out.append(0x22)
    return String(unsafe_from_utf8=Span(out))


def _hex_digit(n: UInt8) -> UInt8:
    """The upper-case hex digit of `n` (0 to 15)."""
    return n + 0x30 if n < 10 else n + 0x37
