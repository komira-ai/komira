# =============================================================================
# tstr_codec/error.mojo — why a folder record, a child or a digest was refused.
# =============================================================================
#
# Every refusal of the package is a `TstrError`: a `TstrRefusal` that names
# the rule broken, and a message. A record's refusal has tierstore's message
# for the same input (`docs/design/node-local-trees.md`, section 4, and
# `crates/tierstore/src/tree_record.rs` of komira-ai/tierstore), so a log line
# reads the same from either implementation; `MALFORMED_DIGEST` is this
# package's own.
# =============================================================================


@fieldwise_init
struct TstrRefusal(Equatable, ImplicitlyCopyable, Writable):
    """The rule a record, a child or a digest broke: one of the values below.
    It writes its name (`TRUNCATED`, `UNSORTED`, ...)."""

    var _value: Int

    comptime BAD_MAGIC = TstrRefusal(0)
    """The record does not begin with `TSTR`."""
    comptime UNSUPPORTED_VERSION = TstrRefusal(1)
    """A version byte other than 1."""
    comptime TRUNCATED = TstrRefusal(2)
    """The record ends inside a field."""
    comptime TRAILING_BYTES = TstrRefusal(3)
    """Bytes after the last child."""
    comptime NON_MINIMAL_VARINT = TstrRefusal(4)
    """A varint that is not in its shortest form."""
    comptime VARINT_OVERFLOW = TstrRefusal(5)
    """A varint that does not fit in 64 bits."""
    comptime UNKNOWN_KIND = TstrRefusal(6)
    """A child kind other than 1 (file), 2 (dir) and 3 (symlink)."""
    comptime NOT_UTF8 = TstrRefusal(7)
    """A name or a symlink target that is not UTF-8."""
    comptime MODE_TOO_LARGE = TstrRefusal(8)
    """A mode with a bit above 07777."""
    comptime UNSUPPORTED_NAME = TstrRefusal(9)
    """A name that is empty, `.` or `..`, or holds a `/` or a NUL."""
    comptime UNSORTED = TstrRefusal(10)
    """A name that does not sort strictly after the one ahead of it: out of
    order, or a duplicate."""
    comptime DIRECTORY_TOO_LARGE = TstrRefusal(11)
    """More children than `MAX_DIR_ENTRIES`."""
    comptime MALFORMED_DIGEST = TstrRefusal(12)
    """A digest text that is not 64 lowercase hex digits."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("BAD_MAGIC")
        elif self._value == 1:
            writer.write("UNSUPPORTED_VERSION")
        elif self._value == 2:
            writer.write("TRUNCATED")
        elif self._value == 3:
            writer.write("TRAILING_BYTES")
        elif self._value == 4:
            writer.write("NON_MINIMAL_VARINT")
        elif self._value == 5:
            writer.write("VARINT_OVERFLOW")
        elif self._value == 6:
            writer.write("UNKNOWN_KIND")
        elif self._value == 7:
            writer.write("NOT_UTF8")
        elif self._value == 8:
            writer.write("MODE_TOO_LARGE")
        elif self._value == 9:
            writer.write("UNSUPPORTED_NAME")
        elif self._value == 10:
            writer.write("UNSORTED")
        elif self._value == 11:
            writer.write("DIRECTORY_TOO_LARGE")
        else:
            writer.write("MALFORMED_DIGEST")


struct TstrError(Copyable, Movable, Writable):
    """The error every call of the package raises: `refusal` is the rule
    broken, and it writes `message`; a record's refusal has tierstore's text
    (`tree record is truncated`, `children not strictly sorted by name:
    ...`)."""

    var refusal: TstrRefusal
    var message: String

    def __init__(out self, refusal: TstrRefusal, var message: String):
        self.refusal = refusal
        self.message = message^

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.message)
