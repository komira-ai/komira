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
    """One of the five steps, in the order a successful update runs them."""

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
        return "cleanup"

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
    var bytes = text.as_bytes()
    var n = len(bytes)
    var out = List[UInt8]()
    out.append(0x22)
    var i = 0
    while i < n:
        var c = Int(bytes[i])
        if c == 0x22 or c == 0x5C:
            out.append(0x5C)
            out.append(bytes[i])
            i += 1
            continue
        if c < 0x80:
            if c == 0x09:
                _append_text(out, "\\t")
            elif c == 0x0D:
                _append_text(out, "\\r")
            elif c == 0x0A:
                _append_text(out, "\\n")
            elif c == 0x00:
                _append_text(out, "\\0")
            elif c < 0x20 or c == 0x7F:
                _append_text(out, "\\u{" + _lower_hex(c) + "}")
            else:
                out.append(bytes[i])
            i += 1
            continue
        # A `String` holds UTF-8: decode one character.
        var width = 2 if c < 0xE0 else (3 if c < 0xF0 else 4)
        if i + width > n:
            width = n - i
        var cp = c & (0x1F if width == 2 else (0x0F if width == 3 else 0x07))
        for k in range(1, width):
            cp = (cp << 6) | (Int(bytes[i + k]) & 0x3F)
        if _escaped(cp):
            _append_text(out, "\\u{" + _lower_hex(cp) + "}")
        else:
            for k in range(width):
                out.append(bytes[i + k])
        i += width
    out.append(0x22)
    return String(from_utf8_lossy=Span(out))


def _escaped(cp: Int) -> Bool:
    """Whether Rust's `{:?}` writes the non-ASCII character `cp` as
    `\\u{..}`: C1 controls, format characters, the line and paragraph
    separators, private use."""
    if cp <= 0x9F:
        return True
    if cp == 0xAD or cp == 0x61C or cp == 0x6DD or cp == 0x70F or cp == 0x8E2:
        return True
    if cp >= 0x600 and cp <= 0x605:
        return True
    if cp == 0x180E or cp == 0xFEFF or cp == 0x110BD or cp == 0x110CD:
        return True
    if cp >= 0x200B and cp <= 0x200F:
        return True
    if cp >= 0x2028 and cp <= 0x202E:
        return True
    if cp >= 0x2060 and cp <= 0x2064:
        return True
    if cp >= 0x2066 and cp <= 0x206F:
        return True
    if cp >= 0xE000 and cp <= 0xF8FF:
        return True
    if cp >= 0xFFF9 and cp <= 0xFFFB:
        return True
    if cp >= 0x13430 and cp <= 0x1343F:
        return True
    if cp >= 0x1BCA0 and cp <= 0x1BCA3:
        return True
    if cp >= 0x1D173 and cp <= 0x1D17A:
        return True
    if cp == 0xE0001 or (cp >= 0xE0020 and cp <= 0xE007F):
        return True
    return cp >= 0xF0000


def _append_text(mut out: List[UInt8], text: String):
    for b in text.as_bytes():
        out.append(b)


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
