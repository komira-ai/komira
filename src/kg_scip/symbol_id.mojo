# =============================================================================
# symbol_id -- the symbol id profile: SCIP's symbol string, with no version.
# =============================================================================
#
# A symbol id is SCIP's string form of a symbol (scip.proto at tag v0.10.0,
# the grammar above `message Symbol`):
#
#   <scheme> ' ' <manager> ' ' <package-name> ' ' <version> ' ' <descriptor>+
#   'local ' <local-id>
#
# with one rule of this profile on top: the version is always `.`, the
# placeholder for an empty value. An id names a symbol, not a release of it,
# so the same symbol keeps the same id when its package's version moves, in
# the same repository and across repositories. `ScipSymbol` has no version
# field, `format_symbol_id` always writes `.`, and `parse_symbol_id` refuses
# any other version.
#
# The ids are stable strings: `parse_symbol_id` accepts exactly the text
# `format_symbol_id` writes for what it parsed, so there is one spelling per
# symbol and two ids are the same symbol iff they are the same string. In that
# spelling a space inside the scheme, manager or package name is doubled, an
# empty manager or package name is `.`, and a descriptor name is written bare
# when every character is one of `_+-$`, an ASCII letter or digit, and between
# backticks (a backtick doubled) otherwise.
#
# Every refusal raises an Error whose text begins `SCIP_SYMBOL_ID`.

comptime SCIP_SYMBOL_ID: String = "ScipError.SYMBOL_ID"
"""The token every symbol id refusal begins with."""

# The descriptor suffixes of scip.proto's `Descriptor.Suffix` that a global
# symbol's descriptors take (8, `Local`, is the `local` form instead).
comptime SCIP_SUFFIX_NAMESPACE: Int = 1
comptime SCIP_SUFFIX_TYPE: Int = 2
comptime SCIP_SUFFIX_TERM: Int = 3
comptime SCIP_SUFFIX_METHOD: Int = 4
comptime SCIP_SUFFIX_TYPE_PARAMETER: Int = 5
comptime SCIP_SUFFIX_PARAMETER: Int = 6
comptime SCIP_SUFFIX_META: Int = 7
comptime SCIP_SUFFIX_MACRO: Int = 9

comptime _SPACE: UInt8 = 0x20
comptime _BACKTICK: UInt8 = 0x60


def _refuse(var what: String) -> Error:
    return Error(SCIP_SYMBOL_ID + ": " + what^)


@fieldwise_init
struct ScipDescriptor(Copyable, Movable):
    """One step of a global symbol's path.

    Fields:
        name: The name, not escaped.
        suffix: Which `SCIP_SUFFIX_*` it is.
        disambiguator: A method's disambiguator (empty for the others and for
            a method that has none).
    """

    var name: String
    var suffix: Int
    var disambiguator: String

    def __init__(out self, var name: String, suffix: Int):
        """A descriptor with no disambiguator."""
        self.name = name^
        self.suffix = suffix
        self.disambiguator = String()


struct ScipSymbol(Copyable, Movable):
    """A symbol as the profile has it: global (scheme, package, descriptors)
    or local to one document (`local_id`). There is no version.

    Fields:
        scheme: The indexer's scheme, for a global symbol.
        manager: The package manager, empty when there is none.
        package_name: The package name, empty when there is none.
        descriptors: The path to the symbol, outermost first.
        local_id: The id of a local symbol; empty for a global one.
    """

    var scheme: String
    var manager: String
    var package_name: String
    var descriptors: List[ScipDescriptor]
    var local_id: String

    def __init__(
        out self,
        var scheme: String,
        var manager: String,
        var package_name: String,
        var descriptors: List[ScipDescriptor],
    ):
        """A global symbol."""
        self.scheme = scheme^
        self.manager = manager^
        self.package_name = package_name^
        self.descriptors = descriptors^
        self.local_id = String()

    @staticmethod
    def local(var local_id: String) -> ScipSymbol:
        """The symbol `local <local_id>`, local to one document."""
        var s = ScipSymbol(String(), String(), String(), List[ScipDescriptor]())
        s.local_id = local_id^
        return s^

    def is_local(self) -> Bool:
        """Whether this is a local symbol."""
        return self.local_id.byte_length() > 0


def _is_ident_byte(c: UInt8) -> Bool:
    var i = Int(c)
    return (
        (i >= 0x30 and i <= 0x39)
        or (i >= 0x41 and i <= 0x5A)
        or (i >= 0x61 and i <= 0x7A)
        or i == 0x5F  # _
        or i == 0x2B  # +
        or i == 0x2D  # -
        or i == 0x24  # $
    )


def _is_simple(s: String) -> Bool:
    var b = s.as_bytes()
    if len(b) == 0:
        return False
    for i in range(len(b)):
        if not _is_ident_byte(b[i]):
            return False
    return True


def _write_package_part(mut out: String, value: String, what: String) raises:
    """A manager or package name: `.` when empty, spaces doubled."""
    if value.byte_length() == 0:
        out += "."
        return
    if value == ".":
        raise _refuse(what + " `.` is the placeholder for an empty " + what)
    _write_spaced(out, value, what)


def _write_spaced(mut out: String, value: String, what: String) raises:
    var b = value.as_bytes()
    if b[0] == _SPACE or b[len(b) - 1] == _SPACE:
        raise _refuse(what + " `" + value + "` begins or ends with a space")
    out += value.replace(" ", "  ")


def _write_name(mut out: String, name: String) raises:
    if name.byte_length() == 0:
        raise _refuse("a descriptor has an empty name")
    if _is_simple(name):
        out += name
    else:
        out += "`" + name.replace("`", "``") + "`"


def format_symbol_id(symbol: ScipSymbol) raises -> String:
    """The symbol's id, with the version `.`.

    Raises:
        An Error beginning `SCIP_SYMBOL_ID` when the symbol has no id: a local
        symbol with a scheme, package or descriptors, or whose id is not a
        simple identifier; a global symbol with no scheme, a scheme that begins
        `local`, no descriptors, a manager or package name that is `.` or a
        part that begins or ends with a space; a descriptor with an empty
        name, a suffix the profile does not take, or a disambiguator that is
        not a simple identifier.
    """
    if symbol.is_local():
        if (
            symbol.scheme.byte_length() > 0
            or symbol.manager.byte_length() > 0
            or symbol.package_name.byte_length() > 0
            or len(symbol.descriptors) > 0
        ):
            raise _refuse("a local symbol has no scheme, package or descriptors")
        if not _is_simple(symbol.local_id):
            raise _refuse("local id `" + symbol.local_id + "` is not a simple identifier")
        return "local " + symbol.local_id
    if symbol.scheme.byte_length() == 0:
        raise _refuse("a global symbol has an empty scheme")
    if symbol.scheme.startswith("local"):
        raise _refuse("scheme `" + symbol.scheme + "` begins with `local`")
    if len(symbol.descriptors) == 0:
        raise _refuse("a global symbol has no descriptors")
    var out = String()
    _write_spaced(out, symbol.scheme, "scheme")
    out += " "
    _write_package_part(out, symbol.manager, "manager")
    out += " "
    _write_package_part(out, symbol.package_name, "package name")
    out += " . "
    for i in range(len(symbol.descriptors)):
        ref d = symbol.descriptors[i]
        var k = d.suffix
        if k != SCIP_SUFFIX_METHOD and d.disambiguator.byte_length() > 0:
            raise _refuse("only a method descriptor has a disambiguator")
        if k == SCIP_SUFFIX_TYPE_PARAMETER:
            out += "["
            _write_name(out, d.name)
            out += "]"
        elif k == SCIP_SUFFIX_PARAMETER:
            out += "("
            _write_name(out, d.name)
            out += ")"
        else:
            _write_name(out, d.name)
            if k == SCIP_SUFFIX_NAMESPACE:
                out += "/"
            elif k == SCIP_SUFFIX_TYPE:
                out += "#"
            elif k == SCIP_SUFFIX_TERM:
                out += "."
            elif k == SCIP_SUFFIX_META:
                out += ":"
            elif k == SCIP_SUFFIX_MACRO:
                out += "!"
            elif k == SCIP_SUFFIX_METHOD:
                var dis = d.disambiguator
                if dis.byte_length() > 0 and not _is_simple(dis):
                    raise _refuse("disambiguator `" + dis + "` is not a simple identifier")
                out += "(" + dis + ")."
            else:
                raise _refuse("descriptor suffix " + String(k) + " is not one a symbol id takes")
    return out^


def _text(b: Span[UInt8, _], start: Int, end: Int) -> String:
    """The text of `b[start:end)`; `b` is a String's bytes cut at ASCII
    delimiters, so the piece is UTF-8."""
    var buf = List[UInt8](capacity=end - start)
    for i in range(start, end):
        buf.append(b[i])
    return String(unsafe_from_utf8=Span(buf))


def _read_part(b: Span[UInt8, _], mut pos: Int, what: String) raises -> String:
    """A space-terminated part (a doubled space is a space in it)."""
    var buf = List[UInt8]()
    var n = len(b)
    while True:
        if pos >= n:
            raise _refuse("the id ends inside its " + what)
        var c = b[pos]
        if c == _SPACE:
            if pos + 1 < n and b[pos + 1] == _SPACE:
                buf.append(_SPACE)
                pos += 2
                continue
            pos += 1
            break
        buf.append(c)
        pos += 1
    if len(buf) == 0:
        raise _refuse("the " + what + " is empty")
    return String(unsafe_from_utf8=Span(buf))


def _read_name(b: Span[UInt8, _], mut pos: Int) raises -> String:
    var n = len(b)
    if pos < n and b[pos] == _BACKTICK:
        pos += 1
        var buf = List[UInt8]()
        while True:
            if pos >= n:
                raise _refuse("a backtick-quoted name is not closed")
            var c = b[pos]
            if c == _BACKTICK:
                if pos + 1 < n and b[pos + 1] == _BACKTICK:
                    buf.append(_BACKTICK)
                    pos += 2
                    continue
                pos += 1
                break
            buf.append(c)
            pos += 1
        return String(unsafe_from_utf8=Span(buf))
    var start = pos
    while pos < n and _is_ident_byte(b[pos]):
        pos += 1
    if pos == start:
        raise _refuse("a descriptor has no name at byte " + String(start))
    return _text(b, start, pos)


def _expect(b: Span[UInt8, _], mut pos: Int, c: UInt8, what: String) raises:
    if pos >= len(b) or b[pos] != c:
        raise _refuse("expected " + what + " at byte " + String(pos))
    pos += 1


def parse_symbol_id(text: String) raises -> ScipSymbol:
    """The symbol whose id is `text`.

    Raises:
        An Error beginning `SCIP_SYMBOL_ID` when `text` is not an id of the
        profile: a version other than `.`, an empty part or local id, a
        descriptor that
        does not parse, no descriptors, or any spelling other than the one
        `format_symbol_id` writes.
    """
    var b = text.as_bytes()
    var sym: ScipSymbol
    if text.startswith("local "):
        if len(b) == 6:
            raise _refuse("a local symbol has an empty id")
        sym = ScipSymbol.local(_text(b, 6, len(b)))
    else:
        var pos = 0
        var scheme = _read_part(b, pos, "scheme")
        var manager = _read_part(b, pos, "manager")
        var package_name = _read_part(b, pos, "package name")
        var version = _read_part(b, pos, "version")
        if version != ".":
            raise _refuse("version `" + version + "` is not `.`: a symbol id never holds a version")
        if manager == ".":
            manager = String()
        if package_name == ".":
            package_name = String()
        var descriptors = List[ScipDescriptor]()
        var n = len(b)
        while pos < n:
            var c = b[pos]
            if c == 0x5B:  # [
                pos += 1
                var name = _read_name(b, pos)
                _expect(b, pos, 0x5D, "`]`")
                descriptors.append(ScipDescriptor(name^, SCIP_SUFFIX_TYPE_PARAMETER))
                continue
            if c == 0x28:  # (
                pos += 1
                var name = _read_name(b, pos)
                _expect(b, pos, 0x29, "`)`")
                descriptors.append(ScipDescriptor(name^, SCIP_SUFFIX_PARAMETER))
                continue
            var name = _read_name(b, pos)
            if pos >= n:
                raise _refuse("descriptor `" + name + "` has no suffix")
            var s = b[pos]
            pos += 1
            if s == 0x2F:  # /
                descriptors.append(ScipDescriptor(name^, SCIP_SUFFIX_NAMESPACE))
            elif s == 0x23:  # #
                descriptors.append(ScipDescriptor(name^, SCIP_SUFFIX_TYPE))
            elif s == 0x2E:  # .
                descriptors.append(ScipDescriptor(name^, SCIP_SUFFIX_TERM))
            elif s == 0x3A:  # :
                descriptors.append(ScipDescriptor(name^, SCIP_SUFFIX_META))
            elif s == 0x21:  # !
                descriptors.append(ScipDescriptor(name^, SCIP_SUFFIX_MACRO))
            elif s == 0x28:  # (
                var start = pos
                while pos < n and _is_ident_byte(b[pos]):
                    pos += 1
                var dis = _text(b, start, pos)
                _expect(b, pos, 0x29, "`)`")
                _expect(b, pos, 0x2E, "`.`")
                descriptors.append(ScipDescriptor(name^, SCIP_SUFFIX_METHOD, dis^))
            else:
                raise _refuse("byte " + String(pos - 1) + " is not a descriptor suffix")
        sym = ScipSymbol(scheme^, manager^, package_name^, descriptors^)
    var again = format_symbol_id(sym)
    if again != text:
        raise _refuse("`" + text + "` is not the canonical spelling `" + again + "`")
    return sym^
