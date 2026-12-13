# =============================================================================
# hostkeeper_hook/report.mojo -- the JSON object a step writes as the last
# line of its standard output.
# =============================================================================
#
#   {"class":"release","detail":"...","promotion_pending":false,
#    "reason":"...","retry_after_secs":300,"reversible":true}
#
# The updater reads the last line leniently: a missing or malformed line is
# `{}`, a `release` failure of a step that can still be undone with nothing
# pending. `Report.to_line` writes the line byte for byte as the Rust crate
# `js-update-hook` writes it: keys in byte order, `class`, `reversible` and
# `promotion_pending` always, the others when set, no spaces, strings escaped
# as serde_json escapes them (komira's `json` writes the same escapes).
# =============================================================================

from json import write_json_string

comptime MAX_REASON_LEN = 64
"""The longest `reason` token, in bytes."""


def is_reason_token(reason: String) -> Bool:
    """Whether `reason` is a token the updater accepts: lowercase ASCII
    letters, digits and `_`, one to `MAX_REASON_LEN` bytes."""
    var n = reason.byte_length()
    if n < 1 or n > MAX_REASON_LEN:
        return False
    for b in reason.as_bytes():
        var lower = b >= UInt8(ord("a")) and b <= UInt8(ord("z"))
        var digit = b >= UInt8(ord("0")) and b <= UInt8(ord("9"))
        if not (lower or digit or b == UInt8(ord("_"))):
            return False
    return True


trait ReasonToken(Deinitable, ImplicitlyCopyable, Movable):
    """The machine-readable reasons a hook gives: a closed set of its own,
    so a token cannot be misspelt or too long. Each hook checks its every
    token against `is_reason_token` in a test."""

    def as_str(self) -> StaticString:
        """The token in the JSON."""
        ...


@fieldwise_init
struct Class(Equatable, ImplicitlyCopyable, Writable):
    """Whom a failure is blamed on (it decides whether the fleet rolls
    back)."""

    var _value: Int

    comptime RELEASE = Class(0)
    """The new version is wrong. The default."""
    comptime ENVIRONMENT = Class(1)
    """Something remote or shared failed (an unreachable server); the release
    may be fine."""

    def as_str(self) -> StaticString:
        """The word in the JSON."""
        if self._value == 0:
            return "release"
        return "environment"

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.as_str())


struct Report[R: ReasonToken](Copyable, Movable):
    """What a step tells the updater besides its exit code, with the reasons
    `R` of its hook. `Report[R]()` says nothing: `{}` to the updater."""

    var class_: Class
    """Whom a failure is blamed on (`class` in the JSON)."""
    var reason: Optional[Self.R]
    """A short token; prose goes in `detail`."""
    var retry_after_secs: Optional[UInt64]
    """With exit 75: when the updater may order the host again."""
    var reversible: Bool
    """Whether the hook can still undo what it has done. A step that says
    `False` is the commit."""
    var promotion_pending: Bool
    """Set by `verify`: serving, but not yet fully its own."""
    var detail: Optional[String]
    """A short text for the log and the alert."""

    def __init__(out self):
        """The report of a step that says nothing: a reversible `release`
        failure with no reason, no retry, nothing pending and no text."""
        self.class_ = Class.RELEASE
        self.reason = None
        self.retry_after_secs = None
        self.reversible = True
        self.promotion_pending = False
        self.detail = None

    @staticmethod
    def failure(reason: Self.R, var detail: String) -> Self:
        """A `release` failure with a reason and a text."""
        var report = Self()
        report.reason = reason
        report.detail = detail^
        return report^

    def to_line(self) -> String:
        """The line to print: one JSON object, no newline. `class`,
        `reversible` and `promotion_pending` are always there; the others
        when set. The keys are in byte order, as serde_json's map writes
        them."""
        var out = List[UInt8]()
        _put(out, '{"class":"')
        _put(out, self.class_.as_str())
        _put(out, '"')
        if self.detail:
            _put(out, ',"detail":')
            write_json_string(out, self.detail.value())
        _put(out, ',"promotion_pending":')
        _put(out, "true" if self.promotion_pending else "false")
        if self.reason:
            _put(out, ',"reason":')
            write_json_string(out, String(self.reason.value().as_str()))
        if self.retry_after_secs:
            _put(out, ',"retry_after_secs":')
            _put(out, String(self.retry_after_secs.value()))
        _put(out, ',"reversible":')
        _put(out, "true" if self.reversible else "false")
        _put(out, "}")
        return String(from_utf8_lossy=Span(out))

    def write_line(self, mut writer: Some[Writer]):
        """Writes the line and a newline: what a step does last, to its
        standard output."""
        writer.write(self.to_line(), "\n")


def _put(mut out: List[UInt8], text: String):
    for b in text.as_bytes():
        out.append(b)
