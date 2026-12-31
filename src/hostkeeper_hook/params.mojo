# =============================================================================
# hostkeeper_hook/params.mojo -- the `--params <file>` table, the updater's
# side: the table it writes for a step.
# =============================================================================
#
# The manifest's `[params]` table is opaque to the updater: it checks that
# every value is a scalar, writes the table to a file and passes the file's
# path. The file is TOML, a flat table of scalars. The updater adds one
# reserved key, `PROMOTION_CEILING_KEY`, the one ceiling on a pending
# promotion, which the hook must not itself fail for, and the other keys of
# the namespace `updater.` below, which a hook only reads.
#
# The reserved keys contain a dot, so in the file they are quoted keys:
# `"updater.promotion_ceiling_secs" = 3600`. `Params.to_toml` writes the
# bytes Rust's `toml::to_string` writes for the same table: the keys in byte
# order, one `key = value` line each, a key bare when it is made of
# `A-Za-z0-9_-` and quoted otherwise, a string in the first form of the toml
# crate that fits it.
# =============================================================================

from hostkeeper_hook.step import _debug_quoted

comptime AFTER_FORCE_KEY = "updater.after_force"
"""`true` in the params file of the boot step a force runs once it has
switched the service, and in that of an update when a force of the service
ran since the hook last ran a step of an update to its exit; absent
otherwise."""
comptime ARTIFACT_DIGEST_KEY = "updater.artifact_digest"
"""The digest of the artifact the updater verified, `sha256:<64 lowercase
hex>`."""
comptime DRAIN_DEADLINE_KEY = "updater.drain_deadline_unix"
"""The deadline of a `drain`: a whole number of seconds since the Unix epoch,
not negative. Absent: no deadline."""
comptime PREVIOUS_RELEASE_KEY = "updater.previous_release"
"""The absolute path of the previous release; absent on a first install."""
comptime PREVIOUS_VERSION_KEY = "updater.previous_version"
"""The version it replaces; absent on a first install."""
comptime PROMOTION_CEILING_KEY = "updater.promotion_ceiling_secs"
"""The reserved key the updater sets from `promotion_ceiling_secs` in the
manifest's `[hook]` table."""
comptime RUN_ID_KEY = "updater.run_id"
"""The maintenance run a `drain` or a `resume` is part of."""
comptime SERVICE_KEY = "updater.service"
"""The service a `drain` or a `resume` is run for."""
comptime STAGED_RELEASE_KEY = "updater.staged_release"
"""The absolute path of the verified staged release tree."""
comptime TARGET_VERSION_KEY = "updater.target_version"
"""The version being installed."""


@fieldwise_init
struct ScalarKind(Equatable, ImplicitlyCopyable, Writable):
    """Which kind of value a `Scalar` holds."""

    var _value: Int

    comptime BOOL = ScalarKind(0)
    """A boolean."""
    comptime INTEGER = ScalarKind(1)
    """A 64-bit signed integer."""
    comptime FLOAT = ScalarKind(2)
    """A 64-bit float."""
    comptime TEXT = ScalarKind(3)
    """Text."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("bool")
        elif self._value == 1:
            writer.write("integer")
        elif self._value == 2:
            writer.write("float")
        else:
            writer.write("text")


struct Scalar(Copyable, Equatable, Movable, Writable):
    """One value of the table."""

    var kind: ScalarKind
    """Which kind it holds; the other fields hold their defaults."""
    var _bool: Bool
    var _int: Int64
    var _float: Float64
    var _text: String

    def __init__(out self, kind: ScalarKind):
        self.kind = kind
        self._bool = False
        self._int = 0
        self._float = 0.0
        self._text = String()

    @staticmethod
    def boolean(value: Bool) -> Scalar:
        """A boolean."""
        var scalar = Scalar(ScalarKind.BOOL)
        scalar._bool = value
        return scalar^

    @staticmethod
    def integer(value: Int64) -> Scalar:
        """An integer."""
        var scalar = Scalar(ScalarKind.INTEGER)
        scalar._int = value
        return scalar^

    @staticmethod
    def float(value: Float64) -> Scalar:
        """A float."""
        var scalar = Scalar(ScalarKind.FLOAT)
        scalar._float = value
        return scalar^

    @staticmethod
    def text(var value: String) -> Scalar:
        """Text."""
        var scalar = Scalar(ScalarKind.TEXT)
        scalar._text = value^
        return scalar^

    def as_bool(self) -> Optional[Bool]:
        """The boolean, if this is one."""
        if self.kind == ScalarKind.BOOL:
            return Optional[Bool](self._bool)
        return None

    def as_integer(self) -> Optional[Int64]:
        """The integer, if this is one."""
        if self.kind == ScalarKind.INTEGER:
            return Optional[Int64](self._int)
        return None

    def as_float(self) -> Optional[Float64]:
        """The float, if this is one."""
        if self.kind == ScalarKind.FLOAT:
            return Optional[Float64](self._float)
        return None

    def as_text(self) -> Optional[String]:
        """The text, if this is text."""
        if self.kind == ScalarKind.TEXT:
            return Optional[String](self._text.copy())
        return None

    def __eq__(self, other: Self) -> Bool:
        if self.kind != other.kind:
            return False
        if self.kind == ScalarKind.BOOL:
            return self._bool == other._bool
        if self.kind == ScalarKind.INTEGER:
            return self._int == other._int
        if self.kind == ScalarKind.FLOAT:
            return self._float == other._float
        return self._text == other._text

    def write_to(self, mut writer: Some[Writer]):
        if self.kind == ScalarKind.BOOL:
            writer.write("Bool(", "true" if self._bool else "false", ")")
        elif self.kind == ScalarKind.INTEGER:
            writer.write("Integer(", self._int, ")")
        elif self.kind == ScalarKind.FLOAT:
            writer.write("Float(", _float_text(self._float), ")")
        else:
            writer.write("Text(", _debug_quoted(self._text), ")")


@fieldwise_init
struct ParamsErrorKind(Equatable, ImplicitlyCopyable, Writable):
    """Why a table was refused before it was written."""

    var _value: Int

    comptime PREVIOUS_PAIR = ParamsErrorKind(0)
    """One of the previous release and the previous version is set, and not
    the other."""
    comptime BAD_DIGEST = ParamsErrorKind(1)
    """The artifact digest is not `sha256:` and 64 lowercase hex digits."""
    comptime NOT_ABSOLUTE = ParamsErrorKind(2)
    """A release path is not absolute."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("previous_pair")
        elif self._value == 1:
            writer.write("bad_digest")
        else:
            writer.write("not_absolute")


struct ParamsError(Copyable, Equatable, Movable, Writable):
    """Why a table was refused. It writes the text of the Rust crate's error."""

    var kind: ParamsErrorKind
    """Which way it failed."""
    var text: String
    """`BAD_DIGEST`: the digest as given; `NOT_ABSOLUTE`: the key;
    `PREVIOUS_PAIR`: empty."""

    def __init__(out self, kind: ParamsErrorKind, var text: String):
        self.kind = kind
        self.text = text^

    def __eq__(self, other: Self) -> Bool:
        return self.kind == other.kind and self.text == other.text

    def write_to(self, mut writer: Some[Writer]):
        if self.kind == ParamsErrorKind.PREVIOUS_PAIR:
            writer.write(
                "updater.previous_release and updater.previous_version go"
                " together: a first install has neither, an update both"
            )
        elif self.kind == ParamsErrorKind.BAD_DIGEST:
            writer.write(
                "updater.artifact_digest must be sha256: and 64 lowercase hex"
                " digits, not ",
                _debug_quoted(self.text),
            )
        else:
            writer.write(
                "params key ",
                _debug_quoted(self.text),
                " must be an absolute path",
            )


struct Params(Copyable, Equatable, Movable):
    """A flat table of scalars, its keys kept in byte order."""

    var _keys: List[String]
    var _values: List[Scalar]

    def __init__(out self):
        """The empty table."""
        self._keys = List[String]()
        self._values = List[Scalar]()

    def insert(mut self, key: String, value: Scalar):
        """Sets a value; one that is there under `key` is replaced."""
        var at = 0
        while at < len(self._keys) and _less(self._keys[at], key):
            at += 1
        if at < len(self._keys) and self._keys[at] == key:
            self._values[at] = value.copy()
            return
        self._keys.insert(at, key.copy())
        self._values.insert(at, value.copy())

    def get(self, key: String) -> Optional[Scalar]:
        """The value under `key`, if there is one."""
        for i in range(len(self._keys)):
            if self._keys[i] == key:
                return Optional[Scalar](self._values[i].copy())
        return None

    def with_promotion_ceiling_secs(var self, secs: UInt64) -> Params:
        """This table with the reserved ceiling set (the largest `Int64` when
        `secs` does not fit one)."""
        var value = Int64(9223372036854775807)
        if secs <= UInt64(9223372036854775807):
            value = Int64(secs)
        self.insert(PROMOTION_CEILING_KEY, Scalar.integer(value))
        return self^

    def validate(self) raises ParamsError:
        """What the updater checks before it writes the file: a first install
        has neither previous release nor previous version, an update has
        both; the artifact digest, when there is one, is `sha256:` and 64
        lowercase hex digits; the staged and previous releases, when there
        are some, are absolute paths."""
        var release = self.get(PREVIOUS_RELEASE_KEY)
        var version = self.get(PREVIOUS_VERSION_KEY)
        if Bool(release) != Bool(version):
            raise ParamsError(ParamsErrorKind.PREVIOUS_PAIR, String())
        var digest = self._text(ARTIFACT_DIGEST_KEY)
        if digest:
            if not _is_digest(digest.value()):
                raise ParamsError(
                    ParamsErrorKind.BAD_DIGEST, digest.value().copy()
                )
        if not self._absolute(STAGED_RELEASE_KEY):
            raise ParamsError(ParamsErrorKind.NOT_ABSOLUTE, STAGED_RELEASE_KEY)
        if not self._absolute(PREVIOUS_RELEASE_KEY):
            raise ParamsError(
                ParamsErrorKind.NOT_ABSOLUTE, PREVIOUS_RELEASE_KEY
            )

    def to_toml(self) -> String:
        """The table as the file the updater writes: the bytes of Rust's
        `toml::to_string` of it. The empty table is the empty file."""
        var out = List[UInt8]()
        for i in range(len(self._keys)):
            _append_key(out, self._keys[i])
            _append(out, " = ")
            ref value = self._values[i]
            if value.kind == ScalarKind.BOOL:
                _append(out, "true" if value._bool else "false")
            elif value.kind == ScalarKind.INTEGER:
                _append(out, String(value._int))
            elif value.kind == ScalarKind.FLOAT:
                _append(out, _float_text(value._float))
            else:
                _append_string(out, value._text)
            out.append(0x0A)
        return String(from_utf8_lossy=Span(out))

    def _text(self, key: String) -> Optional[String]:
        """The text under `key`; `None` when absent or not text."""
        var value = self.get(key)
        if value:
            return value.value().as_text()
        return None

    def _absolute(self, key: String) -> Bool:
        """Whether the text under `key` is an absolute path, or there is
        none."""
        var path = self._text(key)
        if path:
            return path.value().startswith("/")
        return True

    def __eq__(self, other: Self) -> Bool:
        if len(self._keys) != len(other._keys):
            return False
        for i in range(len(self._keys)):
            if self._keys[i] != other._keys[i]:
                return False
            if not (self._values[i] == other._values[i]):
                return False
        return True


def _is_digest(digest: String) -> Bool:
    """Whether `digest` is `sha256:` and 64 lowercase hex digits."""
    if not digest.startswith("sha256:"):
        return False
    var hex = digest.as_bytes()[7:]
    if len(hex) != 64:
        return False
    for c in hex:
        var digit = c >= 0x30 and c <= 0x39
        var lower = c >= 0x61 and c <= 0x66
        if not (digit or lower):
            return False
    return True


# --- the toml crate's text ---------------------------------------------------


def _less(a: String, b: String) -> Bool:
    """True when `a` sorts before `b`, byte by byte (Rust's order of `str`)."""
    var x = a.as_bytes()
    var y = b.as_bytes()
    var n = min(len(x), len(y))
    for k in range(n):
        if x[k] != y[k]:
            return x[k] < y[k]
    return len(x) < len(y)


def _float_text(value: Float64) -> String:
    """`value` as the toml crate writes a float: `nan`, `inf`, `-inf`, else
    the shortest text that reads back, in digits without an exponent and
    with a fraction (`1.0`, `0.5`)."""
    if value != value:
        return "nan"
    if (value - value) != 0.0:
        return "inf" if value > 0.0 else "-inf"
    var text = _without_exponent(String(value))
    if text.find(".").or_else(-1) < 0:
        text += ".0"
    return text^


def _without_exponent(text: String) -> String:
    """`text`, the digits of a float with an optional exponent (`1e+22`,
    `-1.5e-07`), as plain digits."""
    var at = text.find("e").or_else(-1)
    if at < 0:
        at = text.find("E").or_else(-1)
    if at < 0:
        return text.copy()
    var mantissa = String(text[byte=0:at])
    var exponent_text = String(text[byte = at + 1 :])
    var negative = mantissa.startswith("-")
    if negative:
        var rest = String(mantissa[byte=1:])
        mantissa = rest^
    var exponent_negative = exponent_text.startswith("-")
    var exponent = 0
    for c in exponent_text.as_bytes():
        # The text holds digits, a sign (below `0`) and nothing else.
        if c >= 0x30:
            exponent = exponent * 10 + Int(c - 0x30)
    if exponent_negative:
        exponent = -exponent
    var dot = mantissa.find(".").or_else(-1)
    var whole = mantissa.copy()
    var fraction = String()
    if dot >= 0:
        whole = String(mantissa[byte=0:dot])
        fraction = String(mantissa[byte = dot + 1 :])
    var digits = whole + fraction
    var point = whole.byte_length() + exponent
    var out = String()
    if point <= 0:
        out = "0."
        for _ in range(-point):
            out += "0"
        out += digits
    elif point >= digits.byte_length():
        out = digits.copy()
        for _ in range(point - digits.byte_length()):
            out += "0"
    else:
        out = String(digits[byte=0:point]) + "." + String(digits[byte=point:])
    if negative:
        out = "-" + out.copy()
    return out^


def _append(mut out: List[UInt8], text: String):
    out.extend(Span(text.as_bytes()))


def _hex_digit(n: UInt8) -> UInt8:
    """The upper-case hex digit of `n` (0 to 15)."""
    return n + 0x30 if n < 10 else n + 0x37


def _is_bare(c: UInt8) -> Bool:
    return (
        (c >= 0x41 and c <= 0x5A)
        or (c >= 0x61 and c <= 0x7A)
        or (c >= 0x30 and c <= 0x39)
        or c == 0x2D
        or c == 0x5F
    )


def _is_control(c: UInt8) -> Bool:
    """A control character that only an escape can write in a string value:
    all of them but tab and line feed (a key escapes a line feed too)."""
    return (c <= 0x1F and c != 0x09 and c != 0x0A) or c == 0x7F


def _append_key(mut out: List[UInt8], key: String):
    """`key` as the crate writes a key: bare, `"..."`, `'...'`, or escaped."""
    var bytes = key.as_bytes()
    var bare = len(bytes) > 0
    var single = False
    var double = False
    var backslash = False
    var control = False
    for c in bytes:
        if not _is_bare(c):
            bare = False
        if c == 0x27:
            single = True
        elif c == 0x22:
            double = True
        elif c == 0x5C:
            backslash = True
        elif _is_control(c) or c == 0x0A:
            control = True
    if bare:
        out.extend(Span(bytes))
    elif not control and not backslash and not double:
        _append_quoted(out, bytes, False)
    elif not control and not single:
        out.append(0x27)
        out.extend(Span(bytes))
        out.append(0x27)
    else:
        _append_quoted(out, bytes, False)


def _append_string(mut out: List[UInt8], text: String):
    """`text` as the crate writes a string value: in the first of these forms
    that fits it: a basic string with nothing to escape but tabs, a literal
    string, a multi-line basic string, a multi-line literal string; else an
    escaped basic string, or an escaped multi-line one when it holds a line
    feed."""
    var bytes = text.as_bytes()
    var singles = 0
    var doubles = 0
    var most_singles = 0
    var most_doubles = 0
    var control = False
    var backslash = False
    var newline = False
    for c in bytes:
        singles = singles + 1 if c == 0x27 else 0
        doubles = doubles + 1 if c == 0x22 else 0
        most_singles = max(most_singles, singles)
        most_doubles = max(most_doubles, doubles)
        if c == 0x5C:
            backslash = True
        elif c == 0x0A:
            newline = True
        elif _is_control(c):
            control = True
    if not control and not backslash and most_doubles == 0 and not newline:
        _append_quoted(out, bytes, False)
    elif not control and most_singles == 0 and not newline:
        out.append(0x27)
        out.extend(Span(bytes))
        out.append(0x27)
    elif not control and not backslash and most_doubles <= 2:
        _append_multi_line_basic(out, bytes, newline)
    elif not control and most_singles <= 2:
        _append(out, "'''")
        if newline:
            out.append(0x0A)
        out.extend(Span(bytes))
        _append(out, "'''")
    elif newline:
        _append_multi_line_basic(out, bytes, newline)
    else:
        _append_quoted(out, bytes, False)


def _append_multi_line_basic(
    mut out: List[UInt8], bytes: Span[UInt8, _], newline: Bool
):
    _append(out, '"""')
    if newline:
        out.append(0x0A)
    _append_escaped(out, bytes, True)
    _append(out, '"""')


def _append_quoted(
    mut out: List[UInt8], bytes: Span[UInt8, _], multi_line: Bool
):
    out.append(0x22)
    _append_escaped(out, bytes, multi_line)
    out.append(0x22)


def _append_escaped(
    mut out: List[UInt8], bytes: Span[UInt8, _], multi_line: Bool
):
    """The body of a basic string: `"`, `\\` and control characters escaped
    (a tab too), as the crate escapes them. A multi-line body keeps its line
    feeds and escapes only the third `"` of a run."""
    var quotes = 0
    var most = 2 if multi_line else 0
    for c in bytes:
        if c == 0x22:
            quotes += 1
            if quotes > most:
                _append(out, '\\"')
                quotes = 0
            else:
                out.append(c)
            continue
        quotes = 0
        if c == 0x08:
            _append(out, "\\b")
        elif c == 0x09:
            _append(out, "\\t")
        elif c == 0x0A:
            if multi_line:
                out.append(c)
            else:
                _append(out, "\\n")
        elif c == 0x0C:
            _append(out, "\\f")
        elif c == 0x0D:
            _append(out, "\\r")
        elif c == 0x5C:
            _append(out, "\\\\")
        elif c <= 0x1F or c == 0x7F:
            _append(out, "\\u00")
            out.append(_hex_digit(c >> 4))
            out.append(_hex_digit(c & 0x0F))
        else:
            out.append(c)
