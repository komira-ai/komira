# =============================================================================
# test_fd_calls.mojo: fdatasync, fallocate_keep_size and punch_hole
# =============================================================================
#
# On scratch files under $TEST_TMPDIR (private to this run): a punched hole
# reads zeros and the file keeps its size; a keep-size allocation leaves the
# size and the bytes as they were, also for a range past the end; fdatasync
# leaves the bytes readable; a bad range is refused before any call, and a
# descriptor that is not open is refused with EBADF, by exact text.
# `close_on_exec` answers True for the ends of a close-on-exec pipe, False
# for a `dup(2)` of one (dup clears FD_CLOEXEC on the new descriptor), and
# raises EBADF for a descriptor that is not open, by exact text.
# =============================================================================

from std.ffi import external_call
from std.os import mkdir
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.fd_calls import (
    close_on_exec,
    fallocate_keep_size,
    fdatasync,
    punch_hole,
)
from libc.owned_fd import OwnedFd
from libc.path_calls import statvfs
from libc.pipe import make_pipe
from libc.posix import _read_env
from libc.posix_io import RawWriteFd
from libc.sys_error import Errno


def _scratch(tag: String) raises -> String:
    """A new directory for one test under $TEST_TMPDIR, which the runner
    makes private to this run; raises when it is unset rather than use a
    shared path."""
    var root = _read_env("TEST_TMPDIR")
    if root.byte_length() == 0:
        raise Error("TEST_TMPDIR is unset: run under the test runner")
    var d = root + "/fd_calls_" + tag
    mkdir(d)
    return d


def _read_all(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _filled(n: Int, byte: UInt8) -> List[UInt8]:
    return List[UInt8](length=n, fill=byte)


def _error_of_fdatasync(fd: Int32) -> String:
    try:
        fdatasync(fd)
    except e:
        return String(e)
    return String("no error")


def _error_of_close_on_exec(fd: Int32) -> String:
    try:
        _ = close_on_exec(fd)
    except e:
        return String(e)
    return String("no error")


def _error_of_punch(fd: Int32, offset: Int, length: Int) -> String:
    try:
        punch_hole(fd, offset, length)
    except e:
        return String(e)
    return String("no error")


def _error_of_fallocate(fd: Int32, offset: Int, length: Int) -> String:
    try:
        fallocate_keep_size(fd, offset, length)
    except e:
        return String(e)
    return String("no error")


def _block(dir: String) raises -> Int:
    """The hole size the tests punch: the file system's block, at least
    4096 bytes, so the range is whole blocks on every platform."""
    var unit = statvfs(dir).block_size
    if unit < 4096:
        unit = 4096
    return unit


def test_punch_hole_reads_zeros_and_keeps_size() raises:
    var dir = _scratch("punch")
    var path = dir + "/cells"
    var unit = _block(dir)
    var fd = RawWriteFd.open_truncate(path)
    var data = _filled(3 * unit, UInt8(0xAB))
    fd.write_bytes(Span(data))
    punch_hole(fd.raw(), unit, unit)
    fd.close()
    var got = _read_all(path)
    assert_equal(len(got), 3 * unit, "the file keeps its size")
    for i in range(3 * unit):
        if i >= unit and i < 2 * unit:
            assert_equal(Int(got[i]), 0, "the hole reads zeros")
        else:
            assert_equal(Int(got[i]), 0xAB, "bytes outside the hole stay")


def test_punch_hole_at_the_end_keeps_size() raises:
    var dir = _scratch("punch_end")
    var path = dir + "/cells"
    var unit = _block(dir)
    var fd = RawWriteFd.open_truncate(path)
    var data = _filled(2 * unit, UInt8(0x11))
    fd.write_bytes(Span(data))
    punch_hole(fd.raw(), unit, unit)
    fd.close()
    var got = _read_all(path)
    assert_equal(len(got), 2 * unit, "punching the last block keeps the size")
    for i in range(unit, 2 * unit):
        assert_equal(Int(got[i]), 0)
    assert_equal(Int(got[unit - 1]), 0x11)


def test_fallocate_keep_size_leaves_size_and_bytes() raises:
    var dir = _scratch("prealloc")
    var path = dir + "/cells"
    var fd = RawWriteFd.open_truncate(path)
    fd.write_bytes("one hundred".as_bytes())
    fallocate_keep_size(fd.raw(), 0, 1 << 20)
    # A range that starts past the end of the file.
    fallocate_keep_size(fd.raw(), 1 << 20, 65536)
    fd.close()
    var got = _read_all(path)
    assert_equal(len(got), 11, "keep-size allocation does not grow the file")
    assert_equal(String(unsafe_from_utf8=Span(got)), "one hundred")


def test_fdatasync_leaves_the_bytes_readable() raises:
    var dir = _scratch("datasync")
    var path = dir + "/journal"
    var fd = RawWriteFd.open_truncate(path)
    fd.write_bytes("entry".as_bytes())
    fdatasync(fd.raw())
    fd.close()
    assert_equal(String(unsafe_from_utf8=Span(_read_all(path))), "entry")


def test_a_closed_descriptor_answers_ebadf() raises:
    assert_equal(
        _error_of_fdatasync(Int32(-1)), "fdatasync(fd -1): EBADF (errno 9)"
    )
    assert_equal(
        _error_of_punch(Int32(-1), 0, 4096),
        "punch_hole(fd -1, offset 0, length 4096): EBADF (errno 9)",
    )
    assert_equal(
        _error_of_fallocate(Int32(-1), 0, 4096),
        "fallocate_keep_size(fd -1, offset 0, length 4096): EBADF (errno 9)",
    )


def test_close_on_exec_is_true_for_a_close_on_exec_pipe() raises:
    var pipe = make_pipe()
    assert_true(close_on_exec(pipe.read_end.raw()))
    assert_true(close_on_exec(pipe.write_end.raw()))
    _ = pipe^


def test_close_on_exec_is_false_for_a_dup_of_one() raises:
    var pipe = make_pipe()
    var copy = OwnedFd(external_call["dup", Int32](pipe.read_end.raw()))
    assert_true(copy.raw() >= 0, "dup(2) should succeed")
    assert_false(close_on_exec(copy.raw()))
    # The original keeps its flag: the flag is the descriptor's, not the
    # open file's.
    assert_true(close_on_exec(pipe.read_end.raw()))
    _ = copy^
    _ = pipe^


def test_close_on_exec_of_a_closed_descriptor_raises_ebadf() raises:
    assert_equal(
        _error_of_close_on_exec(Int32(-1)),
        "close_on_exec(fd -1): EBADF (errno 9)",
    )
    var errno = Errno.OTHER
    try:
        _ = close_on_exec(Int32(-1))
    except e:
        errno = e.errno
    assert_true(errno == Errno.EBADF)


def test_a_bad_range_is_refused_before_the_call() raises:
    # fd -1 would answer EBADF: the range check answers first.
    assert_equal(
        _error_of_punch(Int32(-1), -1, 4096),
        "punch_hole(fd -1, offset -1, length 4096): the offset must be at"
        " least 0 and the length at least 1",
    )
    assert_equal(
        _error_of_punch(Int32(-1), 0, 0),
        "punch_hole(fd -1, offset 0, length 0): the offset must be at least 0"
        " and the length at least 1",
    )
    assert_equal(
        _error_of_fallocate(Int32(-1), 0, -5),
        "fallocate_keep_size(fd -1, offset 0, length -5): the offset must be"
        " at least 0 and the length at least 1",
    )


def main() raises:
    var suite = TestSuite()
    suite.test[test_punch_hole_reads_zeros_and_keeps_size]()
    suite.test[test_punch_hole_at_the_end_keeps_size]()
    suite.test[test_fallocate_keep_size_leaves_size_and_bytes]()
    suite.test[test_fdatasync_leaves_the_bytes_readable]()
    suite.test[test_a_closed_descriptor_answers_ebadf]()
    suite.test[test_close_on_exec_is_false_for_a_dup_of_one]()
    suite.test[test_close_on_exec_is_true_for_a_close_on_exec_pipe]()
    suite.test[test_close_on_exec_of_a_closed_descriptor_raises_ebadf]()
    suite.test[test_a_bad_range_is_refused_before_the_call]()
    suite^.run()
