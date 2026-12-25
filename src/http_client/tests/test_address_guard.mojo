# =============================================================================
# test_address_guard.mojo — address classes, and a refused class never
# reaches connect
# =============================================================================
#
# `classify_address` and `AddressGuard` (address_class.mojo) hold the
# registry rule of the jobscheduler OCI client: the class of an IPv4
# address, and a connector that refuses every class but public before it
# dials, exempting the private and loopback classes only for a host and
# port the operator named.
#
# The cases:
#   * each class, and the addresses on each side of each range's edge, in
#     the rule's order (metadata before shared and link-local);
#   * the word each class is named by in a refusal;
#   * an address that is not IPv4 is refused by name, not classified;
#   * a refused address raises, naming the host, the address and the class,
#     and the inner connector's `connect` is never called; a public one is
#     dialled through it;
#   * `allow_private` lets the private and shared classes through for that
#     host and port only, the host matched in any case; `allow_loopback`
#     the loopback class; neither
#     exempts metadata, link-local, unspecified or reserved;
#   * the host is forwarded to the inner connector, and the transport kind
#     and TLS answer are the inner connector's;
#   * on loopback, through `HttpClient` and the kernel TCP connector: a
#     request to 127.0.0.1 is refused and the listener there has no
#     connection waiting, so `connect(2)` never ran.
# =============================================================================

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.reactor.socket_setup import inet_loopback_be
from async_rt.runtime.runtime import PerCoreAsyncRuntime
from async_rt.runtime.tcp_stream import TcpListener
from http_client.address_class import (
    AddressClass,
    AddressGuard,
    classify_address,
)
from http_client.client import HttpClient, build_get_request
from http_client.header_map import HeaderMap
from http_client.url import Url
from http_core.transport.io_stream import TRANSPORT_KIND_KERNEL_TCP
from http_core.transport.kernel_tcp import KernelTcpConnector
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from net.dns import IpAddr


comptime _RT = PerCoreAsyncRuntime[NoopSink]


def _reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_linux():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)


def _text(a: Int, b: Int, c: Int, d: Int) -> String:
    """The address a.b.c.d as a refusal writes it."""
    return String(a) + "." + String(b) + "." + String(c) + "." + String(d)


def _ip(a: Int, b: Int, c: Int, d: Int) -> UInt32:
    """The address a.b.c.d in network byte order, as `net` stores it."""
    return UInt32(a) | (UInt32(b) << 8) | (UInt32(c) << 16) | (UInt32(d) << 24)


def _class_of(a: Int, b: Int, c: Int, d: Int) raises -> String:
    return classify_address(IpAddr(family=Int32(2), v4_be=_ip(a, b, c, d))).name()


def _refusal(
    mut guard: AddressGuard[ScriptedConnector],
    mut reactor: Reactor[NoopSink],
    ip_be: UInt32,
    port: UInt16,
) raises -> String:
    """The message `guard.connect` raised, or "" when it dialled."""
    guard.inner().arm(ScriptedStream())
    try:
        var stream = guard.connect[_RT](reactor, ip_be, port)
        _ = stream^
    except e:
        return String(e)
    return String("")


def test_metadata_addresses_come_first() raises:
    assert_equal(_class_of(169, 254, 169, 254), "cloud-metadata")
    assert_equal(_class_of(168, 63, 129, 16), "cloud-metadata")
    assert_equal(_class_of(100, 100, 100, 200), "cloud-metadata")
    # Their neighbours are judged by the ranges they sit in.
    assert_equal(_class_of(169, 254, 169, 253), "link-local")
    assert_equal(_class_of(169, 254, 170, 254), "link-local")
    assert_equal(_class_of(169, 255, 169, 254), "public")
    assert_equal(_class_of(168, 63, 129, 17), "public")
    assert_equal(_class_of(168, 63, 130, 16), "public")
    assert_equal(_class_of(168, 64, 129, 16), "public")
    assert_equal(_class_of(100, 100, 100, 201), "shared-range")
    assert_equal(_class_of(100, 100, 101, 200), "shared-range")
    assert_equal(_class_of(100, 101, 100, 200), "shared-range")


def test_loopback_and_link_local() raises:
    assert_equal(_class_of(127, 0, 0, 1), "loopback")
    assert_equal(_class_of(127, 255, 255, 255), "loopback")
    assert_equal(_class_of(126, 255, 255, 255), "public")
    assert_equal(_class_of(169, 254, 0, 1), "link-local")
    assert_equal(_class_of(169, 253, 0, 1), "public")


def test_private_ranges_and_their_edges() raises:
    assert_equal(_class_of(10, 0, 0, 1), "private")
    assert_equal(_class_of(10, 255, 255, 255), "private")
    assert_equal(_class_of(172, 16, 0, 0), "private")
    assert_equal(_class_of(172, 31, 255, 255), "private")
    assert_equal(_class_of(172, 15, 255, 255), "public")
    assert_equal(_class_of(172, 32, 0, 0), "public")
    assert_equal(_class_of(192, 168, 0, 1), "private")
    assert_equal(_class_of(192, 169, 0, 1), "public")
    assert_equal(_class_of(11, 0, 0, 1), "public")


def test_shared_range_and_its_edges() raises:
    assert_equal(_class_of(100, 64, 0, 0), "shared-range")
    assert_equal(_class_of(100, 127, 255, 255), "shared-range")
    assert_equal(_class_of(100, 63, 255, 255), "public")
    assert_equal(_class_of(100, 128, 0, 0), "public")


def test_reserved_blocks_and_unspecified() raises:
    assert_equal(_class_of(198, 18, 0, 0), "multicast or reserved")
    assert_equal(_class_of(198, 19, 255, 255), "multicast or reserved")
    assert_equal(_class_of(198, 17, 255, 255), "public")
    assert_equal(_class_of(198, 20, 0, 0), "public")
    assert_equal(_class_of(192, 0, 0, 8), "multicast or reserved")
    assert_equal(_class_of(192, 0, 1, 1), "public")
    assert_equal(_class_of(192, 1, 0, 0), "public")
    assert_equal(_class_of(0, 0, 0, 0), "unspecified")
    assert_equal(_class_of(0, 1, 2, 3), "unspecified")
    assert_equal(_class_of(224, 0, 0, 1), "multicast or reserved")
    assert_equal(_class_of(240, 0, 0, 1), "multicast or reserved")
    assert_equal(_class_of(255, 255, 255, 255), "multicast or reserved")
    assert_equal(_class_of(223, 255, 255, 255), "public")
    assert_equal(_class_of(8, 8, 8, 8), "public")


def test_each_class_has_its_word() raises:
    assert_equal(AddressClass.PUBLIC.name(), "public")
    assert_equal(AddressClass.LOOPBACK.name(), "loopback")
    assert_equal(AddressClass.LINK_LOCAL.name(), "link-local")
    assert_equal(AddressClass.METADATA.name(), "cloud-metadata")
    assert_equal(AddressClass.PRIVATE.name(), "private")
    assert_equal(AddressClass.SHARED.name(), "shared-range")
    assert_equal(AddressClass.UNSPECIFIED.name(), "unspecified")
    assert_equal(AddressClass.RESERVED.name(), "multicast or reserved")
    assert_true(AddressClass.PRIVATE == AddressClass.PRIVATE)
    assert_true(AddressClass.PRIVATE != AddressClass.SHARED)


def test_an_address_that_is_not_ipv4_is_refused() raises:
    var message = String()
    try:
        _ = classify_address(IpAddr(family=Int32(10), v4_be=UInt32(0)))
    except e:
        message = String(e)
    assert_equal(
        message,
        "classify_address: only IPv4 is classified; the address has family 10",
    )


def test_a_refused_address_never_reaches_the_inner_connect() raises:
    var reactor = _reactor()
    var guard = AddressGuard[ScriptedConnector](ScriptedConnector())
    guard.set_dial_host("registry.example")
    assert_equal(
        _refusal(guard, reactor, _ip(10, 0, 0, 5), 443),
        "AddressGuard: registry.example resolves to " + _text(10, 0, 0, 5)
        + ", a private address",
    )
    assert_equal(
        _refusal(guard, reactor, _ip(169, 254, 169, 254), 443),
        "AddressGuard: registry.example resolves to 169.254.169.254, a"
        " cloud-metadata address",
    )
    assert_equal(guard.inner().connect_call_count(), 0)
    assert_equal(_refusal(guard, reactor, _ip(8, 8, 4, 4), 443), "")
    assert_equal(guard.inner().connect_call_count(), 1)


def test_allow_private_exempts_one_host_and_port() raises:
    var reactor = _reactor()
    var guard = AddressGuard[ScriptedConnector](ScriptedConnector())
    guard.allow_private("Registry.Internal", 5000)
    guard.set_dial_host("registry.internal")
    assert_equal(_refusal(guard, reactor, _ip(10, 1, 2, 3), 5000), "")
    assert_equal(_refusal(guard, reactor, _ip(100, 64, 0, 9), 5000), "")
    guard.set_dial_host("REGISTRY.internal")
    assert_equal(_refusal(guard, reactor, _ip(10, 1, 2, 3), 5000), "")
    guard.set_dial_host("registry.internal")
    assert_equal(
        _refusal(guard, reactor, _ip(10, 1, 2, 3), 5001),
        "AddressGuard: registry.internal resolves to " + _text(10, 1, 2, 3)
        + ", a private address",
    )
    assert_equal(
        _refusal(guard, reactor, _ip(127, 0, 0, 1), 5000),
        "AddressGuard: registry.internal resolves to 127.0.0.1, a loopback"
        " address",
    )
    guard.set_dial_host("other.internal")
    assert_equal(
        _refusal(guard, reactor, _ip(100, 64, 0, 9), 5000),
        "AddressGuard: other.internal resolves to " + _text(100, 64, 0, 9)
        + ", a shared-range address",
    )
    assert_equal(guard.inner().connect_call_count(), 3)


def test_allow_loopback_exempts_loopback_and_nothing_else_is_ever_exempt() raises:
    var reactor = _reactor()
    var guard = AddressGuard[ScriptedConnector](ScriptedConnector())
    guard.allow_loopback("registry.local", 5000)
    guard.allow_private("registry.local", 5000)
    guard.set_dial_host("registry.local")
    assert_equal(_refusal(guard, reactor, _ip(127, 0, 0, 1), 5000), "")
    assert_equal(
        _refusal(guard, reactor, _ip(169, 254, 169, 254), 5000),
        "AddressGuard: registry.local resolves to 169.254.169.254, a"
        " cloud-metadata address",
    )
    assert_equal(
        _refusal(guard, reactor, _ip(169, 254, 1, 1), 5000),
        "AddressGuard: registry.local resolves to " + _text(169, 254, 1, 1)
        + ", a link-local address",
    )
    assert_equal(
        _refusal(guard, reactor, _ip(0, 0, 0, 0), 5000),
        "AddressGuard: registry.local resolves to 0.0.0.0, a unspecified"
        " address",
    )
    assert_equal(
        _refusal(guard, reactor, _ip(239, 1, 1, 1), 5000),
        "AddressGuard: registry.local resolves to 239.1.1.1, a multicast or"
        " reserved address",
    )
    assert_equal(guard.inner().connect_call_count(), 1)


def test_the_host_is_forwarded_and_the_answers_are_the_inner_connectors() raises:
    var guard = AddressGuard[ScriptedConnector](ScriptedConnector())
    guard.set_dial_host("registry.example")
    assert_equal(guard.inner().dial_hosts_len(), 1)
    assert_equal(guard.inner().dial_host_at(0), "registry.example")
    assert_equal(guard.transport_kind(), TRANSPORT_KIND_KERNEL_TCP)
    assert_false(guard.is_tls())


def test_on_loopback_a_refused_request_never_connects() raises:
    var listener = TcpListener.bind(inet_loopback_be(), UInt16(0), Int32(8))
    var port = listener.local_port()
    var reactor = _reactor()
    var client = HttpClient[AddressGuard[KernelTcpConnector]].with_defaults(
        AddressGuard[KernelTcpConnector](KernelTcpConnector.new())
    )
    var url = Url.parse("http://127.0.0.1:" + String(port) + "/v2/")
    var req = build_get_request(url^, HeaderMap())
    var message = String()
    try:
        var resp = client.send_buffered[_RT](req^, reactor)
        _ = resp^
    except e:
        message = String(e)
    assert_true(
        message.find(
            "AddressGuard: 127.0.0.1 resolves to 127.0.0.1, a loopback address"
        )
        >= 0,
        message,
    )
    # A connect(2) to a listening loopback socket completes into its accept
    # queue at once; an empty queue means no connect was made.
    assert_true(listener.try_accept().is_would_block())
    _ = listener^


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
