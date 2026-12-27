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
#   refused (EINVAL) before the call; a block of exactly that size reaches
#   the kernel.
# - An attachment whose address would not fit in the block (past its end or
#   at a negative offset), an empty one, a second one over the first's
#   slot, and a third one are each refused by exact text, and so is asking
#   for a slot that holds no buffer.
# - A request the descriptor does not take (TIOCGWINSZ on a pipe) answers
#   ENOTTY and a descriptor that is not open EBADF, by exact text.
#
# - `ioctl_request` gives each direction, group and number its own request
#   and refuses a size the encoding cannot hold; the named requests are the
#   platform's own numbers.
#
# Every request number comes from the C shim (`IoctlRequest.number()`,
# `ioctl_request`, `komira_libc_ethtool_glink`), none is spelled here.
# SIOCETHTOOL has no macOS counterpart, and that case prints
# `SKIP <test>: <reason>` there.
# =============================================================================

from std.ffi import external_call
from std.sys import size_of
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from libc.fd_write_all import write_all_fd
from libc.ioctl_calls import (
    IoctlArg,
    IoctlDirection,
    IoctlRequest,
    ioctl,
    ioctl_request,
)
from libc.pipe import make_pipe
from libc.sys_error import Errno, SysError
from libc.unix_socket import unix_socketpair


def _fionread() -> UInt64:
    return IoctlRequest.FIONREAD.number()


def _tiocgwinsz() -> UInt64:
    return IoctlRequest.TIOCGWINSZ.number()


def _ethtool_glink() -> UInt32:
    # FFI-BOUNDARY: `komira_libc_ethtool_glink(void) -> unsigned`
    # (native/komira_libc_at.c) takes nothing and returns linux/ethtool.h's
    # ETHTOOL_GLINK: no pointer crosses.
    return external_call["komira_libc_ethtool_glink", UInt32]()


def _ifreq_bytes() -> Int:
    # FFI-BOUNDARY: `komira_libc_ifreq_bytes(void) -> long long` and
    # `komira_libc_ifreq_data_offset(void) -> long long`
    # (native/komira_libc_at.c) take nothing and return sizeof(struct ifreq)
    # and offsetof(struct ifreq, ifr_data): no pointer crosses.
    return Int(external_call["komira_libc_ifreq_bytes", Int64]())


def _ifr_data_offset() -> Int:
    # FFI-BOUNDARY: as `_ifreq_bytes`.
    return Int(external_call["komira_libc_ifreq_data_offset", Int64]())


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
    var data_offset = _ifr_data_offset()
    var ifreq = List[UInt8](length=_ifreq_bytes(), fill=UInt8(0))
    ifreq[0] = UInt8(ord("l"))
    ifreq[1] = UInt8(ord("o"))
    var arg = IoctlArg(ifreq^)
    arg.attach(data_offset, _u32_bytes(_ethtool_glink(), 0xFFFFFFFF))
    # A second buffer in the union's unused bytes, which SIOCETHTOOL does not
    # read: had the two slots been crossed, the kernel would have written
    # the link state into this one and the first would be unchanged.
    comptime word = size_of[Int]()
    arg.attach(data_offset + word, _u32_bytes(0xA5A5A5A5, 0xA5A5A5A5))
    var rc = ioctl(pair.first.raw(), IoctlRequest.SIOCETHTOOL.number(), arg)
    assert_equal(Int(rc), 0)
    var value = arg.attached(0)
    assert_equal(_read_u32(value, 0), _ethtool_glink())
    var link = _read_u32(value, 4)
    assert_true(link == 0 or link == 1, "link state " + String(link))
    var untouched = arg.attached(1)
    assert_equal(_read_u32(untouched, 0), UInt32(0xA5A5A5A5))
    assert_equal(_read_u32(untouched, 4), UInt32(0xA5A5A5A5))
    # The interface name the kernel read is left as it was, and no address
    # is left in the block: both slots are zero again.
    assert_equal(arg.block[0], UInt8(ord("l")))
    assert_equal(arg.block[1], UInt8(ord("o")))
    for i in range(data_offset, data_offset + 2 * word):
        assert_equal(arg.block[i], UInt8(0), "address byte " + String(i))
    # A call that fails zeroes them too: TIOCGWINSZ is not a socket's.
    var e = _ioctl_error(pair.first.raw(), _tiocgwinsz(), arg)
    _ = pair^
    assert_true(e.errno == Errno.ENOTTY, String(e))
    for i in range(data_offset, data_offset + 2 * word):
        assert_equal(arg.block[i], UInt8(0), "address byte " + String(i))


def test_a_request_larger_than_the_block_is_refused() raises:
    var pipe = make_pipe()
    var fd = pipe.read_end.raw()
    # _IOR('x', 1, 64 bytes), which no descriptor here takes: a 2-byte block
    # is refused before the call, so only the size check can answer.
    var request = ioctl_request(IoctlDirection.READ, UInt8(ord("x")), 1, 64)
    var arg = IoctlArg(List[UInt8](length=2, fill=UInt8(0)))
    var e = _ioctl_error(fd, request, arg)
    assert_true(e.errno == Errno.EINVAL, String(e))
    assert_equal(
        String(e),
        "ioctl(fd " + String(Int(fd)) + ", request " + hex(request)
        + "): the request takes more than the block's 2 bytes: EINVAL (errno"
        " 22)",
    )
    for b in arg.block:
        assert_equal(b, UInt8(0), "the block is left as it was")
    # A block of exactly the encoded size passes the check and reaches the
    # kernel, which does not take the request on a pipe.
    var exact = IoctlArg(List[UInt8](length=64, fill=UInt8(0)))
    var asked = _ioctl_error(fd, request, exact)
    _ = pipe^
    assert_true(asked.errno == Errno.ENOTTY, String(asked))


def test_request_numbers_come_from_the_platform() raises:
    # Each direction of one group, number and size is its own request, and
    # the same arguments give the same number.
    var x = UInt8(ord("x"))
    var none = ioctl_request(IoctlDirection.NONE, x, 1, 0)
    var read = ioctl_request(IoctlDirection.READ, x, 1, 8)
    var write = ioctl_request(IoctlDirection.WRITE, x, 1, 8)
    var both = ioctl_request(IoctlDirection.READ_WRITE, x, 1, 8)
    assert_true(read != write and read != both and write != both)
    assert_true(none != read)
    assert_equal(read, ioctl_request(IoctlDirection.READ, x, 1, 8))
    assert_true(read != ioctl_request(IoctlDirection.READ, x, 2, 8))
    var y = UInt8(ord("y"))
    assert_true(read != ioctl_request(IoctlDirection.READ, y, 1, 8))
    assert_true(IoctlDirection.READ == IoctlDirection.READ)
    assert_true(not (IoctlDirection.READ == IoctlDirection.WRITE))
    # A size the encoding cannot hold is refused by exact text.
    for size in [-1, 1 << 14]:
        var refused = String("no error")
        try:
            _ = ioctl_request(IoctlDirection.READ, x, 1, size)
        except e:
            refused = String(e)
        assert_equal(
            refused,
            "ioctl: a request of " + String(size)
            + " bytes cannot be encoded: EINVAL (errno 22)",
        )
    # The named requests are the platform's: distinct, and SIOCETHTOOL only
    # where the platform has it.
    assert_true(_fionread() != 0 and _tiocgwinsz() != 0)
    assert_true(_fionread() != _tiocgwinsz())
    assert_true(IoctlRequest.FIONREAD == IoctlRequest.FIONREAD)
    assert_true(not (IoctlRequest.FIONREAD == IoctlRequest.TIOCGWINSZ))
    comptime if CompilationTarget.is_macos():
        assert_equal(IoctlRequest.SIOCETHTOOL.number(), UInt64(0))
        assert_equal(_ethtool_glink(), UInt32(0))
    else:
        assert_true(IoctlRequest.SIOCETHTOOL.number() != 0)
        assert_true(_ethtool_glink() != 0)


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
    suite.test[test_request_numbers_come_from_the_platform]()
    suite.test[test_attachments_that_do_not_fit_are_refused]()
    suite.test[test_asking_for_a_slot_that_holds_no_buffer_is_refused]()
    suite.test[test_a_request_the_descriptor_does_not_take_answers_its_errno]()
    suite^.run()
