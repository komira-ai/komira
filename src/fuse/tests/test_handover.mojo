# =============================================================================
# fuse/tests/test_handover.mojo — the takeover of a live connection: every
# descriptor and the terms INIT agreed, kept, passed, and served again.
# =============================================================================
#
# The cases follow `src/takeover.rs` of `crates/tsfuse` (SHA-256
# 72da447f199928a0a60ac0b0a2539f36fc3c4f5c8c250c28531bbe2047d6dd2b) and
# `tests/takeover.rs` (SHA-256
# c3169b6ab3e5e0aa7e653289a85a3c32ab85978b02d5639b0cb86a6538d56133) of
# komira-ai/tierstore. `_V1` is a copy of the `V1` constant of
# `src/takeover.rs`, the bytes of version 1 of the terms record that both
# releases read. Datagram socket pairs stand in for the device, the test
# holding the kernel's end. Each test holds that:
#   * the terms of a tree mount on protocol 7.45 encode to tsfuse's bytes and
#     decode back; a later version's appended bytes are ignored; a record
#     that is short, lacks the magic or names version 0 is refused `TERMS`;
#   * a handover as descriptors is the sealed terms memfd, then every device
#     in order; a first descriptor that is not that memfd is refused before
#     anything is read from it; a device count the terms do not name, no
#     device, and more than `MAX_DEVICES` are refused `HANDOVER`;
#   * on a socket a handover passes whole and the sender keeps its own; a
#     socket closed first, a message that is not a handover, and a
#     descriptor that is not a socket are refused;
#   * the next server resumes a live descriptor: `FUSE_NOTIFY_RESEND` goes
#     to the kernel, and the request the previous server read and left is
#     read again and answered on the descriptor that read it; a kernel that
#     did not grant `HAS_RESEND` is sent nothing; a connection on io_uring is
#     refused, and a RESEND the device refuses is refused `WRITE`;
#   * a device that cannot be duplicated is refused `HANDOVER` before
#     anything is sent.
# =============================================================================

from std.builtin.swap import swap
from std.memory import ArcPointer
from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_true

from containers.slab import Slab
from fuse import (
    FuseDevice,
    Handover,
    InHeader,
    InitConfig,
    InitFlags,
    InitIn,
    MAX_DEVICES,
    MountRefusal,
    Negotiated,
    OutHeader,
    Replier,
    TERMS_V1_LEN,
    UNIQUE_RESEND,
    parse_request,
)
from fuse.handover import _decode_terms, _encode_terms
from libc.owned_fd import OwnedFd
from libc.unix_socket import SocketKind, recv_frame, send_frame, unix_socketpair
from runtime_paths import test_tmpdir

comptime _MARKER: UInt8 = 0xEE
comptime _NOTIFY_RESEND: Int32 = 7

# Version 1 of the record, byte for byte: the magic; version 1, 3 devices,
# minor 45, 4 reserved bytes; offered and granted (ASYNC_READ, INIT_EXT,
# HAS_RESEND); missing (the tree's other required flags); then
# `fuse_init_out`: 7.45, readahead 64 KiB, the flags, background 1024 and
# 768, max_write 4096, time_gran 1, max_pages 0, flags2 HAS_RESEND, zeros.
comptime _V1: StaticString = (
    "747366757365484f0100000003000000"
    "2d000000000000000100004080000000"
    "01000040800000008060c60100000000"
    "070000002d0000000000010001000040"
    "00040003001000000100000000000000"
    "80000000000000000000000000000000"
    "00000000000000000000000000000000"
)


def _nibble(c: UInt8) -> UInt8:
    if c >= UInt8(ord("a")):
        return c - UInt8(ord("a")) + 10
    return c - UInt8(ord("0"))


def _unhex(hex: StaticString) -> List[UInt8]:
    var out = List[UInt8]()
    var bytes = hex.as_bytes()
    for i in range(0, len(bytes), 2):
        out.append(_nibble(bytes[i]) * 16 + _nibble(bytes[i + 1]))
    return out^


def _negotiated(flags: InitFlags) raises -> Negotiated:
    """The terms of a tree mount on a kernel of protocol 7.45 offering
    `flags`."""
    var init = InitIn(
        major=7,
        minor=45,
        max_readahead=65536,
        flags=flags.low(),
        flags2=flags.high(),
    )
    return InitConfig.tree().negotiate(init).terms.value()


def _terms() raises -> Negotiated:
    return _negotiated(
        InitFlags.ASYNC_READ.union(InitFlags.HAS_RESEND).union(
            InitFlags.INIT_EXT
        )
    )


def _same(a: Negotiated, b: Negotiated) raises:
    assert_equal(a.minor, b.minor)
    assert_true(a.offered == b.offered)
    assert_true(a.granted == b.granted)
    assert_true(a.missing == b.missing)
    assert_true(a.reply == b.reply)


struct _Wire(Movable):
    """A datagram socket pair standing in for one descriptor: the device and
    the kernel's end."""

    var device: OwnedFd
    var kernel: OwnedFd

    def __init__(out self) raises:
        var pair = unix_socketpair(SocketKind.DATAGRAM)
        self.device = OwnedFd(Int32(-1))
        self.kernel = OwnedFd(Int32(-1))
        swap(self.device, pair.first)
        swap(self.kernel, pair.second)

    def handed(self) raises -> FuseDevice:
        """Another descriptor of the device, as a server hands it on."""
        return FuseDevice.from_fd(_own(self.device.raw()))

    def next(self) raises -> List[UInt8]:
        var buf = List[UInt8](length=65536, fill=0)
        var n = recv_frame(self.kernel.raw(), Span(buf)).byte_count
        return List[UInt8](Span(buf)[0:n])

    def reaches(self, device: FuseDevice) raises:
        """`device` is a descriptor of this wire: a marker written on it is
        the kernel's next message."""
        var marker: List[UInt8] = [_MARKER]
        device.write_reply(Span(marker))
        var got = self.next()
        assert_equal(len(got), 1)
        assert_equal(got[0], _MARKER)


def _own(fd: Int32) raises -> OwnedFd:
    """A descriptor of the open file `fd` that the caller owns alone, passed
    over a socket pair (SCM_RIGHTS); `fd`'s owner stays alive until this
    returns."""
    var carrier = unix_socketpair(SocketKind.DATAGRAM)
    var one: List[UInt8] = [0]
    _ = send_frame(carrier.first.raw(), Span(one), fd)
    var buf = List[UInt8](length=1, fill=0)
    var got = recv_frame(carrier.second.raw(), Span(buf))
    _ = carrier^
    return got.descriptor.take()


def _handover(wires: Slab[_Wire], terms: Negotiated) raises -> Handover:
    var handover = Handover(terms, wires[0].handed())
    for i in range(1, len(wires)):
        handover.add(wires[i].handed())
    return handover^


def _wires(n: Int) raises -> Slab[_Wire]:
    var wires = Slab[_Wire](n)
    for _ in range(n):
        wires.append(_Wire())
    return wires^


def _is_resend(message: List[UInt8]) raises:
    """`message` is `FUSE_NOTIFY_RESEND`: a bare header, unique 0, the notify
    code where an errno goes."""
    assert_equal(len(message), OutHeader.SIZE)
    var header = OutHeader.decode(Span(message))
    assert_equal(header.len, UInt32(OutHeader.SIZE))
    assert_equal(header.error, _NOTIFY_RESEND)
    assert_equal(header.unique, 0)


def test_version_1_of_the_terms_is_tsfuses_bytes() raises:
    var want = _unhex(_V1)
    assert_equal(len(want), TERMS_V1_LEN)
    assert_equal(TERMS_V1_LEN, 112)
    assert_true(_encode_terms(_terms(), 3) == want)
    var decoded = _decode_terms(Span(want))
    _same(decoded[0], _terms())
    assert_equal(decoded[1], 3)
    var missing = InitConfig.tree().kind.required().difference(
        InitFlags.ASYNC_READ.union(InitFlags.HAS_RESEND)
    )
    assert_true(decoded[0].missing == missing)


def test_a_later_version_with_appended_fields_reads_as_its_version_1_prefix() raises:
    var bytes = _encode_terms(_terms(), 2)
    bytes[8] = 2
    for _ in range(40):
        bytes.append(0xEE)
    var decoded = _decode_terms(Span(bytes))
    _same(decoded[0], _terms())
    assert_equal(decoded[1], 2)


def _terms_refusal(bytes: List[UInt8]) -> String:
    try:
        _ = _decode_terms(Span(bytes))
    except e:
        if e.refusal == MountRefusal.TERMS:
            return e.message
        return String(e.refusal)
    return "read"


def test_terms_that_are_short_lack_the_magic_or_name_version_0_are_refused() raises:
    var bytes = _encode_terms(_terms(), 1)
    assert_equal(
        _terms_refusal(List[UInt8](Span(bytes)[0 : TERMS_V1_LEN - 1])),
        "the FUSE handover's terms are 111 bytes, shorter than the 112 of"
        " version 1",
    )
    var magic = bytes.copy()
    magic[0] = UInt8(ord("x"))
    assert_equal(
        _terms_refusal(magic),
        "the FUSE handover's terms do not start with its magic",
    )
    var zero = bytes.copy()
    zero[8] = 0
    assert_equal(
        _terms_refusal(zero),
        "the FUSE handover's terms name version 0; versions start at 1",
    )


def test_a_handover_as_descriptors_is_its_terms_then_every_device_in_order() raises:
    var wires = _wires(3)
    var handover = _handover(wires, _terms())
    assert_equal(handover.devices(), 3)
    var fds = handover^.into_fds()
    assert_equal(len(fds), 4)
    var back = Handover.from_fds(fds^)
    assert_equal(back.devices(), 3)
    _same(back.negotiated(), _terms())
    var devices = back^.resume()
    assert_equal(len(devices), 3)
    _is_resend(wires[0].next())
    for i in range(3):
        wires[i].reaches(devices[i][])


def test_a_first_descriptor_that_is_not_the_sealed_terms_is_not_read() raises:
    var wire = _Wire()
    # A request is queued on the device: a read of it would take it.
    var request = InHeader(len=UInt32(InHeader.SIZE), opcode=3, unique=5).encode()
    _ = send_frame(wire.kernel.raw(), Span(request))
    var fds = Slab[OwnedFd](2)
    fds.append(_own(wire.device.raw()))
    fds.append(_own(wire.device.raw()))
    var refused = String()
    try:
        _ = Handover.from_fds(fds^)
    except e:
        assert_true(e.refusal == MountRefusal.TERMS)
        refused = e.message
    assert_equal(
        refused,
        "the first descriptor of a FUSE handover is not its sealed terms memfd",
    )
    var buf = List[UInt8](length=8192, fill=0)
    assert_equal(
        FuseDevice.from_fd(_own(wire.device.raw())).read_frame(Span(buf)),
        InHeader.SIZE,
    )
    # A plain file is not the terms either.
    var dir = test_tmpdir() + "/handover"
    makedirs(dir, exist_ok=True)
    var path = dir + "/plain"
    with open(path, "w") as f:
        f.write(String("terms"))
    var plain = Slab[OwnedFd](2)
    plain.append(_own(FuseDevice.open(path).raw()))
    plain.append(_own(wire.device.raw()))
    var file = String()
    try:
        _ = Handover.from_fds(plain^)
    except e:
        file = e.message
    assert_equal(file, refused)
    # Kept open to here: a value is destroyed after its last use.
    _ = wire^


def _handover_refusal(var fds: Slab[OwnedFd]) -> String:
    try:
        _ = Handover.from_fds(fds^)
    except e:
        if e.refusal == MountRefusal.HANDOVER:
            return e.message
        return String(e.refusal)
    return "taken"


def test_terms_that_name_another_number_of_devices_are_refused() raises:
    var wires = _wires(2)
    var fds = _handover(wires, _terms()).into_fds()
    _ = fds.pop()
    assert_equal(
        _handover_refusal(fds^),
        "the FUSE handover's terms name 2 devices and 1 came with them",
    )
    var only_terms = _handover(_wires(1), _terms()).into_fds()
    _ = only_terms.pop()
    assert_equal(
        _handover_refusal(only_terms^),
        "a FUSE handover needs at least one device descriptor",
    )
    assert_equal(
        _handover_refusal(Slab[OwnedFd]()),
        "a FUSE handover needs at least one device descriptor",
    )


def test_a_handover_holds_at_most_max_devices() raises:
    var wire = _Wire()
    var handover = Handover(_terms(), wire.handed())
    for _ in range(1, MAX_DEVICES):
        handover.add(wire.handed())
    assert_equal(handover.devices(), MAX_DEVICES)
    var extra = wire.handed()
    var refused = String()
    try:
        handover.add(extra^)
    except e:
        assert_true(e.refusal == MountRefusal.HANDOVER)
        refused = e.message
    assert_equal(
        refused,
        "a FUSE handover holds at most 252 device descriptors, not 253",
    )
    assert_equal(handover.devices(), MAX_DEVICES)


def test_a_handover_passed_on_a_socket_is_taken_whole_and_the_sender_keeps_its_own() raises:
    var wires = _wires(2)
    var handover = _handover(wires, _terms())
    var socket = unix_socketpair(SocketKind.DATAGRAM)
    handover.send(socket.first.raw())
    var taken = Handover.receive(socket.second.raw())
    assert_equal(taken.devices(), 2)
    _same(taken.negotiated(), _terms())
    var devices = taken^.resume()
    _is_resend(wires[0].next())
    wires[0].reaches(devices[0][])
    wires[1].reaches(devices[1][])
    # The sender still holds every descriptor: it passes them on again.
    assert_equal(handover.devices(), 2)
    handover.send(socket.first.raw())
    var again = Handover.receive(socket.second.raw()).resume()
    _is_resend(wires[0].next())
    wires[1].reaches(again[1][])
    # Kept open to here: a value is destroyed after its last use.
    _ = socket^


def _receive_refusal(socket: Int32) -> String:
    try:
        _ = Handover.receive(socket)
    except e:
        return String(e.refusal) + ": " + e.message
    return "taken"


def test_a_socket_closed_first_or_a_message_that_is_not_a_handover_is_refused() raises:
    var stream = unix_socketpair(SocketKind.STREAM)
    var mine = OwnedFd(Int32(-1))
    swap(mine, stream.second)
    _ = stream^
    assert_equal(
        _receive_refusal(mine.raw()),
        "HANDOVER: the socket of a FUSE handover closed before one was passed",
    )
    var socket = unix_socketpair(SocketKind.DATAGRAM)
    var hello: List[UInt8] = [104, 101, 108, 108, 111]
    _ = send_frame(socket.first.raw(), Span(hello))
    assert_equal(
        _receive_refusal(socket.second.raw()),
        "HANDOVER: a message of 5 bytes on the socket of a FUSE handover is"
        " not one",
    )
    # A message with a descriptor that is not a handover: refused alike, and
    # the descriptor it carried is closed, not kept.
    var wire = _Wire()
    _ = send_frame(socket.first.raw(), Span(hello), wire.device.raw())
    assert_equal(
        _receive_refusal(socket.second.raw()),
        "HANDOVER: a message of 5 bytes on the socket of a FUSE handover is"
        " not one",
    )
    # Kept open to here: a value is destroyed after its last use.
    _ = mine^
    _ = socket^
    _ = wire^


def test_a_descriptor_that_is_not_a_socket_is_refused_socket_both_ways() raises:
    var dir = test_tmpdir() + "/handover"
    makedirs(dir, exist_ok=True)
    var path = dir + "/not-a-socket"
    with open(path, "w") as f:
        f.write(String("x"))
    var file = FuseDevice.open(path)
    var wires = _wires(1)
    var handover = _handover(wires, _terms())
    var sent = String()
    try:
        handover.send(file.raw())
    except e:
        assert_true(e.refusal == MountRefusal.SOCKET)
        sent = e.message
    assert_equal(
        sent,
        # ENOTSOCK is Linux's errno 88, which libc's table of errno names names.
        "passing a FUSE handover on its socket failed: ENOTSOCK (errno 88)",
    )
    assert_equal(
        _receive_refusal(file.raw()),
        "SOCKET: passing a FUSE handover on its socket failed: ENOTSOCK (errno 88)",
    )
    # Kept open to here: a value is destroyed after its last use.
    _ = file^


def test_the_next_server_answers_the_request_the_previous_server_read() raises:
    var wire = _Wire()
    var socket = unix_socketpair(SocketKind.DATAGRAM)
    # The previous server reads a LOOKUP and holds its descriptor; its
    # supervisor keeps a handover of it and passes it on.
    var previous = ArcPointer(wire.handed())
    var lookup = InHeader(len=UInt32(InHeader.SIZE), opcode=1, unique=42).encode()
    _ = send_frame(wire.kernel.raw(), Span(lookup))
    var buf = List[UInt8](length=8192, fill=0)
    var n = previous[].read_frame(Span(buf))
    var parked = Replier(parse_request(Span(buf)[0:n]).header.unique, previous)
    Handover(_terms(), wire.handed()).send(socket.first.raw())
    # It exits without answering: the request stays with the kernel.
    parked^.leave()
    _ = previous^

    var devices = Handover.receive(socket.second.raw()).resume()
    _is_resend(wire.next())
    # The kernel queues the request again, marked as resent.
    var again = InHeader(
        len=UInt32(InHeader.SIZE), opcode=1, unique=42 | UNIQUE_RESEND
    ).encode()
    _ = send_frame(wire.kernel.raw(), Span(again))
    n = devices[0][].read_frame(Span(buf))
    var request = parse_request(Span(buf)[0:n])
    assert_equal(request.header.unique, 42 | UNIQUE_RESEND)
    var payload: List[UInt8] = [1, 2, 3]
    Replier(request.header.unique, devices[0]).ok(Span(payload))
    var reply = wire.next()
    var header = OutHeader.decode(Span(reply))
    assert_equal(header.unique, 42 | UNIQUE_RESEND)
    assert_equal(header.len, UInt32(OutHeader.SIZE + 3))
    wire.reaches(devices[0][])
    # Kept open to here: a value is destroyed after its last use.
    _ = socket^


def test_a_kernel_without_resend_is_sent_nothing() raises:
    var wire = _Wire()
    var terms = _negotiated(InitFlags.ASYNC_READ.union(InitFlags.INIT_EXT))
    assert_true(not terms.granted.contains(InitFlags.HAS_RESEND))
    var devices = Handover(terms, wire.handed()).resume()
    wire.reaches(devices[0][])


def test_a_connection_on_io_uring_cannot_be_taken_over() raises:
    var wire = _Wire()
    var terms = _terms()
    terms.granted = terms.granted.union(InitFlags.OVER_IO_URING)
    var handover = Handover(terms, wire.handed())
    var refused = String()
    try:
        _ = handover^.resume()
    except e:
        assert_true(e.refusal == MountRefusal.HANDOVER)
        refused = e.message
    assert_equal(refused, "a FUSE connection served on io_uring cannot be taken over")
    wire.reaches(wire.handed())


def test_a_resend_the_first_device_refuses_is_refused_write() raises:
    # A descriptor that is no longer open: RESEND cannot be written.
    var handover = Handover(_terms(), FuseDevice.from_fd(OwnedFd(Int32(-1))))
    var refused = String()
    try:
        _ = handover^.resume()
    except e:
        assert_true(e.refusal == MountRefusal.WRITE)
        refused = e.message
    assert_equal(
        refused, "writing a FUSE reply of 16 bytes failed: EBADF (errno 9)"
    )


def test_a_device_that_cannot_be_duplicated_is_not_sent() raises:
    # `send` passes duplicates; a device descriptor that is not open has
    # none, and nothing reaches the socket.
    var handover = Handover(_terms(), FuseDevice.from_fd(OwnedFd(Int32(-1))))
    var refused = String()
    try:
        handover.send(-1)
    except e:
        assert_true(e.refusal == MountRefusal.HANDOVER)
        refused = e.message
    assert_equal(
        refused,
        "duplicating FUSE device descriptor -1 failed: EBADF (errno 9)",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
