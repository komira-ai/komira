# =============================================================================
# fuse/device.mojo — one `/dev/fuse` descriptor of a connection.
# =============================================================================
#
# Ported from `DevFd` of `crates/tsfuse/src/dev.rs` (komira-ai/tierstore): the
# descriptor a mount made, or a clone of it (`FUSE_DEV_IOC_CLONE`). Each
# clone has its own processing queue in the kernel, so a reply is written to
# the descriptor that read its request (a `Replier` holds that descriptor,
# replier.mojo); every clone reads from the one input queue of the
# connection. One read takes one whole request and one write gives one whole
# reply: the kernel never splits or joins them.
# =============================================================================

from libc.owned_fd import OwnedFd

from fuse._sys import _clone, _open, _read, _write, _write2
from fuse.mount_error import MountError, MountRefusal, _checked, _need

comptime DEV_FUSE = "/dev/fuse"
"""The path of the FUSE device."""


struct FuseDevice(Movable):
    """A `/dev/fuse` descriptor, bound to a connection (or, before a mount,
    to none). It closes the descriptor when dropped."""

    var _fd: OwnedFd

    def __init__(out self, var fd: OwnedFd):
        self._fd = fd^

    @staticmethod
    def open(path: String = DEV_FUSE) raises MountError -> FuseDevice:
        """The device at `path`, opened for reading and writing,
        close-on-exec, in blocking mode. Refuses `OPEN` with the errno."""
        var fd = _checked(_open(path), MountRefusal.OPEN, "opening " + path)
        return FuseDevice(OwnedFd(Int32(fd)))

    @staticmethod
    def from_fd(var fd: OwnedFd) -> FuseDevice:
        """Takes `fd` as a FUSE device descriptor: one a mount made, one a
        supervisor held, or one end of a datagram socket pair, which like the
        device gives one message per read and takes one per write."""
        return FuseDevice(fd^)

    def raw(self) -> Int32:
        """The descriptor's number, lent: the device keeps it and closes it."""
        return self._fd.raw()

    def clone_reader(self, path: String = DEV_FUSE) raises MountError -> FuseDevice:
        """A new descriptor of this one's connection, with its own processing
        queue: the device at `path` opened again (refused `OPEN`) and bound
        with `FUSE_DEV_IOC_CLONE` (refused `CLONE` when this descriptor is not
        bound to a connection: EINVAL in the kernel's source, EPERM on some
        kernels; ENOTTY when it is not a FUSE device). The clone is in
        blocking mode."""
        var new = FuseDevice.open(path)
        _ = _checked(
            _clone(new.raw(), self.raw()),
            MountRefusal.CLONE,
            "cloning FUSE descriptor " + String(self.raw()),
        )
        return new^

    def read_frame[o: MutOrigin](self, buffer: Span[UInt8, o]) raises MountError -> Int:
        """One `read(2)` into `buffer`: one whole request, its byte count.
        0 when the connection is gone (unmounted, or aborted: the kernel's
        ENODEV). Refuses `READ` with the errno; the kernel refuses a buffer
        smaller than the largest request it may send with EINVAL."""
        return Int(
            _checked(_read(self.raw(), buffer), MountRefusal.READ, "reading the FUSE device")
        )

    def write_reply(self, reply: Span[UInt8, _]) raises MountError:
        """One `write(2)` of a whole reply. Refuses `WRITE` with the errno
        (ENOENT for a request this descriptor did not read or that was
        answered, EINVAL for a malformed reply), and `WRITE` with no errno
        when part of it was written."""
        var what = "writing a FUSE reply of " + String(len(reply)) + " bytes"
        var n = _checked(_write(self.raw(), reply), MountRefusal.WRITE, what)
        _need(
            Int(n) == len(reply),
            MountRefusal.WRITE,
            what + " wrote " + String(n) + " bytes",
        )

    def _write_parts(self, head: Span[UInt8, _], body: Span[UInt8, _]) raises MountError:
        """`write_reply` of `head` then `body`, in one `writev(2)`."""
        var total = len(head) + len(body)
        var what = "writing a FUSE reply of " + String(total) + " bytes"
        var n = _checked(_write2(self.raw(), head, body), MountRefusal.WRITE, what)
        _need(
            Int(n) == total,
            MountRefusal.WRITE,
            what + " wrote " + String(n) + " bytes",
        )

    def _into_fd(deinit self) -> OwnedFd:
        """The descriptor, given away (a hand-over's)."""
        return self._fd^
