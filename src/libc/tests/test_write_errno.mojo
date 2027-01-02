# =============================================================================
# test_write_errno.mojo: a failed write names its errno
# =============================================================================
#
# `write_all_fd` and `RawWriteFd`'s `write_bytes`, `pwrite_at` and
# `writev_addr_len` raise a `SysError` whose `errno` tells a full disk
# (ENOSPC) from a descriptor that is not open (EBADF), and whose text is the
# call's own context followed by "<NAME> (errno <code>)".
#
# The full disk is `/dev/full`, every write to which fails with ENOSPC. Linux
# has it; macOS does not, and there those cases are skipped with the reason
# printed. A descriptor that is not open is fd -1 for `write_all_fd` (the
# kernel answers EBADF) and a closed `RawWriteFd` for its methods (refused
# before any call, with EBADF). ENOSPC is 28 and EBADF 9 on both platforms;
# EDQUOT is 122 on Linux and 69 on macOS.
#
# A write a signal interrupted before it wrote anything (EINTR) is made
# again. The C shim's test hook `komira_libc_fail_next_writes_with_eintr`
# makes the next writes on this thread fail with EINTR before the system
# call, so each case drives the retry with no real signal to race, and
# checks that every injected failure was met and the bytes landed.
# =============================================================================

from std.ffi import external_call
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from libc.at_calls import OpenFlags, at_cwd, openat
from libc.fd_write_all import write_all_fd
from libc.posix import _read_env
from libc.posix_io import RawWriteFd
from libc.sys_error import Errno, SysError


comptime _FULL = "/dev/full"


def _no_error() -> SysError:
    return SysError("no error", Int32(0))


def _scratch(tag: String) raises -> String:
    """A new file path for one test under $TEST_TMPDIR, which the runner
    makes private to this run."""
    var root = _read_env("TEST_TMPDIR")
    if root.byte_length() == 0:
        raise Error("TEST_TMPDIR is unset: run under the test runner")
    return root + "/write_errno_" + tag


def _write_all_error(fd: Int32, payload: String, context: String) -> SysError:
    try:
        _ = write_all_fd(fd, payload.as_bytes(), context)
    except e:
        return e.copy()
    return _no_error()


def _full_fd() raises -> RawWriteFd:
    return RawWriteFd.open_existing_append(_FULL)


def _closed_fd(tag: String) raises -> RawWriteFd:
    var fd = RawWriteFd.open_truncate(_scratch(tag))
    fd.close()
    return fd^


def _write_bytes_error(mut fd: RawWriteFd, payload: String) -> SysError:
    try:
        fd.write_bytes(payload.as_bytes())
    except e:
        return e.copy()
    return _no_error()


def _pwrite_error(fd: RawWriteFd, offset: Int, payload: String) -> SysError:
    try:
        fd.pwrite_at(offset, payload.as_bytes())
    except e:
        return e.copy()
    return _no_error()


def _writev_error(mut fd: RawWriteFd, a: String, b: String) -> SysError:
    var addrs = List[Int]()
    var lens = List[Int]()
    # SAFETY: `a` and `b` are borrowed for the whole function, so the bytes
    # stay alive until after the writev call that reads these addresses.
    addrs.append(Int(a.unsafe_ptr()))
    lens.append(a.byte_length())
    addrs.append(Int(b.unsafe_ptr()))
    lens.append(b.byte_length())
    try:
        _ = fd.writev_addr_len(Span(addrs), Span(lens))
    except e:
        return e.copy()
    return _no_error()


def _fail_next_writes_with_eintr(n: Int):
    external_call["komira_libc_fail_next_writes_with_eintr", NoneType](
        Int32(n)
    )


def _eintr_writes_pending() -> Int:
    return Int(external_call["komira_libc_eintr_writes_pending", Int32]())


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


comptime _TRUNCATED = (
    ". The byte stream is TRUNCATED; refusing to report success over a"
    " partial write"
)


# -----------------------------------------------------------------------------
# The Errno names a full disk and a full quota.
# -----------------------------------------------------------------------------


def test_errno_maps_enospc_and_edquot_from_the_platform_number() raises:
    var nospc = SysError("probe", Int32(28))
    assert_true(nospc.errno == Errno.ENOSPC)
    assert_equal(String(nospc), "probe: ENOSPC (errno 28)")
    var edquot: Int32 = 69 if CompilationTarget.is_macos() else 122
    var quota = SysError("probe", edquot)
    assert_true(quota.errno == Errno.EDQUOT)
    assert_true(not (quota.errno == Errno.ENOSPC))
    assert_equal(
        String(quota), "probe: EDQUOT (errno " + String(Int(edquot)) + ")"
    )


# -----------------------------------------------------------------------------
# write_all_fd
# -----------------------------------------------------------------------------


def test_write_all_fd_to_a_full_device_raises_enospc() raises:
    var full = openat(at_cwd(), _FULL, OpenFlags.WRITE_ONLY)
    var e = _write_all_error(full.raw(), "data", "full")
    # Keeps `full` open until the write has been made: it closes its
    # descriptor when dropped, which is right after its last use.
    _ = full^
    assert_true(e.errno == Errno.ENOSPC)
    assert_equal(Int(e.code), 28)
    assert_equal(
        String(e),
        "full: write(2) returned -1 for a 4-byte call with 4 of 4 bytes"
        " unwritten"
        + _TRUNCATED
        + ": ENOSPC (errno 28)",
    )


def test_write_all_fd_to_a_descriptor_not_open_raises_ebadf() raises:
    var e = _write_all_error(Int32(-1), "data", "demo")
    assert_true(e.errno == Errno.EBADF)
    assert_equal(
        String(e),
        "demo: write(2) returned -1 for a 4-byte call with 4 of 4 bytes"
        " unwritten"
        + _TRUNCATED
        + ": EBADF (errno 9)",
    )


def test_write_all_fd_refuses_a_clamp_of_zero_with_einval() raises:
    var e: SysError
    try:
        _ = write_all_fd(Int32(-1), "data".as_bytes(), "demo", max_call_bytes=0)
        e = _no_error()
    except err:
        e = err.copy()
    assert_true(e.errno == Errno.EINVAL)
    assert_equal(
        String(e),
        "demo: write_all_fd was given max_call_bytes=0, which cannot make"
        " progress. It must be > 0: EINVAL (errno 22)",
    )


# -----------------------------------------------------------------------------
# RawWriteFd
# -----------------------------------------------------------------------------


def test_write_bytes_to_a_full_device_raises_enospc() raises:
    var fd = _full_fd()
    var e = _write_bytes_error(fd, "data")
    assert_true(e.errno == Errno.ENOSPC)
    assert_equal(
        String(e),
        "RawWriteFd.write_bytes: write(2) failed at off=0 (rc=-1): ENOSPC"
        " (errno 28)",
    )


def test_pwrite_at_to_a_full_device_raises_enospc() raises:
    var fd = _full_fd()
    var e = _pwrite_error(fd, 0, "data")
    assert_true(e.errno == Errno.ENOSPC)
    assert_equal(
        String(e),
        "RawWriteFd.pwrite_at: pwrite(2) failed at offset=0 (rc=-1): ENOSPC"
        " (errno 28)",
    )


def test_writev_addr_len_to_a_full_device_raises_enospc() raises:
    var fd = _full_fd()
    var e = _writev_error(fd, "abc", "de")
    assert_true(e.errno == Errno.ENOSPC)
    assert_equal(
        String(e),
        "RawWriteFd.writev_addr_len: writev(2) failed (rc=-1, n_iovs=2,"
        " total_bytes=5): ENOSPC (errno 28)",
    )


def test_write_bytes_to_a_closed_fd_raises_ebadf() raises:
    var fd = _closed_fd("closed_write_bytes")
    var e = _write_bytes_error(fd, "data")
    assert_true(e.errno == Errno.EBADF)
    assert_equal(
        String(e), "RawWriteFd.write_bytes: fd is closed: EBADF (errno 9)"
    )


def test_pwrite_at_to_a_closed_fd_raises_ebadf() raises:
    var fd = _closed_fd("closed_pwrite")
    var e = _pwrite_error(fd, 0, "data")
    assert_true(e.errno == Errno.EBADF)
    assert_equal(
        String(e), "RawWriteFd.pwrite_at: fd is closed: EBADF (errno 9)"
    )


def test_writev_addr_len_to_a_closed_fd_raises_ebadf() raises:
    var fd = _closed_fd("closed_writev")
    var e = _writev_error(fd, "abc", "de")
    assert_true(e.errno == Errno.EBADF)
    assert_equal(
        String(e), "RawWriteFd.writev_addr_len: fd is closed: EBADF (errno 9)"
    )


def test_pwrite_at_refuses_a_negative_offset_with_einval() raises:
    var fd = RawWriteFd.open_truncate(_scratch("negative_offset"))
    var e = _pwrite_error(fd, -1, "data")
    assert_true(e.errno == Errno.EINVAL)
    assert_equal(
        String(e),
        "RawWriteFd.pwrite_at: negative offset (-1): EINVAL (errno 22)",
    )


# -----------------------------------------------------------------------------
# A write a signal interrupted is made again.
# -----------------------------------------------------------------------------


def test_write_all_fd_makes_an_interrupted_write_again() raises:
    var path = _scratch("eintr_write_all")
    var fd = openat(
        at_cwd(), path, OpenFlags.WRITE_ONLY | OpenFlags.CREATE, 0o600
    )
    _fail_next_writes_with_eintr(2)
    assert_equal(write_all_fd(fd.raw(), "data".as_bytes(), "eintr"), 4)
    assert_equal(_eintr_writes_pending(), 0)
    _ = fd^
    assert_equal(_read(path), "data")


def test_write_bytes_makes_an_interrupted_write_again() raises:
    var path = _scratch("eintr_write_bytes")
    var fd = RawWriteFd.open_truncate(path)
    _fail_next_writes_with_eintr(2)
    fd.write_bytes("data".as_bytes())
    assert_equal(_eintr_writes_pending(), 0)
    fd.close()
    assert_equal(_read(path), "data")


def test_pwrite_at_makes_an_interrupted_write_again() raises:
    var path = _scratch("eintr_pwrite")
    var fd = RawWriteFd.open_truncate(path)
    fd.write_bytes("abc".as_bytes())
    _fail_next_writes_with_eintr(2)
    fd.pwrite_at(3, "de".as_bytes())
    assert_equal(_eintr_writes_pending(), 0)
    fd.close()
    assert_equal(_read(path), "abcde")


def test_writev_addr_len_makes_an_interrupted_write_again() raises:
    var path = _scratch("eintr_writev")
    var fd = RawWriteFd.open_truncate(path)
    var a = String("abc")
    var b = String("de")
    var addrs = List[Int]()
    var lens = List[Int]()
    # SAFETY: `a` and `b` are locals that outlive the writev call that reads
    # these addresses (kept alive by the `_ =` lines after it).
    addrs.append(Int(a.unsafe_ptr()))
    lens.append(a.byte_length())
    addrs.append(Int(b.unsafe_ptr()))
    lens.append(b.byte_length())
    _fail_next_writes_with_eintr(1)
    assert_equal(fd.writev_addr_len(Span(addrs), Span(lens)), 5)
    _ = a
    _ = b
    assert_equal(_eintr_writes_pending(), 0)
    fd.close()
    assert_equal(_read(path), "abcde")


comptime _FULL_SKIP = (
    "macOS has no /dev/full, the device whose writes fail with ENOSPC"
)


def main() raises:
    var suite = TestSuite()
    suite.test[test_errno_maps_enospc_and_edquot_from_the_platform_number]()
    suite.test[test_pwrite_at_makes_an_interrupted_write_again]()
    suite.test[test_pwrite_at_refuses_a_negative_offset_with_einval]()
    suite.test[test_pwrite_at_to_a_closed_fd_raises_ebadf]()
    suite.test[test_write_all_fd_makes_an_interrupted_write_again]()
    suite.test[test_write_all_fd_refuses_a_clamp_of_zero_with_einval]()
    suite.test[test_write_all_fd_to_a_descriptor_not_open_raises_ebadf]()
    suite.test[test_write_bytes_makes_an_interrupted_write_again]()
    suite.test[test_write_bytes_to_a_closed_fd_raises_ebadf]()
    suite.test[test_writev_addr_len_makes_an_interrupted_write_again]()
    suite.test[test_writev_addr_len_to_a_closed_fd_raises_ebadf]()
    # The cases that write to /dev/full.
    comptime if CompilationTarget.is_linux():
        suite.test[test_pwrite_at_to_a_full_device_raises_enospc]()
        suite.test[test_write_all_fd_to_a_full_device_raises_enospc]()
        suite.test[test_write_bytes_to_a_full_device_raises_enospc]()
        suite.test[test_writev_addr_len_to_a_full_device_raises_enospc]()
    else:
        suite.test[test_pwrite_at_to_a_full_device_raises_enospc]()
        print(
            "SKIP test_pwrite_at_to_a_full_device_raises_enospc: "
            + _FULL_SKIP
        )
        suite.skip[test_pwrite_at_to_a_full_device_raises_enospc]()
        suite.test[test_write_all_fd_to_a_full_device_raises_enospc]()
        print(
            "SKIP test_write_all_fd_to_a_full_device_raises_enospc: "
            + _FULL_SKIP
        )
        suite.skip[test_write_all_fd_to_a_full_device_raises_enospc]()
        suite.test[test_write_bytes_to_a_full_device_raises_enospc]()
        print(
            "SKIP test_write_bytes_to_a_full_device_raises_enospc: "
            + _FULL_SKIP
        )
        suite.skip[test_write_bytes_to_a_full_device_raises_enospc]()
        suite.test[test_writev_addr_len_to_a_full_device_raises_enospc]()
        print(
            "SKIP test_writev_addr_len_to_a_full_device_raises_enospc: "
            + _FULL_SKIP
        )
        suite.skip[test_writev_addr_len_to_a_full_device_raises_enospc]()
    suite^.run()
