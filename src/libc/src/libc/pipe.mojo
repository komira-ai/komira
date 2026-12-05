# =============================================================================
# pipe.mojo: pipes, their capacity, and splice(2).
# =============================================================================
#
# `make_pipe` makes a close-on-exec pipe. `pipe_capacity` and
# `set_pipe_capacity` read and set how many bytes it holds (F_GETPIPE_SZ,
# F_SETPIPE_SZ). `splice` moves bytes between a pipe and another descriptor
# in the kernel, with no copy through the caller's memory.
#
# The capacity calls and `splice` are Linux system calls. On macOS each one
# raises, naming the call and ENOSYS; `make_pipe` works on both.
#
# A function here that takes a descriptor as an `Int32` borrows it: the
# caller keeps its owner (an `OwnedFd`, a `FileHandle`) alive across the
# call. Mojo ends a value's life at its last use, so when `owner.raw()` is
# the owner's last use the descriptor is closed before the call runs; end
# the owner's life after the call with `_ = owner^`.
#
# Every failure raises an `Error` naming the call, the system call that
# failed and its errno, as `<strerror text> (errno N)`.
#
# FFI-BOUNDARY: the `komira_*` functions are defined in
# native/komira_libc_posix.c and take and return integers only. A descriptor
# the C side returns is owned by the `OwnedFd` it is wrapped in here, which
# closes it.
# =============================================================================

from std.ffi import external_call

from libc.errno_text import errno_text
from libc.owned_fd import OwnedFd


struct Pipe(Movable):
    """The two ends of `make_pipe`: bytes written to `write_end` are read from
    `read_end`. Each end closes when it is dropped."""

    var read_end: OwnedFd
    var write_end: OwnedFd

    def __init__(out self, var read_end: OwnedFd, var write_end: OwnedFd):
        self.read_end = read_end^
        self.write_end = write_end^


def make_pipe() raises -> Pipe:
    """A new close-on-exec pipe.

    Raises naming the errno when `pipe(2)` fails (for example, the process is
    out of descriptors).
    """
    var packed = external_call["komira_pipe_cloexec", Int64]()
    if packed < 0:
        raise Error("make_pipe: pipe(2) failed: " + errno_text(Int(-packed)))
    return Pipe(
        OwnedFd((packed >> 32).cast[DType.int32]()),
        OwnedFd((packed & 0xFFFFFFFF).cast[DType.int32]()),
    )


def pipe_capacity(fd: Int32) raises -> Int:
    """How many bytes the pipe `fd` (either end) holds before a write waits.

    Raises naming the errno when `fd` is not a pipe (EBADF) and, on macOS,
    always (ENOSYS).
    """
    var n = external_call["komira_pipe_capacity", Int32](fd)
    if n < 0:
        raise Error(
            "pipe_capacity: fcntl(F_GETPIPE_SZ) failed: " + errno_text(Int(-n))
        )
    return Int(n)


def set_pipe_capacity(fd: Int32, bytes: Int) raises -> Int:
    """Make the pipe `fd` (either end) hold at least `bytes` and return the
    capacity it now has: the kernel rounds `bytes` up to a power-of-two
    number of pages.

    Raises before any system call when `bytes` is not between 1 and
    2**31 - 1. Raises naming the errno when `fd` is not a pipe (EBADF), when
    `bytes` is above the system's limit for an unprivileged process (EPERM),
    when the pipe holds more than `bytes` now (EBUSY), and on macOS always
    (ENOSYS).
    """
    if bytes < 1 or bytes > Int(Int32.MAX):
        raise Error(
            "set_pipe_capacity: "
            + String(bytes)
            + " bytes is not between 1 and "
            + String(Int32.MAX)
        )
    var n = external_call["komira_set_pipe_capacity", Int32](fd, Int32(bytes))
    if n < 0:
        raise Error(
            "set_pipe_capacity: fcntl(F_SETPIPE_SZ, "
            + String(bytes)
            + ") failed: "
            + errno_text(Int(-n))
        )
    return Int(n)


def splice(
    fd_in: Int32,
    in_offset: Optional[Int],
    fd_out: Int32,
    out_offset: Optional[Int],
    length: Int,
) raises -> Int:
    """Move at most `length` bytes from `fd_in` to `fd_out` in the kernel;
    one of the two is a pipe. Returns the bytes moved: possibly fewer than
    `length`, and 0 when `fd_in` is at its end.

    An offset reads from (`in_offset`) or writes at (`out_offset`) that
    position of a file and leaves the descriptor's own offset alone; with no
    offset the descriptor's offset is used and advanced. A pipe takes no
    offset.

    Raises before any system call when `length` is not positive or an offset
    is negative. Raises naming the errno when `splice(2)` fails: EINVAL when
    neither descriptor is a pipe, ESPIPE for an offset on a pipe, EBADF for a
    descriptor that is not open, and on macOS always (ENOSYS).
    """
    if length < 1:
        raise Error("splice: length " + String(length) + " is not positive")
    var at_in = -1
    var at_out = -1
    if in_offset:
        at_in = in_offset.value()
        if at_in < 0:
            raise Error("splice: in_offset " + String(at_in) + " is negative")
    if out_offset:
        at_out = out_offset.value()
        if at_out < 0:
            raise Error("splice: out_offset " + String(at_out) + " is negative")
    var n = external_call["komira_splice", Int64](
        fd_in, Int64(at_in), fd_out, Int64(at_out), UInt64(length)
    )
    if n < 0:
        raise Error("splice: splice(2) failed: " + errno_text(Int(-n)))
    return Int(n)
