# =============================================================================
# src/http_client/address_class.mojo — address classes, and a connector that
# refuses a class before it connects
# =============================================================================
#
# A client that dials hosts it was handed (a registry named in a pin, a
# redirect target, a token endpoint) must not be steered to an address
# inside the machine or its network: loopback, a cloud's metadata service,
# a private range. The hostname check cannot catch that, because the name
# is the attacker's and resolves wherever they like. The address the dial
# is about to use is the only thing to judge, and it is judged at the last
# moment, after the lookup and before `connect(2)`.
#
#   * `AddressClass` names why an address is not public, or `PUBLIC`.
#   * `classify_address` gives the class of an IPv4 address.
#   * `AddressGuard[C]` wraps a connector: its `connect` classifies the
#     address it was given and raises, without calling the inner connector,
#     when the class is refused for the host being dialled. Every class but
#     `PUBLIC` is refused; `allow_private` and `allow_loopback` exempt one
#     host and port from the private (private and shared) or the loopback
#     class. The other classes (metadata, link-local, unspecified, multicast
#     or reserved) are never exempt.
#
# The classes and their order are the registry rule of the jobscheduler OCI
# client. Only IPv4 is classified: the client dials IPv4 only (`ip_addr.IpAddr`
# carries an IPv4 address and nothing else), so there is no IPv6 address to
# judge.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from http_core.transport.io_stream import Connector
from ip_addr import IpAddr


struct AddressClass(Equatable, ImplicitlyCopyable, Movable):
    """Why an IPv4 address is not one a client may reach, or `PUBLIC`.

    `METADATA` is the addresses clouds serve instance metadata and
    credentials on (`169.254.169.254`, `168.63.129.16`, and the octets
    100, 100, 100, 200 in the shared range); `LOOPBACK` is `127/8`;
    `LINK_LOCAL` is `169.254/16` but the metadata address; `PRIVATE` is the
    RFC 1918 ranges; `SHARED` is `100.64/10`; `UNSPECIFIED` is `0/8`;
    `RESERVED` is
    `198.18.0.0/15`, `192.0.0.0/24` and everything from `224.0.0.0` up
    (multicast, reserved, broadcast)."""

    var _value: UInt8

    comptime PUBLIC = AddressClass(UInt8(0))
    comptime LOOPBACK = AddressClass(UInt8(1))
    comptime LINK_LOCAL = AddressClass(UInt8(2))
    comptime METADATA = AddressClass(UInt8(3))
    comptime PRIVATE = AddressClass(UInt8(4))
    comptime SHARED = AddressClass(UInt8(5))
    comptime UNSPECIFIED = AddressClass(UInt8(6))
    comptime RESERVED = AddressClass(UInt8(7))

    def __init__(out self, value: UInt8):
        self._value = value

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def __ne__(self, other: Self) -> Bool:
        return self._value != other._value

    def name(self) -> String:
        """The word a refusal uses for the class: `public`, `loopback`,
        `link-local`, `cloud-metadata`, `private`, `shared-range`,
        `unspecified` or `multicast or reserved`."""
        var names: List[String] = [
            "public",
            "loopback",
            "link-local",
            "cloud-metadata",
            "private",
            "shared-range",
            "unspecified",
            "multicast or reserved",
        ]
        return names[Int(self._value)]


def _octet(ip_be: UInt32, index: Int) -> Int:
    """Octet `index` (0 is the first one written) of an address in network
    byte order as `ip_addr` stores it: the first octet is the low byte."""
    return Int((ip_be >> UInt32(8 * index)) & UInt32(0xFF))


def _classify_v4_be(ip_be: UInt32) -> AddressClass:
    """The class of the IPv4 address `ip_be` (network byte order), judged in
    the registry rule's order: metadata first (Alibaba's address sits in the
    shared range), then loopback, link-local, private, shared, the reserved
    blocks inside the low half, unspecified, and the top of the space."""
    var a = _octet(ip_be, 0)
    var b = _octet(ip_be, 1)
    var c = _octet(ip_be, 2)
    var d = _octet(ip_be, 3)
    if (
        (a == 168 and b == 63 and c == 129 and d == 16)
        or (a == 169 and b == 254 and c == 169 and d == 254)
        or (a == 100 and b == 100 and c == 100 and d == 200)
    ):
        return AddressClass.METADATA
    if a == 127:
        return AddressClass.LOOPBACK
    if a == 169 and b == 254:
        return AddressClass.LINK_LOCAL
    if a == 10 or (a == 172 and b >= 16 and b <= 31) or (a == 192 and b == 168):
        return AddressClass.PRIVATE
    if a == 100 and b >= 64 and b <= 127:
        return AddressClass.SHARED
    if (a == 198 and (b == 18 or b == 19)) or (a == 192 and b == 0 and c == 0):
        return AddressClass.RESERVED
    if a == 0:
        return AddressClass.UNSPECIFIED
    if a >= 224:
        return AddressClass.RESERVED
    return AddressClass.PUBLIC


def classify_address(address: IpAddr) raises -> AddressClass:
    """The class of `address`. Raises for an address that is not IPv4,
    naming its family: the client dials IPv4 only, and an address it cannot
    classify is not one to let through."""
    if not address.is_ipv4():
        raise Error(
            "classify_address: only IPv4 is classified; the address has"
            " family " + String(address.family)
        )
    return _classify_v4_be(address.v4_be)


def _dotted(ip_be: UInt32) -> String:
    """`ip_be` written as a dotted quad."""
    return (
        String(_octet(ip_be, 0)) + "." + String(_octet(ip_be, 1)) + "."
        + String(_octet(ip_be, 2)) + "." + String(_octet(ip_be, 3))
    )


struct AddressGuard[C: Connector](Connector, Movable, Deinitable):
    """A connector that refuses to dial an address of a refused class.

    `connect` classifies the address it is given. A public address, or one
    whose class is exempt for the host and port being dialled, is passed to
    the inner connector; any other raises

        AddressGuard: <host> resolves to <address>, a <class> address

    and the inner connector's `connect` is never called, so no socket is
    made and no packet leaves. The host is the one the client pushed with
    `set_dial_host` (the URL's), which is also forwarded to the inner
    connector, so a TLS connector inside still presents and verifies it."""

    comptime Stream = Self.C.Stream

    var _inner: Self.C
    var _host: String
    var _private_exempt: List[String]
    var _loopback_exempt: List[String]

    def __init__(out self, var inner: Self.C):
        """A guard over `inner` that refuses every class but `PUBLIC`."""
        self._inner = inner^
        self._host = String("")
        self._private_exempt = List[String]()
        self._loopback_exempt = List[String]()

    def allow_private(mut self, host: String, port: UInt16):
        """Let `host` on `port` be reached at a private or shared-range
        address (a registry inside the network, named by the operator). The
        host is matched in any case."""
        self._private_exempt.append(host.lower() + ":" + String(port))

    def allow_loopback(mut self, host: String, port: UInt16):
        """Let `host` on `port` be reached at a loopback address (a
        registry on this machine, named by the operator). The host is
        matched in any case."""
        self._loopback_exempt.append(host.lower() + ":" + String(port))

    def _exempt(self, cls: AddressClass, port: UInt16) -> Bool:
        """Whether `cls` is let through for the current host on `port`."""
        var key = self._host.lower() + ":" + String(port)
        if cls == AddressClass.PRIVATE or cls == AddressClass.SHARED:
            return key in self._private_exempt
        if cls == AddressClass.LOOPBACK:
            return key in self._loopback_exempt
        return False

    def connect[RT: Runtime](
        mut self,
        mut reactor: Reactor[RT.Sink],
        ip_be: UInt32,
        port: UInt16,
    ) raises -> Self.Stream:
        """Judge `ip_be`, then dial it through the inner connector; raise
        before dialling when its class is refused for the host and port."""
        var cls = _classify_v4_be(ip_be)
        if cls != AddressClass.PUBLIC and not self._exempt(cls, port):
            raise Error(
                "AddressGuard: " + self._host + " resolves to "
                + _dotted(ip_be) + ", a " + cls.name() + " address"
            )
        return self._inner.connect[RT](reactor, ip_be, port)

    def transport_kind(self) -> UInt8:
        return self._inner.transport_kind()

    def is_tls(self) -> Bool:
        return self._inner.is_tls()

    def set_dial_host(mut self, var host: String):
        """Remember the host the next `connect` is for (the refusal names
        it, and the exemptions are kept by it), and forward it."""
        self._host = host.copy()
        self._inner.set_dial_host(host^)

    def inner(ref self) -> ref [self._inner] Self.C:
        """The wrapped connector."""
        return self._inner
