# =============================================================================
# app_framework/settings.mojo: what an app declares about its own settings,
#   and the grammar of every value a flag can carry.
# =============================================================================
#
# A setting declaration names a value the app needs, its type, whether the app
# may start without it, and a description `--help` prints. The flag is the
# name with `_` turned into `-`: `database_url` is `--database-url`.
#
#   name         ^[a-z][a-z0-9]*(_[a-z0-9]+)*$, 1 to 64 bytes
#   kind         string, integer, boolean, duration, url or secret_ref
#   required     False: the app starts without it and turns the feature off
#   description  1 to 200 code points, no control character
#
# The value grammars, as a flag carries them:
#
#   string      1 to 4096 bytes of UTF-8 holding no Cc character
#               (U+0000 to U+001F, U+007F to U+009F)
#   integer     -?(0|[1-9][0-9]*) within the signed 64-bit range; -0 refused
#   boolean     true or false
#   duration    (0|[1-9][0-9]*) and one unit, s, m or h; at most 2^31
#               seconds; no compound form (1h30m)
#   url         an absolute URI (a scheme, `:`, and a non-empty rest) of
#               printable ASCII, at most 4096 bytes; a password in it
#               (`user:pass@`) is refused: a credential is a secret_ref
#   secret_ref  1 to 1024 bytes of printable ASCII: a reference the app
#               resolves in its secret store, never the secret itself
#
# The four environment settings are stricter `https` URLs (see
# `check_environment_url`): a host of lowercase DNS labels, an optional port,
# an optional path (none for the issuer), no query, no fragment, no userinfo
# and no trailing `/`, at most 2048 bytes.
#
# Every refusal names the flag and never repeats the value: a value may be a
# mistyped secret.
#
# ENCAPSULATION: `String`, `Bool`, `Int` and `Int64` in and out. No pointer
# crosses this file's API.
# =============================================================================


comptime _STRING: Int = 0
comptime _INTEGER: Int = 1
comptime _BOOLEAN: Int = 2
comptime _DURATION: Int = 3
comptime _URL: Int = 4
comptime _SECRET_REF: Int = 5

# The longest value of each kind, in bytes.
comptime SETTING_STRING_MAX_BYTES: Int = 4096
comptime SETTING_URL_MAX_BYTES: Int = 4096
comptime SETTING_SECRET_REF_MAX_BYTES: Int = 1024
# The longest setting name, in bytes, and description, in code points.
comptime SETTING_NAME_MAX_BYTES: Int = 64
comptime SETTING_DESCRIPTION_MAX_CODE_POINTS: Int = 200
# The longest duration, in seconds (2^31).
comptime SETTING_DURATION_MAX_S: Int64 = 2147483648
# The longest environment URL, in bytes.
comptime ENVIRONMENT_URL_MAX_BYTES: Int = 2048


def _refuse(reason: String) raises:
    raise Error(String("app_framework: ") + reason)


struct SettingType(ImplicitlyCopyable, Movable, Equatable):
    """The type of a declared setting: one of the six the record allows."""

    var _tag: Int

    def __init__(out self, *, _tag: Int):
        self._tag = _tag

    @staticmethod
    def string() -> SettingType:
        return SettingType(_tag=_STRING)

    @staticmethod
    def integer() -> SettingType:
        return SettingType(_tag=_INTEGER)

    @staticmethod
    def boolean() -> SettingType:
        return SettingType(_tag=_BOOLEAN)

    @staticmethod
    def duration() -> SettingType:
        return SettingType(_tag=_DURATION)

    @staticmethod
    def url() -> SettingType:
        return SettingType(_tag=_URL)

    @staticmethod
    def secret_ref() -> SettingType:
        return SettingType(_tag=_SECRET_REF)

    def name(self) -> String:
        """The type as the record spells it (`string`, ..., `secret_ref`)."""
        if self._tag == _STRING:
            return String("string")
        if self._tag == _INTEGER:
            return String("integer")
        if self._tag == _BOOLEAN:
            return String("boolean")
        if self._tag == _DURATION:
            return String("duration")
        if self._tag == _URL:
            return String("url")
        return String("secret_ref")

    def placeholder(self) -> String:
        """What `--help` writes after `=` for a value of this type."""
        if self._tag == _STRING:
            return String("TEXT")
        if self._tag == _INTEGER:
            return String("INTEGER")
        if self._tag == _BOOLEAN:
            return String("true|false")
        if self._tag == _DURATION:
            return String("DURATION")
        if self._tag == _URL:
            return String("URL")
        return String("REF")

    def __eq__(self, other: Self) -> Bool:
        return self._tag == other._tag

    def __ne__(self, other: Self) -> Bool:
        return self._tag != other._tag


struct SettingDeclaration(Copyable, Movable):
    """One setting the app declares (see the file header). The constructor
    checks the name's grammar and the description; `AppFlags.parse` checks
    the list (no name twice, no name of the library's own flags)."""

    var name: String
    var kind: SettingType
    var required: Bool
    var description: String

    def __init__(
        out self,
        *,
        var name: String,
        kind: SettingType,
        required: Bool,
        var description: String,
    ) raises:
        """Raises `app_framework: ...` for a name outside the grammar or a
        description that is empty, longer than 200 code points or holds a
        control character."""
        if not is_setting_name(name):
            _refuse(
                String("a setting name is not lowercase words joined by")
                + String(" single underscores (1 to 64 bytes)")
            )
        if not _is_description(description):
            _refuse(
                String("the description of setting ")
                + name
                + String(" is not 1 to 200 code points without a control")
                + String(" character")
            )
        self.name = name^
        self.kind = kind
        self.required = required
        self.description = description^

    def flag(self) -> String:
        """The flag that carries the setting: `--` and the name with `_`
        turned into `-`."""
        return flag_of(self.name)


def flag_of(setting_name: String) -> String:
    """`--` and `setting_name` with every `_` turned into `-`."""
    return String("--") + setting_name.replace(String("_"), String("-"))


def _is_lower_alnum(c: UInt8) -> Bool:
    return (c >= UInt8(0x61) and c <= UInt8(0x7A)) or (
        c >= UInt8(0x30) and c <= UInt8(0x39)
    )


def _is_digit(c: UInt8) -> Bool:
    return c >= UInt8(0x30) and c <= UInt8(0x39)


def is_setting_name(name: String) -> Bool:
    """True when `name` matches `^[a-z][a-z0-9]*(_[a-z0-9]+)*$` and is 1 to 64
    bytes."""
    var b = name.as_bytes()
    if len(b) == 0 or len(b) > SETTING_NAME_MAX_BYTES:
        return False
    if b[0] < UInt8(0x61) or b[0] > UInt8(0x7A):
        return False
    for i in range(len(b)):
        if b[i] == UInt8(0x5F):  # '_'
            if i == len(b) - 1 or b[i + 1] == UInt8(0x5F):
                return False
        elif not _is_lower_alnum(b[i]):
            return False
    return True


def _no_control(b: Span[UInt8, _]) -> Bool:
    """True when `b` (UTF-8) holds no Cc character."""
    for i in range(len(b)):
        if b[i] < UInt8(0x20) or b[i] == UInt8(0x7F):
            return False
        # U+0080 to U+009F are 0xC2 0x80 to 0xC2 0x9F in UTF-8.
        if b[i] == UInt8(0xC2) and i + 1 < len(b):
            if b[i + 1] >= UInt8(0x80) and b[i + 1] <= UInt8(0x9F):
                return False
    return True


def _is_description(text: String) -> Bool:
    var b = text.as_bytes()
    var points = 0
    for i in range(len(b)):
        if (b[i] & UInt8(0xC0)) != UInt8(0x80):
            points += 1
    return (
        _no_control(b)
        and points >= 1
        and points <= SETTING_DESCRIPTION_MAX_CODE_POINTS
    )


def _printable_ascii(b: Span[UInt8, _], allow_space: Bool) -> Bool:
    for i in range(len(b)):
        var low = UInt8(0x20) if allow_space else UInt8(0x21)
        if b[i] < low or b[i] > UInt8(0x7E):
            return False
    return True


def check_setting_value(flag: String, kind: SettingType, value: String) raises:
    """Refuse `value` unless it is a value of `kind` (see the file header).
    The message names `flag` and never the value."""
    var b = value.as_bytes()
    if kind == SettingType.string():
        if len(b) > SETTING_STRING_MAX_BYTES or not _no_control(b):
            _refuse(
                flag
                + String(" is not 1 to 4096 bytes of text without a control")
                + String(" character")
            )
    elif kind == SettingType.integer():
        _ = parse_setting_integer(flag, value)
    elif kind == SettingType.boolean():
        _ = parse_setting_boolean(flag, value)
    elif kind == SettingType.duration():
        _ = parse_setting_duration_s(flag, value)
    elif kind == SettingType.url():
        _check_setting_url(flag, value)
    else:
        if len(b) > SETTING_SECRET_REF_MAX_BYTES or not _printable_ascii(
            b, True
        ):
            _refuse(
                flag
                + String(" is not a secret reference (1 to 1024 bytes of")
                + String(" printable ASCII)")
            )


def parse_setting_integer(flag: String, value: String) raises -> Int64:
    """`-?(0|[1-9][0-9]*)` within the signed 64-bit range; `-0` refused."""
    var b = value.as_bytes()
    var bad = flag + String(" is not an integer in the signed 64-bit range")
    var negative = value.startswith(String("-"))
    var at = 1 if negative else 0
    var digits = len(b) - at
    if digits < 1 or digits > 19:
        _refuse(bad)
    if b[at] == UInt8(0x30) and (digits > 1 or negative):
        _refuse(bad)
    var n = UInt64(0)
    for i in range(at, len(b)):
        if not _is_digit(b[i]):
            _refuse(bad)
        n = n * UInt64(10) + UInt64(Int(b[i]) - 0x30)
    if negative:
        if n > UInt64(9223372036854775808):
            _refuse(bad)
        if n == UInt64(9223372036854775808):
            return -Int64(9223372036854775807) - Int64(1)
        return -(n.cast[DType.int64]())
    if n > UInt64(9223372036854775807):
        _refuse(bad)
    return n.cast[DType.int64]()


def parse_setting_boolean(flag: String, value: String) raises -> Bool:
    """`true` or `false`, exactly."""
    if value != "true" and value != "false":
        _refuse(flag + String(" is not true or false"))
    return value == "true"


def parse_setting_duration_s(flag: String, value: String) raises -> Int64:
    """`(0|[1-9][0-9]*)` and one unit (`s`, `m`, `h`), in seconds, at most
    2^31."""
    var b = value.as_bytes()
    var bad = (
        flag
        + String(" is not a duration (digits and one unit, s, m or h, at")
        + String(" most 2^31 seconds)")
    )
    var digits = len(b) - 1
    if digits < 1 or digits > 10:
        _refuse(bad)
    var unit = b[len(b) - 1]
    var scale = Int64(0)
    if unit == UInt8(0x73):  # 's'
        scale = Int64(1)
    elif unit == UInt8(0x6D):  # 'm'
        scale = Int64(60)
    elif unit == UInt8(0x68):  # 'h'
        scale = Int64(3600)
    else:
        _refuse(bad)
    if b[0] == UInt8(0x30) and digits > 1:
        _refuse(bad)
    var n = Int64(0)
    for i in range(digits):
        if not _is_digit(b[i]):
            _refuse(bad)
        n = n * Int64(10) + Int64(Int(b[i]) - 0x30)
    # n < 10^10 and scale <= 3600, so the product fits.
    var seconds = n * scale
    if seconds > SETTING_DURATION_MAX_S:
        _refuse(bad)
    return seconds


def _is_scheme(b: Span[UInt8, _], end: Int) -> Bool:
    if end < 1:
        return False
    var c0 = b[0] | UInt8(0x20)
    if c0 < UInt8(0x61) or c0 > UInt8(0x7A):
        return False
    for i in range(1, end):
        var c = b[i]
        var letter = (c | UInt8(0x20)) >= UInt8(0x61) and (
            c | UInt8(0x20)
        ) <= UInt8(0x7A)
        if not (
            letter
            or _is_digit(c)
            or c == UInt8(0x2B)  # '+'
            or c == UInt8(0x2E)  # '.'
            or c == UInt8(0x2D)  # '-'
        ):
            return False
    return True


def _check_setting_url(flag: String, value: String) raises:
    var b = value.as_bytes()
    if len(b) > SETTING_URL_MAX_BYTES or not _printable_ascii(b, False):
        _refuse(flag + String(" is not an absolute URI of printable ASCII"))
    var colon = value.find(String(":")).or_else(-1)
    if not _is_scheme(b, colon) or colon == len(b) - 1:
        _refuse(flag + String(" is not an absolute URI (a scheme, :, the rest)"))
    var start = colon + 1
    if start + 1 < len(b) and b[start] == UInt8(0x2F) and b[start + 1] == UInt8(
        0x2F
    ):
        var end = start + 2
        while end < len(b):
            var c = b[end]
            if c == UInt8(0x2F) or c == UInt8(0x3F) or c == UInt8(0x23):
                break
            end += 1
        var at = -1
        for i in range(start + 2, end):
            if b[i] == UInt8(0x40):  # '@'
                at = i
        for i in range(start + 2, at):
            if b[i] == UInt8(0x3A):  # ':' in the userinfo
                _refuse(
                    flag
                    + String(" carries a password: a credential is a")
                    + String(" secret_ref")
                )


def _is_hex(c: UInt8) -> Bool:
    var low = c | UInt8(0x20)
    return _is_digit(c) or (low >= UInt8(0x61) and low <= UInt8(0x66))


def _is_path_char(c: UInt8) -> Bool:
    # RFC 3986 unreserved and reserved characters, without `#`, `@`, `?`
    # (no fragment, no userinfo-looking text, no query) and `%` (checked
    # with its two hex digits by the caller).
    if _is_digit(c):
        return True
    var low = c | UInt8(0x20)
    if low >= UInt8(0x61) and low <= UInt8(0x7A):
        return True
    var allowed = String("-._~:/[]!$&'()*+,;=")
    var a = allowed.as_bytes()
    for i in range(len(a)):
        if a[i] == c:
            return True
    return False


def check_environment_url(flag: String, value: String, path_allowed: Bool) raises:
    """Refuse `value` unless it is an environment URL: `https://`, a host of
    DNS labels (each 1 to 63 of `a-z`, `0-9`, `-`, not starting or ending
    with `-`; the last starting with a letter), an optional port 1 to 65535
    with no leading zero, and, when `path_allowed`, an optional path. No
    query, fragment, userinfo or trailing `/`; at most 2048 bytes. The
    message names `flag`, never the value."""
    var b = value.as_bytes()
    if len(b) > ENVIRONMENT_URL_MAX_BYTES:
        _refuse(flag + String(" is longer than 2048 bytes"))
    if not value.startswith(String("https://")):
        _refuse(flag + String(" is not an https URL"))
    var i = 8
    var host_start = i
    while i < len(b) and b[i] != UInt8(0x3A) and b[i] != UInt8(0x2F):
        i += 1
    _check_host(flag, b, host_start, i)
    if i < len(b) and b[i] == UInt8(0x3A):  # ':'
        var port_start = i + 1
        i = port_start
        while i < len(b) and b[i] != UInt8(0x2F):
            i += 1
        _check_port(flag, b, port_start, i)
    if i == len(b):
        return
    # b[i] is '/': a path starts.
    if not path_allowed:
        _refuse(flag + String(" has a path; the issuer is served at its root"))
    if b[len(b) - 1] == UInt8(0x2F):
        _refuse(flag + String(" ends with /"))
    var j = i
    while j < len(b):
        var c = b[j]
        if c == UInt8(0x25):  # '%'
            if j + 2 >= len(b) or not _is_hex(b[j + 1]) or not _is_hex(
                b[j + 2]
            ):
                _refuse(flag + String(" has a % not followed by two hex digits"))
            j += 3
            continue
        if not _is_path_char(c):
            _refuse(
                flag
                + String(" has a query, a fragment, an @ or a character a")
                + String(" URL path does not take")
            )
        j += 1


def _check_host(flag: String, b: Span[UInt8, _], start: Int, end: Int) raises:
    var bad = (
        flag
        + String(" has no host of lowercase DNS labels (a-z, 0-9, -; the")
        + String(" last label starting with a letter)")
    )
    if end <= start:
        _refuse(bad)
    var label_start = start
    var i = start
    while i <= end:
        if i == end or b[i] == UInt8(0x2E):  # '.'
            var n = i - label_start
            if n < 1 or n > 63:
                _refuse(bad)
            if b[label_start] == UInt8(0x2D) or b[i - 1] == UInt8(0x2D):
                _refuse(bad)
            # Labels hold only a-z, 0-9 and -, and none starts with -.
            if i == end and _is_digit(b[label_start]):
                _refuse(bad)
            label_start = i + 1
        elif not (_is_lower_alnum(b[i]) or b[i] == UInt8(0x2D)):
            _refuse(bad)
        i += 1


def _check_port(flag: String, b: Span[UInt8, _], start: Int, end: Int) raises:
    var bad = flag + String(" has a port that is not 1 to 65535")
    var n = end - start
    if n < 1 or n > 5 or b[start] == UInt8(0x30):
        _refuse(bad)
    var port = 0
    for i in range(start, end):
        if not _is_digit(b[i]):
            _refuse(bad)
        port = port * 10 + (Int(b[i]) - 0x30)
    if port > 65535:
        _refuse(bad)
