# =============================================================================
# hostkeeper_hook/step.mojo -- the steps of the hook contract, by the words
# the updater puts on the command line.
# =============================================================================
#
# `Step` is one of the five steps of an update, `MaintenanceStep` one of the
# two of a maintenance run. Their words are parsed exactly (case and all);
# any other word is an `UnknownStep` that quotes it.
# =============================================================================


@fieldwise_init
struct Step(Equatable, ImplicitlyCopyable, Writable):
    """One of the five steps, in the order a successful update runs them, or
    one of the three steps the updater runs alone: `UNINSTALL`, `DRAIN` and
    `RESUME`. `all()` and `parse` know the five only; the updater's table
    (`next`) and the conformance harness know all eight."""

    var _value: Int

    comptime PREPARE = Step(0)
    """Check the host can take the update and make it ready; nothing a
    client sees changes."""
    comptime CUTOVER = Step(1)
    """The visible change."""
    comptime VERIFY = Step(2)
    """Observe that the new version serves."""
    comptime ROLLBACK = Step(3)
    """Undo what `prepare` and `cutover` did, as far as they can be undone."""
    comptime CLEANUP = Step(4)
    """Remove what only the update needed."""
    comptime UNINSTALL = Step(5)
    """No step of an update: run once, from the installed release, when the
    service is removed from the host."""
    comptime DRAIN = Step(6)
    """No step of an update: a maintenance run takes the service out of
    service with it (`MaintenanceStep.DRAIN` on the hook's side)."""
    comptime RESUME = Step(7)
    """No step of an update: a maintenance run puts the service back with it
    (`MaintenanceStep.RESUME` on the hook's side)."""

    @staticmethod
    def all() -> List[Step]:
        """Every step, in the order of the contract's table."""
        return [Step.PREPARE, Step.CUTOVER, Step.VERIFY, Step.ROLLBACK, Step.CLEANUP]

    def name(self) -> StaticString:
        """The word the updater puts on the command line."""
        if self._value == 0:
            return "prepare"
        if self._value == 1:
            return "cutover"
        if self._value == 2:
            return "verify"
        if self._value == 3:
            return "rollback"
        if self._value == 4:
            return "cleanup"
        if self._value == 5:
            return "uninstall"
        if self._value == 6:
            return "drain"
        return "resume"

    @staticmethod
    def parse(word: String) raises UnknownStep -> Step:
        """The step whose word is `word`, exactly."""
        for step in Step.all():
            if step.name() == word:
                return step
        raise UnknownStep(word)

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.name())


@fieldwise_init
struct MaintenanceStep(Equatable, ImplicitlyCopyable, Writable):
    """One of the two steps of a maintenance run: they take the service out
    of service and put it back, around work on the host that is not an
    update of the service. A package's manifest names them, and the updater
    runs each alone, with a params file of its own."""

    var _value: Int

    comptime DRAIN = MaintenanceStep(0)
    """Take the service out of service, and return once it has no work."""
    comptime RESUME = MaintenanceStep(1)
    """Put the service back."""

    @staticmethod
    def all() -> List[MaintenanceStep]:
        """Both steps, in the order a maintenance run runs them."""
        return [MaintenanceStep.DRAIN, MaintenanceStep.RESUME]

    def name(self) -> StaticString:
        """The word the updater puts on the command line."""
        if self._value == 0:
            return "drain"
        return "resume"

    @staticmethod
    def parse(word: String) raises UnknownStep -> MaintenanceStep:
        """The step whose word is `word`, exactly."""
        for step in MaintenanceStep.all():
            if step.name() == word:
                return step
        raise UnknownStep(word)

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.name())


struct UnknownStep(Copyable, Movable, Writable):
    """A word that is not one of the hook's steps. It writes
    `unknown step "<word>"`, the word quoted as Rust's `{:?}` quotes it."""

    var word: String
    """The word as it was given."""

    def __init__(out self, var word: String):
        self.word = word^

    def write_to(self, mut writer: Some[Writer]):
        writer.write("unknown step ", _debug_quoted(self.word))


def _debug_quoted(text: String) -> String:
    """`text` in double quotes as Rust's `{:?}` writes a string: `"` and `\\`
    escaped with a backslash, tab, carriage return, line feed and NUL as
    `\\t`, `\\r`, `\\n`, `\\0`, and as `\\u{h}` in lowercase hex every
    other control character (C0, DEL, C1), the format characters (`Cf`:
    soft hyphen, zero-width spaces and joiners, the bidi marks, embeddings,
    overrides and isolates, the byte order mark, tags), the line and
    paragraph separators and the private-use characters; every other
    character as it is. Rust also escapes unassigned code points and a
    leading combining mark, which this leaves as they are."""
    var out = String('"')
    for c in text.codepoints():
        var cp = Int(c.to_u32())
        if cp == 0x22 or cp == 0x5C:
            out += "\\" + String(c)
        elif cp == 0x09:
            out += "\\t"
        elif cp == 0x0D:
            out += "\\r"
        elif cp == 0x0A:
            out += "\\n"
        elif cp == 0x00:
            out += "\\0"
        elif cp < 0x20 or cp == 0x7F or _escaped(cp):
            out += "\\u{" + _lower_hex(cp) + "}"
        else:
            out += String(c)
    out += '"'
    return out^


# The non-ASCII characters Rust's `{:?}` writes as `\\u{..}`, as inclusive
# ranges, each `low, high` on one line: C1 controls, format characters (`Cf`), the line and paragraph
# separators, private use. Sorted, one range per line.
comptime _ESCAPED_RANGES: List[Int] = [
    0x80, 0x9F,
    0xAD, 0xAD,
    0x600, 0x605,
    0x61C, 0x61C,
    0x6DD, 0x6DD,
    0x70F, 0x70F,
    0x8E2, 0x8E2,
    0x180E, 0x180E,
    0x200B, 0x200F,
    0x2028, 0x202E,
    0x2060, 0x2064,
    0x2066, 0x206F,
    0xE000, 0xF8FF,
    0xFEFF, 0xFEFF,
    0xFFF9, 0xFFFB,
    0x110BD, 0x110BD,
    0x110CD, 0x110CD,
    0x13430, 0x1343F,
    0x1BCA0, 0x1BCA3,
    0x1D173, 0x1D17A,
    0xE0001, 0xE0001,
    0xE0020, 0xE007F,
    0xF0000, 0x10FFFF,
]


def _escaped(cp: Int) -> Bool:
    """Whether Rust's `{:?}` writes the non-ASCII character `cp` as
    `\\u{..}` (`_ESCAPED_RANGES`)."""
    var ranges = materialize[_ESCAPED_RANGES]()
    for i in range(0, len(ranges), 2):
        if cp >= ranges[i] and cp <= ranges[i + 1]:
            return True
    return False


def _lower_hex(value: Int) -> String:
    """`value` (not negative) in lowercase hex, without leading zeros."""
    var digits = "0123456789abcdef".as_bytes()
    var reversed = List[UInt8]()
    var rest = value
    while True:
        reversed.append(digits[rest % 16])
        rest //= 16
        if rest == 0:
            break
    var out = List[UInt8]()
    for k in range(len(reversed) - 1, -1, -1):
        out.append(reversed[k])
    return String(from_utf8_lossy=Span(out))
