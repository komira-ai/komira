# =============================================================================
# test_ioctl.mojo: the ioctl wrapper, its block and its attached buffers
# =============================================================================
#
# - FIONREAD on a pipe holding five bytes writes 5 into the block: the
#   kernel writes through the block's address.
# - SIOCETHTOOL with ETHTOOL_GLINK on the loopback interface, asked through
#   a Unix socket (Linux): the request is an `ifreq` whose `ifr_data` points
#   to a separate `ethtool_value`, the shape of an IPMI request. The call
#   succeeds and the kernel writes the link state (0 or 1) into the attached
#   buffer, over the 0xFFFFFFFF it held, and leaves a second attached
#   buffer, in bytes it does not read, as it was. Without the address
#   written into the block the kernel answers EFAULT. After the call, and
#   after a call that fails, the block holds no address. Every network namespace has a
#   loopback interface and asking its link state needs no privilege; no
#   packet is sent.
# - A request that encodes a larger argument than the block holds is
#   refused (EINVAL) before the call.
# - An attachment whose address would not fit in the block (past its end or
#   at a negative offset), an empty one, a second one over the first's
#   slot, and a third one are each refused by exact text, and so is asking
#   for a slot that holds no buffer.
# - A request the descriptor does not take (TIOCGWINSZ on a pipe) answers
#   ENOTTY and a descriptor that is not open EBADF, by exact text.
#
# The request numbers are Linux's on x86_64 and arm64 and macOS's on arm64,
# the release platforms; SIOCETHTOOL has no macOS counterpart, and that
# case prints `SKIP <test>: <reason>` there.
# =============================================================================

from std.sys import size_of
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from libc.fd_write_all import write_all_fd
from libc.ioctl_calls import IoctlArg, ioctl
from libc.pipe import make_pipe
from libc.sys_error import Errno, SysError
from libc.unix_socket import unix_socketpair


def _fionread() -> UInt64:
    comptime if CompilationTarget.is_macos():
        return 0x4004667F  # _IOR('f', 127, int)
    else:
        return 0x541B


def _tiocgwinsz() -> UInt64:
    comptime if CompilationTarget.is_macos():
        return 0x40087468  # _IOR('t', 104, struct winsize)
    else:
        return 0x5413


# Linux's SIOCETHTOOL and ETHTOOL_GLINK (linux/sockios.h, linux/ethtool.h).
comptime _SIOCETHTOOL: UInt64 = 0x8946
comptime _ETHTOOL_GLINK = 0x0000000A
# struct ifreq: the interface name in 16 bytes, then the union whose
# `ifr_data` is a pointer; 40 bytes in all on a 64-bit platform.
comptime _IFREQ_BYTES = 40
comptime _IFR_DATA_OFFSET = 16


def _read_u32(bytes: List[UInt8], at: Int) -> UInt32:
    """The little-endian 32-bit word at `at` (both release architectures are
    little-endian)."""
    var v = UInt32(0)
    for i in range(4):
        v |= UInt32(bytes[at + i]) << UInt32(8 * i)
    return v


def _u32_bytes(*words: UInt32) -> List[UInt8]:
    var out = List[UInt8]()
    for w in words:
        for i in range(4):
            out.append(UInt8((w >> UInt32(8 * i)) & 0xFF))
    return out^


def _no_error() -> SysError:
    return SysError("no error", Int32(0))


def _attach_error(
    mut arg: IoctlArg, offset: Int, var buffer: List[UInt8]
) -> SysError:
    try:
        arg.attach(offset, buffer^)
    except e:
        return e.copy()
    return _no_error()


def _ioctl_error(fd: Int32, request: UInt64, mut arg: IoctlArg) -> SysError:
    try:
        _ = ioctl(fd, request, arg)
    except e:
        return e.copy()
    return _no_error()


def test_fionread_writes_the_count_into_the_block() raises:
    var pipe = make_pipe()
    var payload = List[UInt8]()
    for b in "hello".as_bytes():
        payload.append(b)
    _ = write_all_fd(pipe.write_end.raw(), Span(payload), "pipe")
    var arg = IoctlArg(List[UInt8](length=4, fill=UInt8(0)))
    var rc = ioctl(pipe.read_end.raw(), _fionread(), arg)
    _ = pipe^
    assert_equal(Int(rc), 0)
    assert_equal(_read_u32(arg.block, 0), UInt32(5))


def test_an_attached_buffer_is_pointed_to_from_the_block() raises:
    var pair = unix_socketpair()
    var ifreq = List[UInt8](length=_IFREQ_BYTES, fill=UInt8(0))
    ifreq[0] = UInt8(ord("l"))
    ifreq[1] = UInt8(ord("o"))
    var arg = IoctlArg(ifreq^)
    arg.attach(_IFR_DATA_OFFSET, _u32_bytes(_ETHTOOL_GLINK, 0xFFFFFFFF))
    # A second buffer in the union's unused bytes, which SIOCETHTOOL does not
    # read: had the two slots been crossed, the kernel would have written
    # the link state into this one and the first would be unchanged.
    comptime word = size_of[Int]()
    arg.attach(_IFR_DATA_OFFSET + word, _u32_bytes(0xA5A5A5A5, 0xA5A5A5A5))
    var rc = ioctl(pair.first.raw(), _SIOCETHTOOL, arg)
    assert_equal(Int(rc), 0)
    var value = arg.attached(0)
    assert_equal(_read_u32(value, 0), UInt32(_ETHTOOL_GLINK))
    var link = _read_u32(value, 4)
    assert_true(link == 0 or link == 1, "link state " + String(link))
    var untouched = arg.attached(1)
    assert_equal(_read_u32(untouched, 0), UInt32(0xA5A5A5A5))
    assert_equal(_read_u32(untouched, 4), UInt32(0xA5A5A5A5))
    # The interface name the kernel read is left as it was, and no address
    # is left in the block: both slots are zero again.
    assert_equal(arg.block[0], UInt8(ord("l")))
    assert_equal(arg.block[1], UInt8(ord("o")))
    for i in range(_IFR_DATA_OFFSET, _IFR_DATA_OFFSET + 2 * word):
        assert_equal(arg.block[i], UInt8(0), "address byte " + String(i))
    # A call that fails zeroes them too: TIOCGWINSZ is not a socket's.
    var e = _ioctl_error(pair.first.raw(), _tiocgwinsz(), arg)
    _ = pair^
    assert_true(e.errno == Errno.ENOTTY, String(e))
    for i in range(_IFR_DATA_OFFSET, _IFR_DATA_OFFSET + 2 * word):
        assert_equal(arg.block[i], UInt8(0), "address byte " + String(i))


def test_a_request_larger_than_the_block_is_refused() raises:
    var pipe = make_pipe()
    # FIONREAD's argument is a 4-byte int; a 2-byte block cannot hold it.
    var arg = IoctlArg(List[UInt8](length=2, fill=UInt8(0)))
    var request = _fionread()
    comptime if not CompilationTarget.is_macos():
        # Linux's FIONREAD encodes no size: ask _IOR('x', 1, 64 bytes)
        # instead, which no descriptor here takes, so only the size check can
        # refuse it before the call.
        request = (
            (UInt64(2) << 30) | (UInt64(64) << 16) | (UInt64(ord("x")) << 8) | 1
        )
    var e = _ioctl_error(pipe.read_end.raw(), request, arg)
    var fd = pipe.read_end.raw()
    _ = pipe^
    assert_true(e.errno == Errno.EINVAL, String(e))
    assert_equal(
        String(e),
        "ioctl(fd " + String(Int(fd)) + ", request " + hex(request)
        + "): the request takes more than the block's 2 bytes: EINVAL (errno"
        " 22)",
    )
    for b in arg.block:
        assert_equal(b, UInt8(0), "the block is left as it was")


def test_attachments_that_do_not_fit_are_refused() raises:
    comptime word = size_of[Int]()
    var arg = IoctlArg(List[UInt8](length=24, fill=UInt8(0)))
    var past_end = _attach_error(
        arg, 24 - word + 1, List[UInt8](length=1, fill=UInt8(0))
    )
    assert_true(past_end.errno == Errno.EINVAL, String(past_end))
    assert_equal(
        String(past_end),
        "ioctl: an address at offset " + String(24 - word + 1)
        + " does not fit in a block of 24 bytes: EINVAL (errno 22)",
    )
    var negative = _attach_error(arg, -1, List[UInt8](length=1, fill=UInt8(0)))
    assert_equal(
        String(negative),
        "ioctl: an address at offset -1 does not fit in a block of 24 bytes:"
        " EINVAL (errno 22)",
    )
    var empty = _attach_error(arg, 0, List[UInt8]())
    assert_equal(
        String(empty),
        "ioctl: an attached buffer holds no bytes: EINVAL (errno 22)",
    )
    assert_equal(arg.attached_count(), 0)
    arg.attach(0, List[UInt8](length=1, fill=UInt8(7)))
    var overlap = _attach_error(
        arg, word - 1, List[UInt8](length=1, fill=UInt8(0))
    )
    assert_equal(
        String(overlap),
        "ioctl: an address at offset " + String(word - 1)
        + " overlaps the one at offset 0: EINVAL (errno 22)",
    )
    arg.attach(word, List[UInt8](length=1, fill=UInt8(8)))
    var third = _attach_error(
        arg, 2 * word, List[UInt8](length=1, fill=UInt8(0))
    )
    assert_equal(
        String(third),
        "ioctl: a block takes at most 2 attached buffers: EINVAL (errno 22)",
    )
    assert_equal(arg.attached_count(), 2)
    assert_equal(arg.attached(0)[0], UInt8(7))
    assert_equal(arg.attached(1)[0], UInt8(8))
    # A second address wholly before the first does not overlap it.
    var before = IoctlArg(List[UInt8](length=24, fill=UInt8(0)))
    before.attach(word, List[UInt8](length=1, fill=UInt8(1)))
    before.attach(0, List[UInt8](length=1, fill=UInt8(2)))
    assert_equal(before.attached_count(), 2)
    assert_equal(before.attached(1)[0], UInt8(2))


def test_asking_for_a_slot_that_holds_no_buffer_is_refused() raises:
    var arg = IoctlArg(List[UInt8](length=16, fill=UInt8(0)))
    var none_yet = String("no error")
    try:
        _ = arg.attached(0)
    except e:
        none_yet = String(e)
    assert_equal(
        none_yet, "ioctl: no buffer is attached at index 0: EINVAL (errno 22)"
    )
    arg.attach(0, List[UInt8](length=1, fill=UInt8(1)))
    assert_equal(arg.attached_count(), 1)
    var second = String("no error")
    try:
        _ = arg.attached(1)
    except e:
        second = String(e)
    assert_equal(
        second, "ioctl: no buffer is attached at index 1: EINVAL (errno 22)"
    )


def test_a_request_the_descriptor_does_not_take_answers_its_errno() raises:
    var pipe = make_pipe()
    var fd = pipe.read_end.raw()
    var winsize = IoctlArg(List[UInt8](length=8, fill=UInt8(0)))
    var e = _ioctl_error(fd, _tiocgwinsz(), winsize)
    _ = pipe^
    assert_true(e.errno == Errno.ENOTTY, String(e))
    assert_equal(
        String(e),
        "ioctl(fd " + String(Int(fd)) + ", request " + hex(_tiocgwinsz())
        + "): ENOTTY (errno " + String(Int(e.code)) + ")",
    )
    var count = IoctlArg(List[UInt8](length=4, fill=UInt8(0)))
    var closed = _ioctl_error(Int32(-1), _fionread(), count)
    assert_true(closed.errno == Errno.EBADF, String(closed))
    assert_equal(
        String(closed),
        "ioctl(fd -1, request " + hex(_fionread()) + "): EBADF (errno 9)",
    )


def main() raises:
    var suite = TestSuite()
    suite.test[test_fionread_writes_the_count_into_the_block]()
    comptime if CompilationTarget.is_macos():
        print(
            "SKIP test_an_attached_buffer_is_pointed_to_from_the_block:"
            " SIOCETHTOOL is Linux's"
        )
        suite.skip[test_an_attached_buffer_is_pointed_to_from_the_block]()
    else:
        suite.test[test_an_attached_buffer_is_pointed_to_from_the_block]()
    suite.test[test_a_request_larger_than_the_block_is_refused]()
    suite.test[test_attachments_that_do_not_fit_are_refused]()
    suite.test[test_asking_for_a_slot_that_holds_no_buffer_is_refused]()
    suite.test[test_a_request_the_descriptor_does_not_take_answers_its_errno]()
    suite^.run()
