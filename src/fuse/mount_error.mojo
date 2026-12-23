# =============================================================================
# fuse/mount_error.mojo — why a mount, an unmount, an abort, a call on a
# `/dev/fuse` descriptor, a READ reply or a hand-over failed.
# =============================================================================
#
# Every failure of the device and mount calls is a `MountError`: a
# `MountRefusal` that names the step that failed, the errno of the failing
# system call (0 when none failed: an option, a mount point, the helper's own
# exit), and a message. The messages read as `tsfuse`'s `MountError`
# (`crates/tsfuse/src/mount.rs` of komira-ai/tierstore), with the errno
# written by its name (`ENOENT (errno 2)`), so a log line reads the same from
# either implementation.
#
# The refusals of the codec (a frame, a body, INIT) stay `FuseError`
# (error.mojo): those are answers to the kernel, these are the host's.
# =============================================================================

from libc.errno_text import _errno_text


@fieldwise_init
struct MountRefusal(Equatable, ImplicitlyCopyable, Writable):
    """The step that failed: one of the values below. It writes its name
    (`MOUNTPOINT_MISSING`, `CLONE`, ...)."""

    var _value: Int

    comptime INVALID_OPTION = MountRefusal(0)
    """An fsname or subtype that is empty or holds a comma, `=`, NUL or
    whitespace: it cannot be written into an option string."""
    comptime MOUNTPOINT_MISSING = MountRefusal(1)
    """The mount point does not exist."""
    comptime MOUNTPOINT_NOT_DIRECTORY = MountRefusal(2)
    """The mount point is not a folder."""
    comptime OPEN = MountRefusal(3)
    """The FUSE device could not be opened."""
    comptime CLONE = MountRefusal(4)
    """`FUSE_DEV_IOC_CLONE` failed: the descriptor is not bound to a
    connection, or is not a FUSE device."""
    comptime SYSCALL = MountRefusal(5)
    """`mount(2)` failed (EPERM without CAP_SYS_ADMIN)."""
    comptime SPAWN = MountRefusal(6)
    """The mount helper could not be started."""
    comptime HELPER = MountRefusal(7)
    """The mount helper ran and failed."""
    comptime NO_DESCRIPTOR = MountRefusal(8)
    """The mount helper exited 0 and passed no FUSE descriptor."""
    comptime SOCKET = MountRefusal(9)
    """The socket the helper passes the descriptor on failed."""
    comptime UNMOUNT = MountRefusal(10)
    """`umount2(2)` failed."""
    comptime CONNECTION = MountRefusal(11)
    """The mount point's device number could not be read."""
    comptime ABORT = MountRefusal(12)
    """Writing the connection's `abort` file failed."""
    comptime READ = MountRefusal(13)
    """A read of the device failed."""
    comptime WRITE = MountRefusal(14)
    """A write or a splice of a reply to the device failed, or wrote part of
    it."""
    comptime PIPE = MountRefusal(15)
    """A pipe of the reply path, or its pool of slots, failed."""
    comptime DATA = MountRefusal(16)
    """The data of a READ could not be read."""
    comptime OUT_OF_RANGE = MountRefusal(17)
    """A reply path's slots or bytes, or a READ, outside what it holds."""
    comptime HANDOVER = MountRefusal(18)
    """A hand-over with no device or too many, a message on its socket that
    is not one, a device count its terms do not name, a device that could
    not be duplicated, or a connection on io_uring."""
    comptime TERMS = MountRefusal(19)
    """The terms of a hand-over: not its sealed memfd, short, without the
    magic, version 0, or a memfd that could not be made or read."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("INVALID_OPTION")
        elif self._value == 1:
            writer.write("MOUNTPOINT_MISSING")
        elif self._value == 2:
            writer.write("MOUNTPOINT_NOT_DIRECTORY")
        elif self._value == 3:
            writer.write("OPEN")
        elif self._value == 4:
            writer.write("CLONE")
        elif self._value == 5:
            writer.write("SYSCALL")
        elif self._value == 6:
            writer.write("SPAWN")
        elif self._value == 7:
            writer.write("HELPER")
        elif self._value == 8:
            writer.write("NO_DESCRIPTOR")
        elif self._value == 9:
            writer.write("SOCKET")
        elif self._value == 10:
            writer.write("UNMOUNT")
        elif self._value == 11:
            writer.write("CONNECTION")
        elif self._value == 12:
            writer.write("ABORT")
        elif self._value == 13:
            writer.write("READ")
        elif self._value == 14:
            writer.write("WRITE")
        elif self._value == 15:
            writer.write("PIPE")
        elif self._value == 16:
            writer.write("DATA")
        elif self._value == 17:
            writer.write("OUT_OF_RANGE")
        elif self._value == 18:
            writer.write("HANDOVER")
        else:
            writer.write("TERMS")


struct MountError(Copyable, Movable, Writable):
    """What the device and mount calls raise: `refusal` is the step that
    failed, `errno` the failing system call's errno (0 when no system call
    failed), and it writes `message`."""

    var refusal: MountRefusal
    var errno: Int32
    var message: String

    def __init__(out self, refusal: MountRefusal, errno: Int32, var message: String):
        self.refusal = refusal
        self.errno = errno
        self.message = message^

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.message)


def _checked(rc: Int64, refusal: MountRefusal, what: String) raises MountError -> Int64:
    """`rc` when it is not negative; else raises `refusal` for the errno
    `-rc`, with the message `<what> failed: <NAME> (errno N)`."""
    if rc < 0:
        var errno = Int32(-rc)
        raise MountError(refusal, errno, what + " failed: " + _errno_text(errno))
    return rc


def _need(ok: Bool, refusal: MountRefusal, message: String) raises MountError:
    """Raises `refusal` with `message` and no errno unless `ok`."""
    if not ok:
        raise MountError(refusal, 0, message)
