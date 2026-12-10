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
    `\\t`, `\\r`, `\\n`, `\\0`, any other ASCII control character (and DEL)
    as `\\u{h}` in lowercase hex; every other byte as it is."""
    var out = List[UInt8]()
    out.append(0x22)
    for b in text.as_bytes():
        var c = Int(b)
        if c == 0x22 or c == 0x5C:
            out.append(0x5C)
            out.append(b)
        elif c == 0x09:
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
            out.append(b)
    out.append(0x22)
    return String(from_utf8_lossy=Span(out))


def _append_text(mut out: List[UInt8], text: String):
    for b in text.as_bytes():
        out.append(b)


def _lower_hex(value: Int) -> String:
    """`value` (0 to 255) in lowercase hex, without leading zeros."""
    var digits = "0123456789abcdef".as_bytes()
    var out = List[UInt8]()
    if value >= 16:
        out.append(digits[value // 16])
    out.append(digits[value % 16])
    return String(from_utf8_lossy=Span(out))
