# =============================================================================
# ioctl_calls.mojo: ioctl(2) with a byte block and attached buffers
# =============================================================================
#
# `ioctl(fd, request, arg)` passes the address of `arg.block` as the
# argument of the request, so the kernel reads and writes the block in
# place. A request whose argument holds pointers to other buffers (the
# Linux IPMI device's `ipmi_req`: the address and the message data) gets
# them with `IoctlArg.attach(offset, buffer)`: during the call, the address
# of each attached buffer is written into the block at its offset, and
# zeroed there again before the call returns, so no address is left in a
# value the caller holds. After the call `arg.block` and
# `arg.attached(i)` hold what the kernel wrote.
#
# The layout of the block and of each attached buffer is the caller's, who
# knows the request: the block must be at least as large as what the
# request reads and writes, and each length the block gives the kernel for
# an attached buffer must not exceed that buffer. Where the request number
# encodes the size of its argument (Linux's _IOC_SIZE, macOS's
# IOCPARM_LEN), a block smaller than that size is refused before the call.
#
# Bounded by construction: an `IoctlArg` has `IOCTL_MAX_ATTACHED` slots,
# two fields fixed when it is made.
#
# FFI-BOUNDARY: `komira_libc_ioctl_size(unsigned long long) -> long long`
# takes and returns integers; `komira_libc_ioctl(int fd, unsigned long long
# request, unsigned char *block, long long len, long long off0, unsigned
# char *buf0, long long off1, unsigned char *buf1, long long *result)`
# (native/komira_libc_at.c) takes the block, the two attached buffers and
# the result slot, all owned by the `IoctlArg` (or by `ioctl` as a local)
# that outlives the call; the C side writes the two addresses into the
# block, makes the call, zeroes them again, and keeps no pointer.
# =============================================================================

from std.ffi import external_call
from std.sys import size_of

from libc.sys_error import SysError, _einval, _fd_name

# The most attached buffers one block takes: what the Linux IPMI requests
# need (the address and the message data).
comptime IOCTL_MAX_ATTACHED = 2

# The bytes of an address written into the block: the size of a pointer.
comptime _ADDRESS_BYTES = size_of[Int]()


def _refuse(why: String) raises SysError:
    raise SysError("ioctl: " + why, _einval())


struct IoctlArg(Movable):
    """The argument of one `ioctl`: `block`, the bytes whose address the
    request takes, and up to `IOCTL_MAX_ATTACHED` attached buffers, each of
    whose address is written into the block at its offset during the call.
    """

    var block: List[UInt8]
    # The two slots, fixed when the argument is made: a buffer and its
    # offset in the block, -1 while the slot is free.
    var _first: List[UInt8]
    var _first_offset: Int
    var _second: List[UInt8]
    var _second_offset: Int

    def __init__(out self, var block: List[UInt8]):
        self.block = block^
        self._first = List[UInt8]()
        self._first_offset = -1
        self._second = List[UInt8]()
        self._second_offset = -1

    def attach(mut self, offset: Int, var buffer: List[UInt8]) raises SysError:
        """Attach `buffer`: its address is written into the block at byte
        `offset` for the call.

        Raises a `SysError` (EINVAL) for a buffer past `IOCTL_MAX_ATTACHED`,
        an address that would not fit in the block, one that overlaps an
        address attached before, or an empty buffer.
        """
        if self._second_offset >= 0:
            _refuse(
                "a block takes at most " + String(IOCTL_MAX_ATTACHED)
                + " attached buffers"
            )
        if offset < 0 or offset + _ADDRESS_BYTES > len(self.block):
            _refuse(
                "an address at offset " + String(offset)
                + " does not fit in a block of " + String(len(self.block))
                + " bytes"
            )
        var other = self._first_offset
        if (
            other >= 0
            and offset < other + _ADDRESS_BYTES
            and other < offset + _ADDRESS_BYTES
        ):
            _refuse(
                "an address at offset " + String(offset)
                + " overlaps the one at offset " + String(other)
            )
        if len(buffer) == 0:
            _refuse("an attached buffer holds no bytes")
        if other < 0:
            self._first = buffer^
            self._first_offset = offset
        else:
            self._second = buffer^
            self._second_offset = offset

    def attached_count(self) -> Int:
        """How many buffers are attached."""
        if self._second_offset >= 0:
            return 2
        if self._first_offset >= 0:
            return 1
        return 0

    def attached(self, index: Int) raises SysError -> List[UInt8]:
        """A copy of the attached buffer `index` (0 for the first attached,
        1 for the second), as the last call left it.

        Raises a `SysError` (EINVAL) for an index no buffer is attached at.
        """
        if index == 0 and self._first_offset >= 0:
            return self._first.copy()
        if index == 1 and self._second_offset >= 0:
            return self._second.copy()
        raise SysError(
            "ioctl: no buffer is attached at index " + String(index), _einval()
        )


def _request_text(fd: Int32, request: UInt64) -> String:
    return "ioctl(" + _fd_name(fd) + ", request " + hex(request) + ")"


def ioctl(fd: Int32, request: UInt64, mut arg: IoctlArg) raises SysError -> Int32:
    """Make the request `request` of the descriptor `fd` (ioctl(2)) with the
    address of `arg.block` as its argument, each attached buffer's address
    written into the block for the call. Returns what the call returned (0
    for most requests). A call interrupted by a signal is made again.

    Raises a `SysError`: EINVAL for a block smaller than the size the
    request encodes (before any call), ENOTTY for a request the descriptor
    does not take, EBADF for a descriptor that is not open, and whatever
    errno the request answers.
    """
    var encoded = Int(external_call["komira_libc_ioctl_size", Int64](request))
    if encoded > len(arg.block):
        raise SysError(
            _request_text(fd, request) + ": the request takes more than the"
            " block's " + String(len(arg.block)) + " bytes",
            _einval(),
        )
    var result = List[Int64](length=1, fill=Int64(0))
    # SAFETY: the block, both attached buffers and `result` are Lists owned
    # by `arg` (borrowed mutably for the whole call) or by this function,
    # and outlive the synchronous call. The C side writes the two addresses
    # into the block at offsets `attach` checked to fit (an unused slot has
    # offset -1 and its pointer is ignored), lets the kernel read and write
    # the block and the buffers, zeroes the addresses again and keeps no
    # pointer.
    var e = external_call["komira_libc_ioctl", Int32](
        fd,
        request,
        arg.block.unsafe_ptr(),
        Int64(len(arg.block)),
        Int64(arg._first_offset),
        arg._first.unsafe_ptr(),
        Int64(arg._second_offset),
        arg._second.unsafe_ptr(),
        result.unsafe_ptr(),
    )
    if e != 0:
        raise SysError(_request_text(fd, request), e)
    return Int32(result[0])
