# =============================================================================
# objectstore_s3/trust.mojo -- the connector a store dials through: the
# caller's own, or TLS trusting `S3Config.ca_file` laid over it
# =============================================================================
#
# A store's connector is made by the caller's factory, a function that
# captures nothing, so it cannot carry a CA file a configuration names.
# `_S3Dial[C]` carries it instead: every transport of a store (store.mojo,
# stream.mojo) dials through one, made from the store's `S3Config` and the
# connector the factory gave.
#
#   * No `ca_file`: the factory's connector, unchanged (plaintext, TLS with
#     the public CAs, or a fake in tests).
#   * A `ca_file`: http_client's `ClientTlsConnector` over the factory's
#     connector, which must dial plain TCP (a connector that dials TLS
#     itself is refused, naming the setting: TLS inside TLS reaches nothing).
#     It trusts the certificates of that PEM file and no others, never the
#     host's store, and verifies the server's certificate against the
#     endpoint's host. The file is read here, when the store is built: a
#     file that cannot be read, or holds no certificate, raises then, naming
#     the path.
#
# No UnsafePointer, no wildcard origin.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from http_client.client_tls import ClientTlsConnector, TlsTrust
from http_client.scheme_connector import SchemeStream
from http_client.tls_connector import TlsClientStream
from http_core.transport.io_stream import Connector

from .config import S3Config


struct _S3Dial[C: Connector](Connector, Movable, Deinitable):
    """The caller's connector `C`, or TLS trusting `S3Config.ca_file` over
    it (module header); exactly one is set."""

    comptime Stream = SchemeStream[Self.C.Stream, TlsClientStream[Self.C.Stream]]

    var _plain: Optional[Self.C]
    var _tls: Optional[ClientTlsConnector[Self.C]]

    def __init__(out self, config: S3Config, var connector: Self.C) raises:
        """`connector` itself when `config` names no CA file, else TLS
        trusting that file's certificates over it. Refuses a connector that
        dials TLS itself when a CA file is named, and a CA file that cannot
        be read or holds no certificate."""
        if config.ca_file.byte_length() == 0:
            self._plain = Optional[Self.C](connector^)
            self._tls = None
            return
        if connector.is_tls():
            raise Error(
                "S3Config.ca_file: the connector dials TLS itself; with a CA file it must dial plain"
                + " TCP, and the store lays TLS trusting that file over it"
            )
        self._plain = None
        self._tls = Optional[ClientTlsConnector[Self.C]](
            ClientTlsConnector[Self.C](connector^, TlsTrust.from_pem_file(config.ca_file))
        )

    def connect[RT: Runtime](
        mut self, mut reactor: Reactor[RT.Sink], ip_be: UInt32, port: UInt16
    ) raises -> Self.Stream:
        if self._tls:
            return Self.Stream(tls=self._tls.value().connect[RT](reactor, ip_be, port))
        return Self.Stream(plain=self._plain.value().connect[RT](reactor, ip_be, port))

    def transport_kind(self) -> UInt8:
        if self._tls:
            return self._tls.value().transport_kind()
        return self._plain.value().transport_kind()

    def is_tls(self) -> Bool:
        if self._tls:
            return True
        return self._plain.value().is_tls()

    def set_dial_host(mut self, var host: String):
        if self._tls:
            self._tls.value().set_dial_host(host^)
        else:
            self._plain.value().set_dial_host(host^)
