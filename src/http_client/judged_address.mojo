# =============================================================================
# src/http_client/judged_address.mojo — dial an address already judged,
# keeping the URL's name
# =============================================================================
#
# A sender that may only reach addresses its rule admits (the completion
# callback) resolves the URL's host once, judges every address the lookup
# gave, and must then connect to exactly an address it judged. If the client
# looked the name up again to dial, a name whose answer changes between the
# two lookups (DNS rebinding) would pass the check with one address and be
# dialled at another.
#
# `JudgedAddressConnector[C]` closes that: it dials the address it was made
# with and ignores the address the client would pass, and it conforms to
# `NoDialAddress`, so `HttpClient` does not look the URL's host up at all.
# Everything else about the request is the URL's: `Host`, the pool key, and
# the host pushed with `set_dial_host`, which it forwards to the connector
# it wraps. A TLS connector inside therefore sends the URL's name in SNI and
# checks the server's certificate against that name, never against the
# address.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from http_core.transport.io_stream import Connector, NoDialAddress
from net.dns import IpAddr


struct JudgedAddressConnector[C: Connector](
    Connector, NoDialAddress, Movable, Deinitable
):
    """A connector that dials one address the caller judged, under any
    host the request names.

    Compose it outside the TLS connector:
    `JudgedAddressConnector[TlsConnector[KernelTcpConnector]]` dials the
    judged address over TCP and runs the handshake with the URL's name."""

    comptime Stream = Self.C.Stream

    var _inner: Self.C
    var _address: IpAddr

    def __init__(out self, var inner: Self.C, address: IpAddr) raises:
        """A connector that dials `address` through `inner`. Raises for an
        address that is not IPv4, naming its family: nothing else can be
        dialled."""
        if not address.is_ipv4():
            raise Error(
                "JudgedAddressConnector: only an IPv4 address can be dialled;"
                " the address has family " + String(address.family)
            )
        self._inner = inner^
        self._address = address

    def connect[RT: Runtime](
        mut self,
        mut reactor: Reactor[RT.Sink],
        ip_be: UInt32,
        port: UInt16,
    ) raises -> Self.Stream:
        """Dial the judged address on `port`. `ip_be` is not read: it is
        whatever the client parsed from the URL's host, or 0 for a name."""
        return self._inner.connect[RT](reactor, self._address.v4_be, port)

    def ignores_dial_address(self) -> Bool:
        return True

    def transport_kind(self) -> UInt8:
        return self._inner.transport_kind()

    def is_tls(self) -> Bool:
        return self._inner.is_tls()

    def set_dial_host(mut self, var host: String):
        """Forward the URL's host: the name a TLS connector inside presents
        and verifies."""
        self._inner.set_dial_host(host^)

    def judged_address(self) -> IpAddr:
        """The address every `connect` dials."""
        return self._address

    def inner(ref self) -> ref [self._inner] Self.C:
        """The wrapped connector."""
        return self._inner

