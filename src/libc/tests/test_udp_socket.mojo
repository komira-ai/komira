# =============================================================================
# test_udp_socket.mojo
# =============================================================================
#
# `libc.udp_socket`: IPv4 UDP sockets on loopback, the shape the DHCP and TFTP
# servers bind them in. Every socket is bound to 127.0.0.1 and sends to
# 127.0.0.1 or to its broadcast address 127.255.255.255, which never leaves
# the loopback interface. No case binds a fixed port: a port the test names
# is one the kernel chose for an earlier socket of the same case.
#
# The cases:
#   * a datagram goes from one socket to the other, and the receive names its
#     sender; the reply goes back the same way;
#   * an empty datagram is one datagram of no bytes;
#   * a datagram longer than the buffer fills the buffer and the rest of it
#     is dropped: the next receive takes the next datagram;
#   * a socket bound to port 0 takes a port the kernel chooses and shares it
#     with no other socket (EADDRINUSE for a second bind);
#   * two sockets bound to the same named port both bind (SO_REUSEADDR):
#     the port a host's own DHCP client holds is shared, not refused;
#   * without `broadcast` a send to the broadcast address is refused
#     (EACCES); with it the send goes out;
#   * an interface name that cannot name an interface (empty, longer than
#     15 bytes, holding a NUL byte) is refused before any call (EINVAL); on
#     macOS, which has no SO_BINDTODEVICE, every interface is refused
#     (ENOSYS). Binding to a real interface touches the host's interfaces:
#     that case is `//src/libc:libc_udp_interface_integration`'s;
#   * a descriptor that is not open answers EBADF for each call;
#   * an address and an endpoint write as `a.b.c.d` and `a.b.c.d:port`.
#
# The sockets libc makes are blocking (async_rt's `UdpSocket` makes them
# non-blocking): each receive here follows a send that is already queued.
#
# Mojo ends a value's life at its last use, and `owner.raw()` returns a plain
# number, so each case ends the life of the sockets whose numbers it passed
# with `_ = owner^` after the call.
# =============================================================================

from std.ffi import ErrNo
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.owned_fd import OwnedFd
from libc.sys_error import Errno, SysError
from libc.udp_socket import (
    Ipv4Address,
    ReceivedDatagram,
    UdpEndpoint,
    udp_bind,
    udp_local,
    udp_recv_from,
    udp_send_to,
)


# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------


def _bytes(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    for b in text.as_bytes():
        out.append(b)
    return out^


def _text(buf: List[UInt8], count: Int) -> String:
    var out = String()
    for i in range(count):
        out += chr(Int(buf[i]))
    return out^


def _errno_text(name: String, code: ErrNo) -> String:
    """`<NAME> (errno <n>)`, as a `SysError` writes its errno."""
    return name + " (errno " + String(Int(code.value)) + ")"


def _loopback(port: UInt16) -> UdpEndpoint:
    return UdpEndpoint(Ipv4Address.LOOPBACK, port)


def _no_error() -> SysError:
    return SysError("no error", Int32(0))


def _bind_error(
    at: UdpEndpoint, broadcast: Bool = False, interface: Optional[String] = None
) -> SysError:
    try:
        var fd = udp_bind(at, broadcast, interface)
        _ = fd^
    except e:
        return e.copy()
    return _no_error()


def _send_error(fd: Int32, data: Span[UInt8, _], to: UdpEndpoint) -> SysError:
    try:
        _ = udp_send_to(fd, data, to)
    except e:
        return e.copy()
    return _no_error()


# -----------------------------------------------------------------------------
# Cases
# -----------------------------------------------------------------------------


def test_a_datagram_round_trips_on_loopback() raises:
    """A datagram sent from one socket reaches the other whole, and the
    receive names the sender's address and port; the reply sent to that
    sender comes back."""
    var a = udp_bind(_loopback(0))
    var b = udp_bind(_loopback(0))
    var at_a = udp_local(a.raw())
    var at_b = udp_local(b.raw())
    assert_true(at_a.address == Ipv4Address.LOOPBACK)
    assert_true(at_a.port != 0)
    assert_true(at_b.port != 0)
    assert_true(at_a.port != at_b.port)

    var ping = _bytes("ping")
    assert_equal(udp_send_to(a.raw(), Span(ping), at_b), 4)
    var buf = List[UInt8](length=16, fill=0)
    var got = udp_recv_from(b.raw(), Span(buf))
    assert_equal(got.byte_count, 4)
    assert_equal(_text(buf, 4), "ping")
    assert_true(got.sender == at_a)

    var pong = _bytes("pong!")
    assert_equal(udp_send_to(b.raw(), Span(pong), got.sender), 5)
    var back = udp_recv_from(a.raw(), Span(buf))
    assert_equal(back.byte_count, 5)
    assert_equal(_text(buf, 5), "pong!")
    assert_true(back.sender == at_b)
    _ = a^
    _ = b^


def test_an_empty_datagram_is_one_datagram_of_no_bytes() raises:
    """A send of no bytes is a datagram: the receive takes it with a count
    of 0, and the datagram after it is received on its own."""
    var a = udp_bind(_loopback(0))
    var b = udp_bind(_loopback(0))
    var to = udp_local(b.raw())
    var nothing = List[UInt8]()
    var one = _bytes("1")
    assert_equal(udp_send_to(a.raw(), Span(nothing), to), 0)
    assert_equal(udp_send_to(a.raw(), Span(one), to), 1)
    var buf = List[UInt8](length=8, fill=0)
    assert_equal(udp_recv_from(b.raw(), Span(buf)).byte_count, 0)
    var second = udp_recv_from(b.raw(), Span(buf))
    assert_equal(second.byte_count, 1)
    assert_equal(_text(buf, 1), "1")
    _ = a^
    _ = b^


def test_a_datagram_longer_than_the_buffer_is_cut_to_it() raises:
    """A receive into a buffer shorter than the datagram fills the buffer
    with the datagram's first bytes and drops the rest: the next receive
    takes the next datagram, not the rest of the first."""
    var a = udp_bind(_loopback(0))
    var b = udp_bind(_loopback(0))
    var to = udp_local(b.raw())
    var long = _bytes("abcdefgh")
    var next = _bytes("next")
    _ = udp_send_to(a.raw(), Span(long), to)
    _ = udp_send_to(a.raw(), Span(next), to)
    var small = List[UInt8](length=3, fill=0)
    assert_equal(udp_recv_from(b.raw(), Span(small)).byte_count, 3)
    assert_equal(_text(small, 3), "abc")
    var buf = List[UInt8](length=16, fill=0)
    assert_equal(udp_recv_from(b.raw(), Span(buf)).byte_count, 4)
    assert_equal(_text(buf, 4), "next")
    _ = a^
    _ = b^


def test_port_zero_takes_a_port_no_other_socket_shares() raises:
    """A socket bound to port 0 gets a port the kernel chooses, without
    SO_REUSEADDR: a second socket bound to that port by number is refused
    with EADDRINUSE, named with the address it asked for."""
    var first = udp_bind(_loopback(0))
    var port = udp_local(first.raw()).port
    var e = _bind_error(_loopback(port))
    assert_true(e.code == Int32(ErrNo.EADDRINUSE.value))
    assert_equal(
        String(e),
        "udp_bind(127.0.0.1:"
        + String(Int(port))
        + "): "
        + _errno_text("EADDRINUSE", ErrNo.EADDRINUSE),
    )
    _ = first^


def test_a_named_port_is_shared() raises:
    """Two sockets bound to the same port by number both bind: a named port
    gets SO_REUSEADDR, so a host's own DHCP client on that port does not stop
    the server. The port is one the kernel chose for a socket this case
    closed first. Linux's; a BSD kernel shares a unicast UDP port only with
    SO_REUSEPORT."""
    var probe = udp_bind(_loopback(0))
    var port = udp_local(probe.raw()).port
    _ = probe^
    var one = udp_bind(_loopback(port))
    var two = udp_bind(_loopback(port))
    assert_equal(Int(udp_local(one.raw()).port), Int(port))
    assert_equal(Int(udp_local(two.raw()).port), Int(port))
    _ = one^
    _ = two^


def test_a_broadcast_send_needs_broadcast() raises:
    """A send to the loopback broadcast address 127.255.255.255 from a socket
    bound without `broadcast` is refused with EACCES, naming the socket and
    the destination; from a socket bound with it, the same send goes out
    whole. Linux's local route table holds that broadcast address for the
    loopback interface."""
    var plain = udp_bind(_loopback(0))
    var caster = udp_bind(_loopback(0), broadcast=True)
    var to = UdpEndpoint(Ipv4Address(127, 255, 255, 255), 9)
    var data = _bytes("offer")
    var e = _send_error(plain.raw(), Span(data), to)
    assert_true(e.errno == Errno.EACCES)
    assert_equal(
        String(e),
        "udp_send_to(fd "
        + String(Int(plain.raw()))
        + ", 127.255.255.255:9): "
        + _errno_text("EACCES", ErrNo.EACCES),
    )
    assert_equal(udp_send_to(caster.raw(), Span(data), to), 5)
    _ = plain^
    _ = caster^


def test_an_interface_name_that_names_no_interface_is_refused() raises:
    """An empty interface name, one longer than 15 bytes (the kernel would
    cut it to 15 and could bind another interface) and one holding a NUL
    byte are each refused with EINVAL before any socket is made."""
    var empty = _bind_error(_loopback(0), interface=String(""))
    assert_true(empty.errno == Errno.EINVAL)
    assert_equal(
        String(empty),
        "udp_bind(127.0.0.1:0, interface ''): the interface name is empty: "
        + _errno_text("EINVAL", ErrNo.EINVAL),
    )
    var long = _bind_error(_loopback(0), interface=String("sixteen-bytes-xx"))
    assert_true(long.errno == Errno.EINVAL)
    assert_equal(
        String(long),
        "udp_bind(127.0.0.1:0, interface 'sixteen-bytes-xx'): the interface"
        " name is longer than 15 bytes: "
        + _errno_text("EINVAL", ErrNo.EINVAL),
    )
    var nul = _bind_error(
        _loopback(0), broadcast=True, interface="lo" + chr(0) + "x"
    )
    assert_true(nul.errno == Errno.EINVAL)
    assert_equal(
        String(nul),
        "udp_bind: the interface name holds a NUL byte: "
        + _errno_text("EINVAL", ErrNo.EINVAL),
    )


def test_an_interface_is_refused_on_macos() raises:
    """macOS has no SO_BINDTODEVICE: a socket bound to an interface is
    refused with ENOSYS, naming the call."""
    var e = _bind_error(_loopback(0), interface=String("lo0"))
    assert_true(e.errno == Errno.ENOSYS)
    assert_equal(
        String(e),
        "udp_bind(127.0.0.1:0, interface 'lo0'): "
        + _errno_text("ENOSYS", ErrNo.ENOSYS),
    )


def test_a_descriptor_that_is_not_open_answers_ebadf() raises:
    """`udp_local`, `udp_send_to` and `udp_recv_from` on a descriptor that is
    not open each raise EBADF, naming the call and the descriptor."""
    var local_error = _no_error()
    try:
        _ = udp_local(Int32(-1))
    except e:
        local_error = e.copy()
    assert_true(local_error.errno == Errno.EBADF)
    assert_equal(
        String(local_error),
        "udp_local(fd -1): " + _errno_text("EBADF", ErrNo.EBADF),
    )

    var data = _bytes("x")
    var send_error = _send_error(Int32(-1), Span(data), _loopback(9))
    assert_true(send_error.errno == Errno.EBADF)
    assert_equal(
        String(send_error),
        "udp_send_to(fd -1, 127.0.0.1:9): " + _errno_text("EBADF", ErrNo.EBADF),
    )

    var recv_error = _no_error()
    var buf = List[UInt8](length=4, fill=0)
    try:
        _ = udp_recv_from(Int32(-1), Span(buf))
    except e:
        recv_error = e.copy()
    assert_true(recv_error.errno == Errno.EBADF)
    assert_equal(
        String(recv_error),
        "udp_recv_from(fd -1): " + _errno_text("EBADF", ErrNo.EBADF),
    )


def test_an_address_writes_as_its_four_octets() raises:
    """An address writes as `a.b.c.d` and an endpoint as `a.b.c.d:port`;
    the named addresses are 0.0.0.0, 127.0.0.1 and 255.255.255.255, and two
    endpoints are equal only with the same address and port."""
    assert_equal(String(Ipv4Address(203, 0, 113, 254)), "203.0.113.254")
    assert_equal(String(Ipv4Address.ANY), "0.0.0.0")
    assert_equal(String(Ipv4Address.LOOPBACK), "127.0.0.1")
    assert_equal(String(Ipv4Address.BROADCAST), "255.255.255.255")
    assert_equal(String(UdpEndpoint(Ipv4Address(192, 0, 2, 1), 67)), "192.0.2.1:67")
    var here = UdpEndpoint(Ipv4Address(192, 0, 2, 1), 67)
    assert_true(here == UdpEndpoint(Ipv4Address(192, 0, 2, 1), 67))
    assert_false(here == UdpEndpoint(Ipv4Address(192, 0, 2, 1), 68))
    assert_false(here == UdpEndpoint(Ipv4Address(192, 0, 2, 2), 67))
    assert_false(Ipv4Address(1, 2, 3, 4) == Ipv4Address(4, 3, 2, 1))


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_datagram_round_trips_on_loopback]()
    suite.test[test_an_empty_datagram_is_one_datagram_of_no_bytes]()
    suite.test[test_a_datagram_longer_than_the_buffer_is_cut_to_it]()
    suite.test[test_port_zero_takes_a_port_no_other_socket_shares]()
    suite.test[test_an_interface_name_that_names_no_interface_is_refused]()
    suite.test[test_a_descriptor_that_is_not_open_answers_ebadf]()
    suite.test[test_an_address_writes_as_its_four_octets]()
    comptime if CompilationTarget.is_linux():
        suite.test[test_a_named_port_is_shared]()
        suite.test[test_a_broadcast_send_needs_broadcast]()
        suite.test[test_an_interface_is_refused_on_macos]()
        print(
            "SKIP test_an_interface_is_refused_on_macos: Linux binds a socket"
            " to an interface (SO_BINDTODEVICE); that case is"
            " libc_udp_interface_integration's"
        )
        suite.skip[test_an_interface_is_refused_on_macos]()
    else:
        suite.test[test_a_named_port_is_shared]()
        print(
            "SKIP test_a_named_port_is_shared: a BSD kernel shares a unicast"
            " UDP port only with SO_REUSEPORT"
        )
        suite.skip[test_a_named_port_is_shared]()
        suite.test[test_a_broadcast_send_needs_broadcast]()
        print(
            "SKIP test_a_broadcast_send_needs_broadcast: macOS's loopback"
            " interface has no broadcast address"
        )
        suite.skip[test_a_broadcast_send_needs_broadcast]()
        suite.test[test_an_interface_is_refused_on_macos]()
    suite^.run()
