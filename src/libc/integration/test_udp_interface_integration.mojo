# =============================================================================
# test_udp_interface_integration.mojo: a UDP socket bound to an interface
# =============================================================================
#
# `udp_bind` with an interface (SO_BINDTODEVICE) against the interfaces of the
# host the test runs on, which a unit test may not touch. The interface used
# is the loopback interface `lo`, which every Linux network namespace has, so
# nothing leaves the host and nothing listens on another interface: a socket
# bound to 0.0.0.0 on `lo` takes only what arrives on `lo`.
#
# - A socket bound to `lo` with `broadcast`, at 0.0.0.0 and a port the kernel
#   chooses (the DHCP server's shape), receives a datagram another socket
#   broadcasts to 127.255.255.255 on that port, and the receive names the
#   sender.
# - A socket bound to an interface that does not exist is refused with
#   ENODEV, naming the call and the interface.
#
# Linux kernels before 5.7 let only a process holding CAP_NET_RAW bind a
# socket to an interface: there both cases are skipped with the reason
# printed, never passed in silence. macOS has no SO_BINDTODEVICE (the unit
# test `test_an_interface_is_refused_on_macos` holds its refusal): there both
# cases are skipped, saying so.
#
# A named integration target (//src/libc:libc_udp_interface_integration), run
# by `buck2 test` on a farm worker; not one of the library's welded tests.
# =============================================================================

from std.ffi import ErrNo
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from libc.sys_error import Errno, SysError
from libc.udp_socket import (
    Ipv4Address,
    UdpEndpoint,
    udp_bind,
    udp_local,
    udp_recv_from,
    udp_send_to,
)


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


def _no_error() -> SysError:
    return SysError("no error", Int32(0))


def _bind_error(at: UdpEndpoint, interface: String) -> SysError:
    try:
        var fd = udp_bind(at, broadcast=True, interface=interface)
        _ = fd^
    except e:
        return e.copy()
    return _no_error()


def test_a_socket_bound_to_lo_receives_a_broadcast_on_it() raises:
    """A socket bound to 0.0.0.0 on `lo` with `broadcast` receives the
    datagram a client socket broadcasts to 127.255.255.255 on its port, whole,
    and the receive names the client's address and port."""
    var server = udp_bind(
        UdpEndpoint(Ipv4Address.ANY, 0), broadcast=True, interface=String("lo")
    )
    var port = udp_local(server.raw()).port
    assert_true(port != 0)
    var client = udp_bind(UdpEndpoint(Ipv4Address.LOOPBACK, 0), broadcast=True)
    var discover = _bytes("DISCOVER")
    assert_equal(
        udp_send_to(
            client.raw(),
            Span(discover),
            UdpEndpoint(Ipv4Address(127, 255, 255, 255), port),
        ),
        8,
    )
    var buf = List[UInt8](length=64, fill=0)
    var got = udp_recv_from(server.raw(), Span(buf))
    assert_equal(got.byte_count, 8)
    assert_equal(_text(buf, 8), "DISCOVER")
    assert_true(got.sender == udp_local(client.raw()))
    _ = server^
    _ = client^


def test_a_missing_interface_is_refused_with_enodev() raises:
    """A socket bound to an interface no host has is refused with ENODEV,
    naming the address, the broadcast flag and the interface. A name of
    exactly 15 bytes, the longest an interface has, reaches the kernel (and
    is refused there with ENODEV), not the refusal of a name too long."""
    var e = _bind_error(UdpEndpoint(Ipv4Address.ANY, 0), "komira-none0")
    assert_true(e.errno == Errno.OTHER)
    assert_true(e.code == Int32(ErrNo.ENODEV.value))
    assert_equal(
        String(e),
        "udp_bind(0.0.0.0:0, broadcast, interface 'komira-none0'): ENODEV"
        " (errno "
        + String(Int(ErrNo.ENODEV.value))
        + ")",
    )
    var fifteen = _bind_error(UdpEndpoint(Ipv4Address.ANY, 0), "komira-none-15b")
    assert_true(fifteen.code == Int32(ErrNo.ENODEV.value), String(fifteen))


def _lo_needs_cap_net_raw() -> Bool:
    """True when this kernel refuses to bind a socket to `lo` with EPERM:
    before Linux 5.7 that needs CAP_NET_RAW."""
    var e = _bind_error(UdpEndpoint(Ipv4Address.LOOPBACK, 0), "lo")
    return e.code == Int32(ErrNo.EPERM.value)


def main() raises:
    var suite = TestSuite()
    comptime if CompilationTarget.is_linux():
        if _lo_needs_cap_net_raw():
            print(
                "SKIP test_a_socket_bound_to_lo_receives_a_broadcast_on_it:"
                " this kernel lets only a process holding CAP_NET_RAW bind a"
                " socket to an interface (EPERM), and this one does not"
            )
            suite.test[test_a_socket_bound_to_lo_receives_a_broadcast_on_it]()
            suite.skip[test_a_socket_bound_to_lo_receives_a_broadcast_on_it]()
            print(
                "SKIP test_a_missing_interface_is_refused_with_enodev: this"
                " kernel checks CAP_NET_RAW before it looks the interface up,"
                " so it answers EPERM, not ENODEV"
            )
            suite.test[test_a_missing_interface_is_refused_with_enodev]()
            suite.skip[test_a_missing_interface_is_refused_with_enodev]()
        else:
            suite.test[test_a_socket_bound_to_lo_receives_a_broadcast_on_it]()
            suite.test[test_a_missing_interface_is_refused_with_enodev]()
    else:
        print(
            "SKIP test_a_socket_bound_to_lo_receives_a_broadcast_on_it,"
            " test_a_missing_interface_is_refused_with_enodev: macOS has no"
            " SO_BINDTODEVICE"
        )
        suite.test[test_a_socket_bound_to_lo_receives_a_broadcast_on_it]()
        suite.skip[test_a_socket_bound_to_lo_receives_a_broadcast_on_it]()
        suite.test[test_a_missing_interface_is_refused_with_enodev]()
        suite.skip[test_a_missing_interface_is_refused_with_enodev]()
    suite^.run()
