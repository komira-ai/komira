# =============================================================================
# fuse/handover.mojo — the takeover of a live connection: every descriptor
# and the terms INIT agreed, kept by a supervisor and served by the next
# server without INIT.
# =============================================================================
#
# Ported from `crates/tsfuse/src/takeover.rs` and `Session::resume` of
# `crates/tsfuse/src/session.rs` (komira-ai/tierstore).
#
# The kernel ends the requests read on a `/dev/fuse` descriptor (the mount's
# or a clone) when the last descriptor of that open file closes, and keeps
# them on its processing queue while any stays open. So a supervisor keeps a
# `Handover`: a descriptor of every device of the connection, the mount's
# first, with the terms INIT agreed. The next server takes it (`receive`, or
# `from_fds` of a store that keeps descriptors only) and `resume`s it: no
# INIT is read, and `FUSE_NOTIFY_RESEND` is sent first, so every request a
# previous server read and did not answer comes back marked with
# `UNIQUE_RESEND`, to be read and answered once, on the descriptor that
# reads it again.
#
# THE TERMS travel in a sealed memfd in front of the devices, so a store that
# keeps only descriptors keeps a whole handover. They are a versioned record,
# little-endian: the magic `tsfuseHO`, `version u32`, `devices u32`, `minor
# u32`, 4 reserved bytes (0), `offered u64`, `granted u64`, `missing u64`,
# then the INIT reply as written to the kernel (`fuse_init_out`):
# `TERMS_V1_LEN` (112) bytes. Later versions only append, and a reader reads
# the first 112 bytes of any version from 1 on, so `tsfuse` and this package
# each take the other's handover. The first descriptor is read only once it
# is known to carry the memfd's seals: a device would lose the request a read
# takes.
#
# ON A SOCKET a handover is one message: the 8 bytes of the magic, with the
# terms memfd and every device as SCM_RIGHTS (at most 253 descriptors, so at
# most `MAX_DEVICES` devices). `send` passes a duplicate of each descriptor,
# and the sender keeps its own.
# =============================================================================

from std.memory import ArcPointer

from containers.slab import Slab
from libc.owned_fd import OwnedFd

from fuse._sys import (
    _dup,
    _recv_rights,
    _send_rights,
    _terms_create,
    _terms_read,
    _terms_sealed,
)
from fuse.device import FuseDevice
from fuse.header import OutHeader
from fuse.init import InitFlags, Negotiated
from fuse.mount_error import MountError, MountRefusal, _checked, _need
from fuse.replies import InitOut
from fuse.wire_bytes import _put_u32, _put_u64, _u32, _u64

# The most descriptors one SCM_RIGHTS message carries (`SCM_MAX_FD`).
comptime _SCM_MAX_FD: Int = 253

comptime MAX_DEVICES: Int = _SCM_MAX_FD - 1
"""The most devices a handover holds: one message carries the terms and
every device."""

comptime TERMS_V1_LEN: Int = 48 + InitOut.SIZE
"""The bytes of version 1 of the terms record."""

# The magic: the first bytes of the terms, and the whole data of a message.
comptime _MAGIC: StaticString = "tsfuseHO"

# The version of the terms record this package writes.
comptime _TERMS_VERSION: UInt32 = 1

# `FUSE_NOTIFY_RESEND`: the notify code of the RESEND notification.
comptime _NOTIFY_RESEND: Int32 = 7


struct Handover(Movable):
    """Every device descriptor of one FUSE connection, the mount's first,
    and the terms its INIT agreed: what a supervisor keeps so that a server
    can be replaced with no request lost."""

    var _negotiated: Negotiated
    var _devices: Slab[FuseDevice]

    def __init__(out self, negotiated: Negotiated, var device: FuseDevice):
        """The handover of a connection initialised with `negotiated`, with
        its first device (the one `resume` sends RESEND on); `add` the
        others."""
        self._negotiated = negotiated
        self._devices = Slab[FuseDevice](1)
        self._devices.append(device^)

    def add(mut self, var device: FuseDevice) raises MountError:
        """Adds the next device. Refuses `HANDOVER` past `MAX_DEVICES`."""
        var count = len(self._devices)
        _need(
            count < MAX_DEVICES,
            MountRefusal.HANDOVER,
            "a FUSE handover holds at most "
            + String(MAX_DEVICES)
            + " device descriptors, not "
            + String(count + 1),
        )
        self._devices.append(device^)

    def negotiated(self) -> Negotiated:
        """The terms INIT agreed."""
        return self._negotiated

    def devices(self) -> Int:
        """The number of devices."""
        return len(self._devices)

    def into_fds(deinit self) raises MountError -> Slab[OwnedFd]:
        """The handover as descriptors: a sealed memfd holding the terms,
        then every device in order. `from_fds` reads it back. Refuses
        `TERMS` when the memfd cannot be made."""
        var devices = self._devices^
        var terms = _encode_terms(self._negotiated, len(devices))
        var memfd = _checked(
            _terms_create(Span(terms)),
            MountRefusal.TERMS,
            "making the memfd of a FUSE handover's terms",
        )
        var fds = Slab[OwnedFd](len(devices) + 1)
        fds.append(OwnedFd(Int32(memfd)))
        while len(devices) > 0:
            fds.append(devices.take_at(0)._into_fd())
        return fds^

    @staticmethod
    def from_fds(var fds: Slab[OwnedFd]) raises MountError -> Handover:
        """The handover of `fds` as `into_fds` made them. Refuses `HANDOVER`
        for fewer than two descriptors (the terms and one device) and for a
        device count the terms do not name; `TERMS` for a first descriptor
        that is not the sealed memfd (it is not read), and for terms that
        are short, lack the magic or name version 0."""
        _need(
            len(fds) >= 2,
            MountRefusal.HANDOVER,
            "a FUSE handover needs at least one device descriptor",
        )
        var memfd = fds.take_at(0)
        var terms = _decode_terms(Span(_read_terms(memfd)))
        _need(
            Int(terms[1]) == len(fds),
            MountRefusal.HANDOVER,
            "the FUSE handover's terms name "
            + String(terms[1])
            + " devices and "
            + String(len(fds))
            + " came with them",
        )
        var handover = Handover(terms[0], FuseDevice.from_fd(fds.take_at(0)))
        while len(fds) > 0:
            handover.add(FuseDevice.from_fd(fds.take_at(0)))
        return handover^

    def send(self, socket: Int32) raises MountError:
        """Passes the handover on `socket` (a connected unix socket; a
        datagram or seqpacket one keeps the message whole) as one message:
        `into_fds` of a duplicate of each descriptor. This handover keeps its
        own. Refuses `HANDOVER` when a descriptor cannot be duplicated,
        `TERMS` when the memfd cannot be made, and `SOCKET` with the
        errno."""
        var fds = self._duplicate().into_fds()
        var numbers = List[Int32](capacity=len(fds))
        for i in range(len(fds)):
            numbers.append(fds[i].raw())
        var magic = _magic()
        _ = _checked(
            _send_rights(socket, Span(magic), numbers),
            MountRefusal.SOCKET,
            "passing a FUSE handover on its socket",
        )
        _ = fds^  # open until the message has gone

    @staticmethod
    def receive(socket: Int32) raises MountError -> Handover:
        """Waits for the handover `send` passes on `socket` and takes it. The
        descriptors of a message that is not a handover are closed. Refuses
        `SOCKET` with the errno (EMSGSIZE when the descriptors did not fit
        and some were lost); `HANDOVER` when the peer closed the socket first
        or the message is not a handover; and what `from_fds` refuses."""
        var data = List[UInt8](length=2 * _MAGIC.byte_length(), fill=0)
        var got = _recv_rights(socket, Span(data), _SCM_MAX_FD)
        # Owned at once, so each is closed on any refusal below.
        var fds = Slab[OwnedFd](len(got[1]))
        ref numbers = got[1]
        for i in range(len(numbers)):
            fds.append(OwnedFd(numbers[i]))
        var n = Int(
            _checked(
                got[0],
                MountRefusal.SOCKET,
                "passing a FUSE handover on its socket",
            )
        )
        _need(
            n > 0,
            MountRefusal.HANDOVER,
            "the socket of a FUSE handover closed before one was passed",
        )
        _need(
            List[UInt8](Span(data)[0:n]) == _magic(),
            MountRefusal.HANDOVER,
            "a message of "
            + String(n)
            + " bytes on the socket of a FUSE handover is not one",
        )
        return Handover.from_fds(fds^)

    def resume(deinit self) raises MountError -> List[ArcPointer[FuseDevice]]:
        """Serves the connection: its devices, in order, to read requests
        from and answer them on. No INIT is read. When the kernel granted
        `HAS_RESEND`, `FUSE_NOTIFY_RESEND` is sent on the first device before
        any is given out: every request a previous server read and did not
        answer comes back, marked with `UNIQUE_RESEND`. A kernel without it
        (before Linux 6.9) resends nothing: such a request waits until the
        connection ends.

        Refuses `HANDOVER` for a connection granted io_uring, whose requests
        held by a ring are never resent (its descriptors are closed, the
        connection left as it is), and `WRITE` when RESEND cannot be
        written."""
        _need(
            not self._negotiated.granted.contains(InitFlags.OVER_IO_URING),
            MountRefusal.HANDOVER,
            "a FUSE connection served on io_uring cannot be taken over",
        )
        var owned = self._devices^
        var devices = List[ArcPointer[FuseDevice]](capacity=len(owned))
        while len(owned) > 0:
            devices.append(ArcPointer(owned.take_at(0)))
        if self._negotiated.granted.contains(InitFlags.HAS_RESEND):
            # A header alone: unique 0, the notify code where an errno goes.
            var resend = OutHeader(
                len=UInt32(OutHeader.SIZE), error=_NOTIFY_RESEND, unique=0
            ).encode()
            devices[0][].write_reply(Span(resend))
        return devices^

    def _duplicate(self) raises MountError -> Handover:
        """Another handover of the same open devices (a duplicate of each)."""
        var copy = Handover(self._negotiated, _duplicate(self._devices[0]))
        for i in range(1, len(self._devices)):
            copy.add(_duplicate(self._devices[i]))
        return copy^


def _duplicate(device: FuseDevice) raises MountError -> FuseDevice:
    var fd = _checked(
        _dup(device.raw()),
        MountRefusal.HANDOVER,
        "duplicating FUSE device descriptor " + String(device.raw()),
    )
    return FuseDevice.from_fd(OwnedFd(Int32(fd)))


def _magic() -> List[UInt8]:
    return List[UInt8](_MAGIC.as_bytes())


def _encode_terms(negotiated: Negotiated, devices: Int) -> List[UInt8]:
    """Version 1 of the terms record for `negotiated` and `devices`."""
    var out = _magic()
    _put_u32(out, _TERMS_VERSION)
    _put_u32(out, UInt32(devices))
    _put_u32(out, negotiated.minor)
    _put_u32(out, 0)
    _put_u64(out, negotiated.offered.bits)
    _put_u64(out, negotiated.granted.bits)
    _put_u64(out, negotiated.missing.bits)
    negotiated.reply.encode_into(out)
    return out^


def _decode_terms(
    bytes: Span[UInt8, _]
) raises MountError -> Tuple[Negotiated, UInt32]:
    """The terms and the device count of a record of any version from 1 on:
    its first `TERMS_V1_LEN` bytes; what a later version appended is not
    read. Refuses `TERMS` for a record that is short, lacks the magic or
    names version 0."""
    _need(
        len(bytes) >= TERMS_V1_LEN,
        MountRefusal.TERMS,
        "the FUSE handover's terms are "
        + String(len(bytes))
        + " bytes, shorter than the "
        + String(TERMS_V1_LEN)
        + " of version 1",
    )
    _need(
        List[UInt8](bytes[0 : _MAGIC.byte_length()]) == _magic(),
        MountRefusal.TERMS,
        "the FUSE handover's terms do not start with its magic",
    )
    _need(
        _u32(bytes, 8) != 0,
        MountRefusal.TERMS,
        "the FUSE handover's terms name version 0; versions start at 1",
    )
    var negotiated = Negotiated(
        minor=_u32(bytes, 16),
        offered=InitFlags(_u64(bytes, 24)),
        granted=InitFlags(_u64(bytes, 32)),
        missing=InitFlags(_u64(bytes, 40)),
        reply=InitOut._read(bytes[48:TERMS_V1_LEN]),
    )
    return (negotiated, _u32(bytes, 12))


def _read_terms(memfd: OwnedFd) raises MountError -> List[UInt8]:
    """The first `TERMS_V1_LEN` bytes of the terms memfd `memfd`, read only
    when it carries the seals `into_fds` adds. (Borrowed, so it stays open
    across the reads.)"""
    var fd = memfd.raw()
    _need(
        _terms_sealed(fd),
        MountRefusal.TERMS,
        "the first descriptor of a FUSE handover is not its sealed terms memfd",
    )
    var buf = List[UInt8](length=TERMS_V1_LEN, fill=0)
    var n = _checked(
        _terms_read(fd, Span(buf)),
        MountRefusal.TERMS,
        "reading the memfd of a FUSE handover's terms",
    )
    return List[UInt8](Span(buf)[0 : Int(n)])
