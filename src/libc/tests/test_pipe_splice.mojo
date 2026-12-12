# =============================================================================
# test_pipe_splice.mojo
# =============================================================================
#
# `libc.pipe`: a pipe carries bytes from its write end to its read end; its
# capacity reads back what was set; `splice` moves file bytes through a pipe
# into a socket, reading at an offset or at the descriptor's own offset; and
# each refusal names its cause.
#
# The capacity calls and splice(2) are Linux system calls, and on macOS each
# raises ENOSYS. The case `test_capacity_and_splice_on_this_platform` checks
# that on macOS; the other cases that need them return at once there, saying
# so on standard output.
#
# Files live in a fresh directory (mkdtemp) that each case removes.
#
# Mojo ends a value's life at its last use, and `owner.raw()` is a use that
# returns a plain number, so each case ends with `_ = owner^` for every pipe,
# socket pair or file whose descriptor it passed: otherwise it would be closed
# before the call that takes the number.
# =============================================================================

from std.ffi import ErrNo, external_call
from std.io import RawFileDescriptor
from std.os import remove, rmdir
from std.sys.info import CompilationTarget
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_true

from libc.errno_text import errno_text
from libc.pipe import make_pipe, pipe_capacity, set_pipe_capacity, splice
from libc.unix_socket import recv_frame, unix_socketpair


# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------


def _errno(code: ErrNo) -> Int:
    return Int(code.value)


def _skipped_on_macos(test_name: String) -> Bool:
    comptime if CompilationTarget.is_macos():
        print(
            test_name
            + ": skipped on macOS, where splice(2) and F_SETPIPE_SZ do not"
            " exist (test_capacity_and_splice_on_this_platform checks that"
            " they raise ENOSYS there)"
        )
        return True
    else:
        return False


def _text(bytes: List[UInt8], count: Int) -> String:
    var out = String()
    for i in range(count):
        out += chr(Int(bytes[i]))
    return out^


def _raw(handle: FileHandle) -> Int32:
    return Int32(RawFileDescriptor(handle).value)


def _read_text(fd: Int32, count: Int) raises -> String:
    """Read up to `count` bytes at `fd`'s own offset (which this advances)."""
    var buf = List[UInt8](length=count, fill=0)
    var reader = RawFileDescriptor(fd)
    var n = reader.read_bytes(Span(buf))
    return _text(buf, n)


def _write_text(fd: Int32, text: String):
    var writer = RawFileDescriptor(fd)
    writer.write_bytes(text.as_bytes())


def _failure_of_splice(
    fd_in: Int32,
    in_offset: Optional[Int],
    fd_out: Int32,
    out_offset: Optional[Int],
    length: Int,
) -> String:
    try:
        _ = splice(fd_in, in_offset, fd_out, out_offset, length)
    except e:
        return String(e)
    return "no error"


def _failure_of_set_capacity(fd: Int32, bytes: Int) -> String:
    try:
        _ = set_pipe_capacity(fd, bytes)
    except e:
        return String(e)
    return "no error"


def _failure_of_capacity(fd: Int32) -> String:
    try:
        _ = pipe_capacity(fd)
    except e:
        return String(e)
    return "no error"


def _is_power_of_two(n: Int) -> Bool:
    return n > 0 and (n & (n - 1)) == 0


# -----------------------------------------------------------------------------
# Pipes
# -----------------------------------------------------------------------------


def test_a_pipe_carries_bytes_from_its_write_end_to_its_read_end() raises:
    var pipe = make_pipe()
    _write_text(pipe.write_end.raw(), "through")
    assert_equal(_read_text(pipe.read_end.raw(), 16), "through")
    _ = pipe^


def test_capacity_and_splice_on_this_platform() raises:
    var pipe = make_pipe()
    var sockets = unix_socketpair()
    comptime if CompilationTarget.is_macos():
        var enosys = errno_text(_errno(ErrNo.ENOSYS))
        assert_equal(
            _failure_of_capacity(pipe.read_end.raw()),
            "pipe_capacity: fcntl(F_GETPIPE_SZ) failed: " + enosys,
        )
        assert_equal(
            _failure_of_set_capacity(pipe.read_end.raw(), 4096),
            "set_pipe_capacity: fcntl(F_SETPIPE_SZ, 4096) failed: " + enosys,
        )
        assert_equal(
            _failure_of_splice(
                pipe.read_end.raw(), None, sockets.first.raw(), None, 1
            ),
            "splice: splice(2) failed: " + enosys,
        )
    else:
        # A pipe holds at least one page to start with, and both ends report
        # the one capacity.
        var start = pipe_capacity(pipe.read_end.raw())
        assert_true(start >= 4096, "start capacity " + String(start))
        assert_equal(pipe_capacity(pipe.write_end.raw()), start)
        _write_text(pipe.write_end.raw(), "abc")
        assert_equal(
            splice(pipe.read_end.raw(), None, sockets.first.raw(), None, 3), 3
        )
        var buf = List[UInt8](length=3, fill=0)
        var frame = recv_frame(sockets.second.raw(), Span(buf))
        assert_equal(_text(buf, frame.byte_count), "abc")
    _ = pipe^
    _ = sockets^


def test_set_capacity_rounds_up_and_reads_back() raises:
    if _skipped_on_macos("test_set_capacity_rounds_up_and_reads_back"):
        return
    var pipe = make_pipe()
    var rounded = set_pipe_capacity(pipe.write_end.raw(), 5000)
    assert_true(rounded >= 5000, "at least what was asked: " + String(rounded))
    assert_true(
        _is_power_of_two(rounded),
        "whole pages, a power of two: " + String(rounded),
    )
    assert_equal(pipe_capacity(pipe.read_end.raw()), rounded)

    var mib = set_pipe_capacity(pipe.read_end.raw(), 1024 * 1024)
    assert_equal(mib, 1024 * 1024, "1 MiB is a power-of-two number of pages")
    assert_equal(pipe_capacity(pipe.write_end.raw()), mib)
    _ = pipe^


def test_set_capacity_below_what_the_pipe_holds_is_ebusy() raises:
    if _skipped_on_macos("test_set_capacity_below_what_the_pipe_holds_is_ebusy"):
        return
    var pipe = make_pipe()
    _ = set_pipe_capacity(pipe.write_end.raw(), 1024 * 1024)
    # 200000 bytes fill more than one page whatever the page size (4 KiB or
    # 64 KiB), so a capacity of one page cannot hold them.
    _write_text(pipe.write_end.raw(), String("x") * 200000)
    assert_equal(
        _failure_of_set_capacity(pipe.write_end.raw(), 4096),
        "set_pipe_capacity: fcntl(F_SETPIPE_SZ, 4096) failed: "
        + errno_text(_errno(ErrNo.EBUSY)),
    )
    _ = pipe^


def test_capacity_of_a_socket_is_ebadf() raises:
    if _skipped_on_macos("test_capacity_of_a_socket_is_ebadf"):
        return
    var sockets = unix_socketpair()
    var ebadf = errno_text(_errno(ErrNo.EBADF))
    assert_equal(
        _failure_of_capacity(sockets.first.raw()),
        "pipe_capacity: fcntl(F_GETPIPE_SZ) failed: " + ebadf,
    )
    assert_equal(
        _failure_of_set_capacity(sockets.first.raw(), 4096),
        "set_pipe_capacity: fcntl(F_SETPIPE_SZ, 4096) failed: " + ebadf,
    )
    _ = sockets^


def test_a_capacity_out_of_range_is_refused_before_the_call() raises:
    var pipe = make_pipe()
    assert_equal(
        _failure_of_set_capacity(pipe.write_end.raw(), 0),
        "set_pipe_capacity: 0 bytes is not between 1 and 2147483647",
    )
    assert_equal(
        _failure_of_set_capacity(pipe.write_end.raw(), 2147483648),
        "set_pipe_capacity: 2147483648 bytes is not between 1 and 2147483647",
    )
    _ = pipe^


# -----------------------------------------------------------------------------
# splice
# -----------------------------------------------------------------------------


def test_splice_moves_file_bytes_at_an_offset_through_a_pipe_into_a_socket() raises:
    if _skipped_on_macos(
        "test_splice_moves_file_bytes_at_an_offset_through_a_pipe_into_a_socket"
    ):
        return
    var dir = mkdtemp()
    var path = dir + "/data.bin"
    with open(path, "w") as f:
        f.write("0123456789abcdef")
    try:
        var file = open(path, "r")
        var pipe = make_pipe()
        var sockets = unix_socketpair()
        assert_equal(
            splice(_raw(file), Optional(4), pipe.write_end.raw(), None, 6), 6
        )
        assert_equal(
            splice(pipe.read_end.raw(), None, sockets.first.raw(), None, 6), 6
        )
        var buf = List[UInt8](length=6, fill=0)
        var frame = recv_frame(sockets.second.raw(), Span(buf))
        assert_equal(_text(buf, frame.byte_count), "456789")
        # Reading at an offset left the file's own offset at the start.
        assert_equal(_read_text(_raw(file), 4), "0123")
        _ = file^
        _ = pipe^
        _ = sockets^
    finally:
        remove(path)
        rmdir(dir)


def test_splice_with_no_offset_reads_and_advances_the_file_offset() raises:
    if _skipped_on_macos(
        "test_splice_with_no_offset_reads_and_advances_the_file_offset"
    ):
        return
    var dir = mkdtemp()
    var path = dir + "/data.bin"
    with open(path, "w") as f:
        f.write("0123456789")
    try:
        var file = open(path, "r")
        var pipe = make_pipe()
        assert_equal(splice(_raw(file), None, pipe.write_end.raw(), None, 3), 3)
        assert_equal(_read_text(pipe.read_end.raw(), 3), "012")
        assert_equal(_read_text(_raw(file), 3), "345")
        _ = file^
        _ = pipe^
    finally:
        remove(path)
        rmdir(dir)


def test_splice_writes_a_pipe_into_a_file_at_an_offset() raises:
    if _skipped_on_macos("test_splice_writes_a_pipe_into_a_file_at_an_offset"):
        return
    var dir = mkdtemp()
    var path = dir + "/out.bin"
    with open(path, "w") as f:
        f.write("..........")
    try:
        var file = open(path, "rw")
        var pipe = make_pipe()
        _write_text(pipe.write_end.raw(), "xyz")
        assert_equal(
            splice(pipe.read_end.raw(), None, _raw(file), Optional(5), 3), 3
        )
        assert_equal(_read_text(_raw(file), 16), ".....xyz..")
        _ = file^
        _ = pipe^
    finally:
        remove(path)
        rmdir(dir)


def test_splice_at_the_end_of_a_file_moves_nothing() raises:
    if _skipped_on_macos("test_splice_at_the_end_of_a_file_moves_nothing"):
        return
    var dir = mkdtemp()
    var path = dir + "/data.bin"
    with open(path, "w") as f:
        f.write("0123")
    try:
        var file = open(path, "r")
        var pipe = make_pipe()
        assert_equal(
            splice(_raw(file), Optional(4), pipe.write_end.raw(), None, 8), 0
        )
        _ = file^
        _ = pipe^
    finally:
        remove(path)
        rmdir(dir)


def test_splice_between_two_sockets_is_einval() raises:
    if _skipped_on_macos("test_splice_between_two_sockets_is_einval"):
        return
    var a = unix_socketpair()
    var b = unix_socketpair()
    assert_equal(
        _failure_of_splice(a.second.raw(), None, b.first.raw(), None, 1),
        "splice: splice(2) failed: " + errno_text(_errno(ErrNo.EINVAL)),
    )
    _ = a^
    _ = b^


def test_splice_arguments_out_of_range_are_refused_before_the_call() raises:
    var pipe = make_pipe()
    var r = pipe.read_end.raw()
    var w = pipe.write_end.raw()
    assert_equal(
        _failure_of_splice(r, None, w, None, 0),
        "splice: length 0 is not positive",
    )
    assert_equal(
        _failure_of_splice(r, Optional(-1), w, None, 1),
        "splice: in_offset -1 is negative",
    )
    assert_equal(
        _failure_of_splice(r, None, w, Optional(-2), 1),
        "splice: out_offset -2 is negative",
    )
    _ = pipe^


def _rlimit_nofile() -> Int32:
    """RLIMIT_NOFILE: 8 on macOS (where 7 is RLIMIT_NPROC), 7 on Linux."""
    comptime if CompilationTarget.is_macos():
        return Int32(8)
    else:
        return Int32(7)


def test_out_of_descriptors_is_emfile() raises:
    # `struct rlimit` is two 64-bit values (soft, hard) on Linux and macOS.
    var limits = Array[UInt64, 2](fill=UInt64(0))
    # SAFETY: `limits` is a local that outlives the call; getrlimit(2) writes
    # its two values and keeps no pointer.
    assert_equal(
        external_call["getrlimit", Int32](_rlimit_nofile(), limits.unsafe_ptr()), 0
    )
    var none = Array[UInt64, 2](fill=UInt64(0))
    none[1] = limits[1]
    # SAFETY: `none` is a local that outlives the call; setrlimit(2) reads it.
    assert_equal(
        external_call["setrlimit", Int32](_rlimit_nofile(), none.unsafe_ptr()), 0
    )
    var message = String("no error")
    try:
        _ = make_pipe()
    except e:
        message = String(e)
    # SAFETY: as above; this puts the soft limit back.
    _ = external_call["setrlimit", Int32](_rlimit_nofile(), limits.unsafe_ptr())
    assert_equal(
        message, "make_pipe: pipe(2) failed: " + errno_text(_errno(ErrNo.EMFILE))
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
