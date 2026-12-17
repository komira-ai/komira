# =============================================================================
# tar/error.mojo — why an archive was not read or an entry not written.
# =============================================================================
#
# Every function of the package that fails raises a `TarError`: its kind,
# the byte offset of the header it concerns when it comes from reading an
# archive, and the text. The reader's kinds are faults of the archive's
# format; the reader has no rule about what an entry may be, so a path or a
# target is never the reason for one.
# =============================================================================


@fieldwise_init
struct TarErrorKind(Equatable, ImplicitlyCopyable, Writable):
    """What a `TarError` is: one of the values below. It writes its name
    (`TRUNCATED`, `BAD_CHECKSUM`, ...)."""

    var _value: Int

    comptime TRUNCATED = TarErrorKind(0)
    """The archive ends inside a header or inside an entry's data."""
    comptime BAD_CHECKSUM = TarErrorKind(1)
    """A header's checksum is no number or does not match its bytes."""
    comptime BAD_NUMBER = TarErrorKind(2)
    """A header's mode or size is neither octal nor a base-256 number that
    a 64-bit signed integer holds."""
    comptime RECORD_TOO_LARGE = TarErrorKind(3)
    """A GNU long-name or long-link record is over the reader's limit."""
    comptime DUPLICATE_RECORD = TarErrorKind(4)
    """Two long-name, or two long-link, records describe one entry."""
    comptime ORPHAN_RECORD = TarErrorKind(5)
    """A long-name or long-link record has no entry after it."""
    comptime NAME_TOO_LONG = TarErrorKind(6)
    """A path or a link target does not fit a ustar header."""
    comptime INVALID_NAME = TarErrorKind(7)
    """A path is empty, or a path or a link target holds a NUL byte, which
    a header cannot hold."""
    comptime BAD_FIELD = TarErrorKind(8)
    """A mode outside 0 to 0o7777, a negative owner or time, or an owner of
    2^62 or more."""
    comptime DUPLICATE_PATH = TarErrorKind(9)
    """The reproducible packer was given one path twice."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("TRUNCATED")
        elif self._value == 1:
            writer.write("BAD_CHECKSUM")
        elif self._value == 2:
            writer.write("BAD_NUMBER")
        elif self._value == 3:
            writer.write("RECORD_TOO_LARGE")
        elif self._value == 4:
            writer.write("DUPLICATE_RECORD")
        elif self._value == 5:
            writer.write("ORPHAN_RECORD")
        elif self._value == 6:
            writer.write("NAME_TOO_LONG")
        elif self._value == 7:
            writer.write("INVALID_NAME")
        elif self._value == 8:
            writer.write("BAD_FIELD")
        else:
            writer.write("DUPLICATE_PATH")


struct TarError(Copyable, Movable, Writable):
    """What the package raises. `kind` says why; `offset` is the byte
    offset in the archive of the header the reader refused (none for the
    writer, which refuses before it writes a byte); `message` says what was
    wrong. It writes `tar: <message>`, then `, at byte <offset>` when there
    is an offset."""

    var kind: TarErrorKind
    var offset: Optional[Int]
    var message: String

    def __init__(
        out self, kind: TarErrorKind, offset: Optional[Int], var message: String
    ):
        self.kind = kind
        self.offset = offset
        self.message = message^

    def write_to(self, mut writer: Some[Writer]):
        writer.write("tar: ", self.message)
        if self.offset:
            writer.write(", at byte ", self.offset.value())


def _read_error(kind: TarErrorKind, offset: Int, var message: String) -> TarError:
    """A fault of the archive the reader reads, at the header at `offset`."""
    return TarError(kind, Optional[Int](offset), message^)


def _write_error(kind: TarErrorKind, var message: String) -> TarError:
    """An entry the writer refuses."""
    return TarError(kind, None, message^)
