# =============================================================================
# hostkeeper_hook/line.mojo -- the updater's reading of the last line a step
# writes.
# =============================================================================
#
#   {"class":"release","detail":"...","promotion_pending":false,
#    "reason":"...","retry_after_secs":300,"reversible":true}
#
# `StepReport` is what the updater makes of the line (Rust's `Report` of the
# crate `hostkeeper-hook`). The updater reads the last line leniently
# (`StepReport.read`), field by field: a missing line, or one that is not a
# JSON object, is `{}` (a `release` failure class, a step that can still be
# undone, nothing pending); in an object, each invalid field takes its
# default and is reported as a warning, except a `reversible` that is present
# and not a boolean, which reads as `false`. The strict read
# (`StepReport.from_stdout`) refuses a line that is not a JSON object and any
# invalid field; the conformance harness uses it.
#
# The generic `Report[R]` of report.mojo is the writer of a hook that always
# prints `reversible`; this struct also remembers whether the line stated it
# (`reversible_stated`), which `next` needs: a step that leaves the field out
# is an old hook and is never rolled back after a failed `cleanup`.
# =============================================================================

from json import JsonValue, parse_json_value, write_json_string

from hostkeeper_hook.report import MAX_REASON_LEN, Class, is_reason_token
from hostkeeper_hook.step import _debug_quoted

comptime REASON_LEASES_LIVE = "leases_live"
"""The `reason` a hook gives with exit 75 (class `environment`) when the host
holds live leases it will not cut. The hook decides it in `prepare`, after
undoing what it placed; the updater never decides it."""

comptime REASON_PACKAGE_MANAGER_BUSY = "package_manager_busy"
"""The `reason` of a step that found the host's package manager locked for as
long as it waits (exit 75, class `environment`): the host's condition, which
a later order passes. A `rollback` still deferred with it once its window has
passed, nothing committed, ends the update deferred rather than in a halt."""


@fieldwise_init
struct LineErrorKind(Equatable, ImplicitlyCopyable, Writable):
    """Why the last line was not read."""

    var _value: Int

    comptime MISSING = LineErrorKind(0)
    """The step wrote no last line."""
    comptime MALFORMED = LineErrorKind(1)
    """The last line is not the report object."""
    comptime BAD_REASON = LineErrorKind(2)
    """The `reason` is not a token."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("missing")
        elif self._value == 1:
            writer.write("malformed")
        else:
            writer.write("bad_reason")


struct LineError(Copyable, Equatable, Movable, Writable):
    """Why the last line was not read. It writes the text of the Rust
    crate's error."""

    var kind: LineErrorKind
    """Which way it failed."""
    var text: String
    """`MALFORMED`: the cause; `BAD_REASON`: the reason as given; `MISSING`:
    empty."""

    def __init__(out self, kind: LineErrorKind, var text: String):
        self.kind = kind
        self.text = text^

    @staticmethod
    def missing() -> LineError:
        """The step wrote no last line."""
        return LineError(LineErrorKind.MISSING, String())

    @staticmethod
    def malformed(var text: String) -> LineError:
        """The last line is not the report object, because of `text`."""
        return LineError(LineErrorKind.MALFORMED, text^)

    @staticmethod
    def bad_reason(var reason: String) -> LineError:
        """The `reason` `reason` is not a token."""
        return LineError(LineErrorKind.BAD_REASON, reason^)

    def __eq__(self, other: Self) -> Bool:
        return self.kind == other.kind and self.text == other.text

    def write_to(self, mut writer: Some[Writer]):
        if self.kind == LineErrorKind.MISSING:
            writer.write("the step wrote no last line")
        elif self.kind == LineErrorKind.MALFORMED:
            writer.write("the last line is not the report object: ", self.text)
        else:
            writer.write(
                "reason ",
                _debug_quoted(self.text),
                " is not a token of [a-z0-9_], 1 to ",
                MAX_REASON_LEN,
                " bytes",
            )


struct StepReport(Copyable, Equatable, Movable, Writable):
    """What a step tells the updater besides its exit code, as the updater
    reads it. `StepReport()` is the report of a step that wrote nothing:
    `{}`."""

    var class_: Class
    """Whom a failure is blamed on."""
    var reason: Optional[String]
    """A short machine-readable token (`is_reason_token`); prose goes in
    `detail`."""
    var retry_after_secs: Optional[UInt64]
    """Used with exit 75: when the updater may order the host again."""
    var reversible: Bool
    """Whether the hook can still undo what it has done. A step that says
    `False` is the commit. Absent means `True`."""
    var reversible_stated: Bool
    """The line stated `reversible` (true or false) rather than leaving it
    out. A step that leaves it out is an old hook, and `next` never rolls back
    after a failed `cleanup` on its account."""
    var promotion_pending: Bool
    """Set by `verify`: serving, but not yet fully its own."""
    var detail: Optional[String]
    """A short text for the log and the alert."""

    def __init__(out self):
        """The report of a step that wrote nothing: a reversible `release`
        failure, `reversible` not stated, nothing else set."""
        self.class_ = Class.RELEASE
        self.reason = None
        self.retry_after_secs = None
        self.reversible = True
        self.reversible_stated = False
        self.promotion_pending = False
        self.detail = None

    @staticmethod
    def parse_line(line: String) raises LineError -> StepReport:
        """Reads one line as the report object, strictly. Only a JSON object
        is one: an array is refused even when it lists every field."""
        var value = JsonValue.null()
        try:
            value = parse_json_value(line)
        except why:
            raise LineError.malformed(String(why))
        if not value.is_object():
            raise LineError.malformed("not a JSON object")
        # The members are read in byte order of their names, as serde reads
        # the map of a parsed object, so the first refusal is the same one.
        var class_ = _strict_class(value)
        var detail = _strict_text(value, "detail")
        var promotion_pending = _strict_bool(value, "promotion_pending")
        var reason = _strict_text(value, "reason")
        var retry_after_secs = _strict_u64(value, "retry_after_secs")
        var stated = _member(value, "reversible")
        var reversible = True
        var reversible_stated = False
        if stated:
            reversible_stated = True
            if stated.value().is_null():
                reversible = False
            else:
                reversible = _bool_of(stated.value())
        if reason:
            if not is_reason_token(reason.value()):
                raise LineError.bad_reason(reason.value().copy())
        var report = StepReport()
        report.class_ = class_
        report.reason = reason^
        report.retry_after_secs = retry_after_secs^
        report.reversible = reversible
        report.reversible_stated = reversible_stated
        report.promotion_pending = False
        if promotion_pending:
            report.promotion_pending = promotion_pending.value()
        report.detail = detail^
        return report^

    @staticmethod
    def from_stdout(stdout: String) raises LineError -> StepReport:
        """Reads the last non-blank line of `stdout`, strictly."""
        var line = _last_line(stdout)
        if not line:
            raise LineError.missing()
        return StepReport.parse_line(line.value())

    @staticmethod
    def read(stdout: String) -> StepReport:
        """Reads the last line the way the updater does
        (`read_with_warnings`), dropping the warnings."""
        return StepReport.read_with_warnings(stdout).report.copy()

    @staticmethod
    def read_with_warnings(stdout: String) -> LenientRead:
        """The updater's lenient read: a missing line, or one that is not a
        JSON object, is `{}`; otherwise each field is read on its own, and
        one that is invalid (not a token, the wrong type, an unknown class)
        takes its default and is reported in the warnings. A `reversible`
        that is present and not a boolean reads as `false`: a step that might
        have committed is treated as committed."""
        var line = _last_line(stdout)
        if not line:
            return LenientRead(StepReport(), List[String]())
        var warnings = List[String]()
        var value = JsonValue.null()
        var parsed = True
        try:
            value = parse_json_value(line.value())
        except:
            parsed = False
        if not parsed or not value.is_object():
            warnings.append(
                "the last line is not a JSON object: " + line.value()
            )
            return LenientRead(StepReport(), warnings^)
        var report = StepReport()
        report.class_ = _lenient_class(value, warnings)
        var reason = _lenient_text(value, "reason", warnings)
        if reason:
            if not is_reason_token(reason.value()):
                warnings.append(
                    "reason is not a token of [a-z0-9_]: ignored"
                )
                reason = None
        report.reason = reason^
        var retry = _member(value, "retry_after_secs")
        if retry:
            var secs = _u64_of(retry.value())
            if secs:
                report.retry_after_secs = secs^
            else:
                warnings.append(
                    "retry_after_secs is not a whole number: ignored"
                )
        report.reversible = _lenient_bool(value, "reversible", True, warnings)
        report.reversible_stated = value.has("reversible")
        report.promotion_pending = _lenient_bool(
            value, "promotion_pending", False, warnings
        )
        report.detail = _lenient_text(value, "detail", warnings)
        return LenientRead(report^, warnings^)

    def with_reversible(self, reversible: Bool) -> StepReport:
        """This report with `reversible` stated: the line will carry it,
        true or false."""
        var report = self.copy()
        report.reversible = reversible
        report.reversible_stated = True
        return report^

    def to_line(self) -> String:
        """The line to print: one JSON object, no newline. `class` and
        `promotion_pending` are always there; `reversible` when it was
        stated or is false (a report that leaves it out prints without it, as
        an old hook's does); the others when set. The keys are in byte
        order, as serde_json's map writes them."""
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
            write_json_string(out, self.reason.value())
        if self.retry_after_secs:
            _put(out, ',"retry_after_secs":')
            _put(out, String(self.retry_after_secs.value()))
        if self.reversible_stated or not self.reversible:
            _put(out, ',"reversible":')
            _put(out, "true" if self.reversible else "false")
        _put(out, "}")
        return String(from_utf8_lossy=Span(out))

    def write_line(self, mut writer: Some[Writer]):
        """Writes the line and a newline: what a hook does last, to its
        standard output."""
        writer.write(self.to_line(), "\n")

    def __eq__(self, other: Self) -> Bool:
        return (
            self.class_ == other.class_
            and _same_text(self.reason, other.reason)
            and _same_u64(self.retry_after_secs, other.retry_after_secs)
            and self.reversible == other.reversible
            and self.reversible_stated == other.reversible_stated
            and self.promotion_pending == other.promotion_pending
            and _same_text(self.detail, other.detail)
        )

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            "StepReport(",
            self.to_line(),
            ", reversible_stated: ",
            self.reversible_stated,
            ")",
        )


struct LenientRead(Copyable, Movable):
    """The result of the lenient read: the report and what was wrong with
    the line."""

    var report: StepReport
    """What the updater makes of the line."""
    var warnings: List[String]
    """One text for each field that was ignored, in the order of the fields
    read."""

    def __init__(out self, var report: StepReport, var warnings: List[String]):
        self.report = report^
        self.warnings = warnings^


# --- helpers -----------------------------------------------------------------


def _put(mut out: List[UInt8], text: String):
    for b in text.as_bytes():
        out.append(b)


def _same_text(a: Optional[String], b: Optional[String]) -> Bool:
    if a:
        return Bool(b) and a.value() == b.value()
    return not b


def _same_u64(a: Optional[UInt64], b: Optional[UInt64]) -> Bool:
    if a:
        return Bool(b) and a.value() == b.value()
    return not b


def _last_line(stdout: String) -> Optional[String]:
    """The last line of `stdout` that is not blank (Rust's `lines()`: a
    line ends at a line feed, and a carriage return before it is not part of
    the line)."""
    var pieces = List[String]()
    for piece in stdout.split("\n"):
        pieces.append(String(piece))
    var last = len(pieces) - 1
    for i in range(last, -1, -1):
        var line = pieces[i].copy()
        if i == last and line == "":
            # The text after the final line feed is no line.
            continue
        if i < last and line.endswith("\r"):
            var trimmed = String(line[byte = 0 : line.byte_length() - 1])
            line = trimmed^
        if line.strip().byte_length() > 0:
            return Optional[String](line^)
    return None


def _member(obj: JsonValue, name: String) -> Optional[JsonValue]:
    """The value of the member `name`; of a name that is given twice, the
    last (as serde_json's map keeps it)."""
    var i = len(obj.obj_keys) - 1
    while i >= 0:
        if obj.obj_keys[i] == name:
            return Optional[JsonValue](obj.children[i].copy())
        i -= 1
    return None


def _u64_of(value: JsonValue) -> Optional[UInt64]:
    """The value as a `u64`: a number written as an integer, not negative,
    that fits."""
    if not value.is_integral_number():
        return None
    try:
        if value.serialize().startswith("-"):
            return None
        return Optional[UInt64](value.as_uint64())
    except:
        return None


def _bool_of(value: JsonValue) raises LineError -> Bool:
    """The boolean `value` is; a refusal of any other kind of value."""
    if not value.is_bool():
        raise _invalid_type(value, "a boolean")
    return value.bool_val


def _found(value: JsonValue) -> String:
    """What was found, in the words of serde's type errors."""
    if value.is_bool():
        return "boolean `" + ("true" if value.bool_val else "false") + "`"
    if value.is_number():
        if value.is_integral_number():
            return "integer `" + value.serialize() + "`"
        return "floating point `" + value.serialize() + "`"
    if value.is_string():
        return "string " + _debug_quoted(value.text)
    if value.is_array():
        return "sequence"
    return "map"


def _invalid_type(value: JsonValue, expected: String) -> LineError:
    return LineError.malformed(
        "invalid type: " + _found(value) + ", expected " + expected
    )


def _strict_text(
    obj: JsonValue, name: String
) raises LineError -> Optional[String]:
    """A text field: `None` when absent or null; any other kind of value is
    refused."""
    var member = _member(obj, name)
    if not member:
        return None
    if member.value().is_null():
        return None
    if not member.value().is_string():
        raise _invalid_type(member.value(), "a string")
    return Optional[String](member.value().text)


def _strict_bool(
    obj: JsonValue, name: String
) raises LineError -> Optional[Bool]:
    """A boolean field: `None` when absent or null."""
    var member = _member(obj, name)
    if not member:
        return None
    if member.value().is_null():
        return None
    return Optional[Bool](_bool_of(member.value()))


def _strict_u64(
    obj: JsonValue, name: String
) raises LineError -> Optional[UInt64]:
    """A `u64` field: `None` when absent or null."""
    var member = _member(obj, name)
    if not member:
        return None
    if member.value().is_null():
        return None
    var secs = _u64_of(member.value())
    if not secs:
        var text = member.value().serialize()
        if member.value().is_integral_number() and text.startswith("-"):
            # serde's u64 visitor takes a negative integer as a value out of
            # its range, not as a value of another type.
            raise LineError.malformed(
                "invalid value: " + _found(member.value()) + ", expected u64"
            )
        raise _invalid_type(member.value(), "u64")
    return secs


def _strict_class(obj: JsonValue) raises LineError -> Class:
    """The `class` field: `release` when absent or null."""
    var member = _member(obj, "class")
    if not member:
        return Class.RELEASE
    if member.value().is_null():
        return Class.RELEASE
    if not member.value().is_string():
        # serde reads an enum from a string, or from a map naming its variant.
        raise _invalid_type(member.value(), "string or map")
    var word = member.value().text
    if word == "release":
        return Class.RELEASE
    if word == "environment":
        return Class.ENVIRONMENT
    raise LineError.malformed(
        "unknown variant `"
        + word
        + "`, expected `release` or `environment`"
    )


def _lenient_class(obj: JsonValue, mut warnings: List[String]) -> Class:
    var member = _member(obj, "class")
    if not member:
        return Class.RELEASE
    if member.value().is_string():
        var word = member.value().text
        if word == "release":
            return Class.RELEASE
        if word == "environment":
            return Class.ENVIRONMENT
    warnings.append("class is not release or environment: ignored")
    return Class.RELEASE


def _lenient_text(
    obj: JsonValue, name: String, mut warnings: List[String]
) -> Optional[String]:
    """A text field: `None` when absent, or (with a warning) when not text."""
    var member = _member(obj, name)
    if not member:
        return None
    if member.value().is_string():
        return Optional[String](member.value().text)
    warnings.append(name + " is not text: ignored")
    return None


def _lenient_bool(
    obj: JsonValue, name: String, absent: Bool, mut warnings: List[String]
) -> Bool:
    """A boolean field: `absent` when missing; `False`, with a warning, when
    not a boolean."""
    var member = _member(obj, name)
    if not member:
        return absent
    if member.value().is_bool():
        return member.value().bool_val
    warnings.append(name + " is not a boolean: read as false")
    return False
