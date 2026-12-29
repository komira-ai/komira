# =============================================================================
# plist/error.mojo — why a property list was refused, or a value not given.
# =============================================================================
#
# Every refusal of the package is a `PlistError`: a `PlistRefusal` that names
# the rule broken and a message. A binary list's message names the byte
# offset of the object or table at fault; an XML list's message carries the
# XML reader's own text, which names its place, or the element at fault.
# =============================================================================


@fieldwise_init
struct PlistRefusal(Equatable, ImplicitlyCopyable, Writable):
    """The rule a property list, a value or a call broke: one of the values
    below. It writes its name (`BAD_OFFSET_TABLE`, `WRONG_KIND`, ...)."""

    var _value: Int

    comptime NOT_XML = PlistRefusal(0)
    """The text is not a well-formed XML document (the `xml` reader's
    refusal: bad UTF-8, a broken tag, a DTD with an internal subset)."""
    comptime BAD_STRUCTURE = PlistRefusal(1)
    """The elements or objects do not form a property list: an element that
    is not a plist element, text or an element where none may stand, a
    dictionary key that is not a string, a key with no value, a `plist`
    element that holds no value or more than one."""
    comptime BAD_INTEGER = PlistRefusal(2)
    """An `<integer>` that is not a decimal of the 64-bit signed or unsigned
    range, or `0x` and a 64-bit hexadecimal."""
    comptime BAD_REAL = PlistRefusal(3)
    """A `<real>` that is not a decimal floating-point number, an infinity
    or a NaN."""
    comptime BAD_DATE = PlistRefusal(4)
    """A `<date>` that is not an RFC 3339 date and time, or names a day, hour,
    minute, second or offset that does not exist; a binary date that is not
    finite or lies outside the years -9999 to 9999."""
    comptime BAD_DATA = PlistRefusal(5)
    """A `<data>` that is not padded standard base64 once its whitespace is
    removed."""
    comptime BAD_MAGIC = PlistRefusal(6)
    """`read_plist_binary` was given bytes that do not start `bplist00`."""
    comptime BAD_TRAILER = PlistRefusal(7)
    """A binary list too short to hold its trailer, or whose trailer gives an
    offset or reference size other than 1, 2, 3, 4 or 8 bytes."""
    comptime BAD_OFFSET_TABLE = PlistRefusal(8)
    """A binary list's offset table that does not lie between the header and
    the trailer, or an entry of it that does not point between the header
    and the table."""
    comptime BAD_REFERENCE = PlistRefusal(9)
    """A binary list's top object or a reference inside an array or a
    dictionary that names no object of the offset table."""
    comptime BAD_OBJECT = PlistRefusal(10)
    """A binary object of a type this reader does not read (null, fill, set,
    an integer or real of another size, an unknown marker), or one whose
    content runs into the trailer."""
    comptime BAD_STRING = PlistRefusal(11)
    """A binary string that is not UTF-8 (ASCII form) or not UTF-16 (Unicode
    form: an unpaired surrogate)."""
    comptime RECURSIVE_OBJECT = PlistRefusal(12)
    """A binary array or dictionary that holds itself, directly or through
    the objects it holds."""
    comptime NESTING_TOO_DEEP = PlistRefusal(13)
    """Arrays and dictionaries nested deeper than `MAX_NESTING`."""
    comptime TOO_MANY_VALUES = PlistRefusal(14)
    """A binary list whose shared objects would build more values than it has
    bytes."""
    comptime INTEGER_RANGE = PlistRefusal(15)
    """An integer outside the range asked for: `as_signed` of one above the
    64-bit signed range, `as_unsigned` of a negative one, a binary 16-byte
    integer outside the 64-bit unsigned range."""
    comptime WRONG_KIND = PlistRefusal(16)
    """An accessor or a builder called on a value of another kind, or a value
    the XML writer does not write."""
    comptime NO_SUCH_KEY = PlistRefusal(17)
    """`get` of a key the dictionary does not hold."""
    comptime INDEX_OUT_OF_RANGE = PlistRefusal(18)
    """`at` of an index the array does not hold."""
    comptime CONTROL_CHARACTER = PlistRefusal(19)
    """The XML writer was given text that holds a control character."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        var names: List[String] = [
            "NOT_XML",
            "BAD_STRUCTURE",
            "BAD_INTEGER",
            "BAD_REAL",
            "BAD_DATE",
            "BAD_DATA",
            "BAD_MAGIC",
            "BAD_TRAILER",
            "BAD_OFFSET_TABLE",
            "BAD_REFERENCE",
            "BAD_OBJECT",
            "BAD_STRING",
            "RECURSIVE_OBJECT",
            "NESTING_TOO_DEEP",
            "TOO_MANY_VALUES",
            "INTEGER_RANGE",
            "WRONG_KIND",
            "NO_SUCH_KEY",
            "INDEX_OUT_OF_RANGE",
            "CONTROL_CHARACTER",
        ]
        writer.write(names[self._value])


struct PlistError(Copyable, Movable, Writable):
    """The error every call of the package raises: `refusal` names the rule
    broken, `message` says what broke it. It writes the message."""

    var refusal: PlistRefusal
    var message: String

    def __init__(out self, refusal: PlistRefusal, var message: String):
        self.refusal = refusal
        self.message = message^

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.message)


def _quoted(text: String) -> String:
    """`text` in double quotes, with `"`, `\\` and each ASCII control
    character escaped (`\\"`, `\\\\`, `\\u001B`), so a message shows a key or
    a value whole and on one line."""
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
