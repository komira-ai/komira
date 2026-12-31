# =============================================================================
# fd_calls.mojo: calls on an open file descriptor
# =============================================================================
#
# `fdatasync`, `fallocate_keep_size`, `punch_hole`, `flock` without
# waiting, whose "another descriptor holds it" is an answer of its own and
# not an error, and `close_on_exec`, which reads whether a program this
# process starts with exec inherits the descriptor. Each takes the
# descriptor as a plain `Int32`, as `write_all_fd` does, so any owner can
# lend it: `OwnedFd.raw()`, `RawWriteFd.raw()`. None of them closes it.
#
# Each call is a fixed-arity C wrapper in native/komira_libc_posix.c. All but
# `close_on_exec` return 0 or the positive errno, read right after the call
# (a call interrupted by a signal is made again there). A failure raises
# with the call, the arguments and the errno's name: "punch_hole(fd 7,
# offset 0, length 4096): ENOTSUP (errno 95)".
#
# Platforms: Linux uses fdatasync(2) and fallocate(2). macOS has no
# fdatasync and gets fsync(2); `fallocate_keep_size` is F_PREALLOCATE and
# `punch_hole` is F_PUNCHHOLE, which wants ranges in whole blocks of the
# file system. A file system that cannot do the call answers ENOTSUP.
#
# `close_on_exec`'s wrapper answers 1 or 0, or the negative errno, and a
# failure raises a `SysError`: "close_on_exec(fd 7): EBADF (errno 9)". The
# platform's F_GETFD and FD_CLOEXEC are read in the C, from <fcntl.h>.
#
# FFI-BOUNDARY: `komira_libc_close_on_exec`, `komira_libc_fdatasync`,
# `komira_libc_fallocate_keep_size`, `komira_libc_punch_hole`,
# `komira_libc_flock_try` and `komira_libc_flock_unlock`
# (native/komira_libc_posix.c) take the descriptor and plain integers only:
# no pointer crosses. The descriptor stays the caller's; no call here opens
# or closes one.
# =============================================================================

from std.ffi import external_call

from libc.errno_text import _errno_text
from libc.sys_error import SysError


def _fd_text(fd: Int32) -> String:
    return "fd " + String(Int(fd))


def _check_range(call: String, fd: Int32, offset: Int, length: Int) raises:
    if offset < 0 or length <= 0:
        raise Error(
            call + "(" + _fd_text(fd) + ", offset " + String(offset)
            + ", length " + String(length)
            + "): the offset must be at least 0 and the length at least 1"
        )


def _raise_range(
    call: String, fd: Int32, offset: Int, length: Int, e: Int32
) raises:
    raise Error(
        call + "(" + _fd_text(fd) + ", offset " + String(offset)
        + ", length " + String(length) + "): " + _errno_text(e)
    )


def close_on_exec(fd: Int32) raises SysError -> Bool:
    """Whether `fd` is close-on-exec (FD_CLOEXEC, read with fcntl F_GETFD):
    True when a program this process starts with exec does not inherit it.

    Raises a `SysError` with the errno when the flags cannot be read, EBADF
    for a descriptor that is not open.
    """
    var rc = external_call["komira_libc_close_on_exec", Int32](fd)
    if rc < 0:
        raise SysError("close_on_exec(" + _fd_text(fd) + ")", -rc)
    return rc == 1


def fdatasync(fd: Int32) raises:
    """Flush the data of the file behind `fd`, and the metadata needed to
    read it back, to the device (fdatasync(2); fsync(2) on macOS).

    Raises with the errno's name when the call fails, for example EBADF for
    a descriptor that is not open.
    """
    var e = external_call["komira_libc_fdatasync", Int32](fd)
    if e != 0:
        raise Error("fdatasync(" + _fd_text(fd) + "): " + _errno_text(e))


def fallocate_keep_size(fd: Int32, offset: Int, length: Int) raises:
    """Allocate the blocks of `[offset, offset + length)` without changing
    the file's size, so later writes into the range do not run out of space.

    The size stays what it was, even when the range ends past it.
    Raises for an offset below 0 or a length below 1 (before any call), and
    with the errno's name when the call fails (ENOSPC, EBADF for a
    descriptor not open for writing, ENOTSUP where the file system cannot).
    """
    _check_range("fallocate_keep_size", fd, offset, length)
    var e = external_call["komira_libc_fallocate_keep_size", Int32](
        fd, Int64(offset), Int64(length)
    )
    if e != 0:
        _raise_range("fallocate_keep_size", fd, offset, length, e)


def punch_hole(fd: Int32, offset: Int, length: Int) raises:
    """Free the blocks of `[offset, offset + length)`: the range reads as
    zeros afterwards, and the file keeps its size.

    Raises for an offset below 0 or a length below 1 (before any call), and
    with the errno's name when the call fails (EBADF for a descriptor not
    open for writing, ENOTSUP where the file system cannot).
    """
    _check_range("punch_hole", fd, offset, length)
    var e = external_call["komira_libc_punch_hole", Int32](
        fd, Int64(offset), Int64(length)
    )
    if e != 0:
        _raise_range("punch_hole", fd, offset, length, e)


struct FlockMode(Equatable, ImplicitlyCopyable, Movable):
    """Which lock `flock_try` asks for: `SHARED` (many holders) or
    `EXCLUSIVE` (one holder)."""

    var _exclusive: Bool

    comptime SHARED = FlockMode(False)
    comptime EXCLUSIVE = FlockMode(True)

    def __init__(out self, exclusive: Bool):
        self._exclusive = exclusive

    def __eq__(self, other: Self) -> Bool:
        return self._exclusive == other._exclusive

    def __ne__(self, other: Self) -> Bool:
        return self._exclusive != other._exclusive


struct FlockAnswer(Equatable, ImplicitlyCopyable, Movable):
    """What `flock_try` answers: `TAKEN` (this descriptor holds the lock
    now) or `HELD` (another open file holds a lock that conflicts)."""

    var _held: Bool

    comptime TAKEN = FlockAnswer(False)
    comptime HELD = FlockAnswer(True)

    def __init__(out self, held: Bool):
        self._held = held

    def __eq__(self, other: Self) -> Bool:
        return self._held == other._held

    def __ne__(self, other: Self) -> Bool:
        return self._held != other._held


def flock_try(fd: Int32, mode: FlockMode) raises -> FlockAnswer:
    """Take a whole-file `flock(2)` lock on `fd` without waiting.

    The lock belongs to the open file (the descriptor and its duplicates),
    not to the process: a second `open` of the same file, even in this
    process, is another holder. Asking again on a descriptor that holds a
    lock changes its mode, and not atomically (flock(2)): when the new mode
    answers `HELD`, the old lock may be gone. A lock that another open file
    holds and that conflicts answers `FlockAnswer.HELD`; any other failure
    raises with the errno's name (EBADF for a descriptor that is not open).
    """
    var exclusive = Int32(0)
    if mode == FlockMode.EXCLUSIVE:
        exclusive = Int32(1)
    var rc = external_call["komira_libc_flock_try", Int32](fd, exclusive)
    if rc == 0:
        return FlockAnswer.TAKEN
    if rc == -1:
        return FlockAnswer.HELD
    var what = String("shared")
    if mode == FlockMode.EXCLUSIVE:
        what = String("exclusive")
    raise Error(
        "flock_try(" + _fd_text(fd) + ", " + what + "): " + _errno_text(rc)
    )


def flock_unlock(fd: Int32) raises:
    """Release the `flock(2)` lock `fd` holds; a descriptor that holds none
    is not an error. Closing the last descriptor of the open file releases
    it too.

    Raises with the errno's name when the call fails (EBADF for a
    descriptor that is not open).
    """
    var e = external_call["komira_libc_flock_unlock", Int32](fd)
    if e != 0:
        raise Error("flock_unlock(" + _fd_text(fd) + "): " + _errno_text(e))
