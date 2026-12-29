# =============================================================================
# fuse/error.mojo — why a frame, a request body, a reply list or an INIT was
# refused, and the errno a refusal is answered with.
# =============================================================================
#
# Every refusal of the package is a `FuseError`: a `FuseRefusal` that names
# the rule broken, and a message. The messages of the request body and of
# INIT read as `tsfuse`'s (`crates/tsfuse/src/abi/op.rs` and `init.rs` of
# komira-ai/tierstore) with the opcode written by its kernel name, so a log
# line reads the same from either implementation.
#
# `Errno` is the positive errno a reply carries; `FuseError.errno()` is the
# one a refused request is answered with.
# =============================================================================


@fieldwise_init
struct Errno(Equatable, ImplicitlyCopyable, Writable):
    """An errno a reply carries: positive, as `errno.h` defines it; the reply
    header holds its negation (`OutHeader.failure`). It writes its number."""

    var value: Int32

    comptime EINTR = Errno(4)
    """The request was interrupted."""
    comptime EIO = Errno(5)
    """A request body the kernel should never have sent, or a failed read."""
    comptime EAGAIN = Errno(11)
    """The reply to an INTERRUPT whose request is not known yet."""
    comptime ENOSYS = Errno(38)
    """An opcode the package does not implement."""
    comptime EPROTO = Errno(71)
    """An INIT of a protocol version the package does not speak."""

    def __eq__(self, other: Self) -> Bool:
        return self.value == other.value

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.value)


@fieldwise_init
struct FuseRefusal(Equatable, ImplicitlyCopyable, Writable):
    """The rule a frame, a body, a name or an INIT broke: one of the values
    below. It writes its name (`SHORT_FRAME`, `MISSING_NUL`, ...)."""

    var _value: Int

    comptime SHORT_HEADER = FuseRefusal(0)
    """Fewer bytes than the 40 of `fuse_in_header`."""
    comptime BAD_LENGTH = FuseRefusal(1)
    """A header whose `len` is below the 40 bytes of the header itself."""
    comptime SHORT_FRAME = FuseRefusal(2)
    """A header whose `len` runs past the bytes that were read."""
    comptime UNIMPLEMENTED_OPCODE = FuseRefusal(3)
    """An opcode the package does not implement (answered `ENOSYS`)."""
    comptime SHORT_BODY = FuseRefusal(4)
    """A body, or a struct's bytes, shorter than the arguments need."""
    comptime MISSING_NUL = FuseRefusal(5)
    """A name with no NUL terminator within the body."""
    comptime NOT_THIS_OPCODE = FuseRefusal(6)
    """An argument asked of an operation whose opcode does not carry it."""
    comptime UNSUPPORTED_PROTOCOL = FuseRefusal(7)
    """An INIT of a kernel older than 7.23 (answered `EPROTO`)."""
    comptime INVALID_NAME = FuseRefusal(8)
    """A directory entry's name that is empty, longer than `NAME_MAX`, or
    holds `/` or NUL: the kernel fails the whole READDIR on it."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("SHORT_HEADER")
        elif self._value == 1:
            writer.write("BAD_LENGTH")
        elif self._value == 2:
            writer.write("SHORT_FRAME")
        elif self._value == 3:
            writer.write("UNIMPLEMENTED_OPCODE")
        elif self._value == 4:
            writer.write("SHORT_BODY")
        elif self._value == 5:
            writer.write("MISSING_NUL")
        elif self._value == 6:
            writer.write("NOT_THIS_OPCODE")
        elif self._value == 7:
            writer.write("UNSUPPORTED_PROTOCOL")
        else:
            writer.write("INVALID_NAME")


struct FuseError(Copyable, Movable, Writable):
    """The error every call of the package raises: `refusal` is the rule
    broken, and it writes `message`."""

    var refusal: FuseRefusal
    var message: String

    def __init__(out self, refusal: FuseRefusal, var message: String):
        self.refusal = refusal
        self.message = message^

    def errno(self) -> Errno:
        """The errno a request refused this way is answered with: `ENOSYS`
        for an opcode the package does not implement, `EPROTO` for an INIT
        of a kernel too old, and `EIO` for every other refusal (bytes the
        kernel should never have sent)."""
        if self.refusal == FuseRefusal.UNIMPLEMENTED_OPCODE:
            return Errno.ENOSYS
        if self.refusal == FuseRefusal.UNSUPPORTED_PROTOCOL:
            return Errno.EPROTO
        return Errno.EIO

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.message)
