# =============================================================================
# src/http_server/src/http_server/upgrade.mojo — a connection handed to the handler after 101
# =============================================================================
#
# A streamed handler (`StreamedRequestDispatcher`, dispatch_streamed.mojo)
# that answers `101 Switching Protocols` to a request that offers an upgrade
# (an `Upgrade` header on HTTP/1.1, RFC 9110 §7.8) takes the connection over
# from the server: the round sends the 101 head, takes the connection off its
# reactor and its table, and calls the handler's `upgraded` with an
# `UpgradedConnection`. From then on the server neither reads nor writes the
# connection; the handler speaks the new protocol on it (a WebSocket, say),
# keeps it as long as it wants, and closes it by dropping it.
#
# The bytes the client sent behind its request head, which the server read
# with the head, are the start of the new protocol: `read` hands them out
# first, then reads the socket. The handler checks the request itself (the
# `Upgrade` token, `Connection`, any key) before it answers 101; the server
# checks only that an upgrade was offered and that the request's body was
# read to its end, so no body byte is taken for the new protocol.
#
# pointer-free: the connection owns its socket as a `TcpStream` (closed when
# the connection is dropped) and the early bytes as a `List[UInt8]`; the
# caller's buffers are `Span`s borrowed for one call.
# =============================================================================

from async_rt.reactor.socket_io import try_io_read, try_io_write
from async_rt.reactor.socket_setup import wait_readable
from async_rt.runtime.tcp_stream import TcpStream
from http_core.codec.types import HttpRequest


comptime _EMPTY_BUFFER = "UpgradedConnection.read: the buffer is empty"


def _offers_upgrade(req: HttpRequest, http_version_minor: Int8) -> Bool:
    """True when `req` offers to change protocols: an HTTP/1.1 request with
    an `Upgrade` header (RFC 9110 §7.8; a server ignores one on HTTP/1.0)."""
    if http_version_minor < Int8(1):
        return False
    var upgrade = req.headers.find(String("upgrade"))
    return Bool(upgrade) and upgrade.value().byte_length() > 0


struct UpgradedConnection(Movable):
    """A client connection the server handed over after its `101` answer.

    `read` returns the client's next bytes, starting with any it sent behind
    the request head; `write` sends what the socket takes. Dropping the
    connection closes it. A handler that drives it from its own reactor
    registers `fd()` there for readiness; the connection keeps owning it.
    """

    var _stream: TcpStream
    var _early: List[UInt8]
    var _early_off: Int

    def __init__(out self, var stream: TcpStream, var early: List[UInt8]):
        """A serving round makes one: `stream` is the client's connection,
        taken off the server, and `early` the bytes the client sent behind
        its request head."""
        self._stream = stream^
        self._early = early^
        self._early_off = 0

    def fd(self) -> Int32:
        """The connection's descriptor, owned by this value: to register it
        for readiness, never to close it."""
        return self._stream.fd()

    def read[
        o: Origin[mut=True]
    ](mut self, dst: Span[UInt8, o], wait_ms: Int) raises -> Int:
        """Fill `dst` with the client's next bytes, at most `len(dst)`, and
        return how many; 0 when the client has ended its side of the stream.
        The bytes the client sent behind its request head come first. Waits
        at most `wait_ms` (negative: without limit) for a byte.

        Raises for an empty `dst` (nothing is read), when no byte arrived
        within the wait, and when the read fails (the connection was
        reset)."""
        if len(dst) == 0:
            raise Error(_EMPTY_BUFFER)
        if self._early_off < len(self._early):
            var n = min(len(dst), len(self._early) - self._early_off)
            for i in range(n):
                dst[i] = self._early[self._early_off + i]
            self._early_off += n
            return n
        var fd = self._stream.fd()
        if not wait_readable(fd, Int32(-1), wait_ms):
            raise Error(
                "UpgradedConnection.read: no bytes arrived within "
                + String(wait_ms)
                + " ms"
            )
        var got = try_io_read(fd, dst)
        if not got.is_ready():
            raise Error(
                "UpgradedConnection.read: the read failed (errno "
                + String(got.value())
                + ")"
            )
        return Int(got.value())

    def write(mut self, src: Span[UInt8, _]) raises -> Int:
        """Send as much of `src` as the socket takes now and return how many
        bytes that was: fewer than `len(src)`, maybe 0, when its send buffer
        is full (wait until `fd()` is writable before sending the rest).
        Raises when the send fails (the client has closed the connection)."""
        if len(src) == 0:
            return 0
        var sent = try_io_write(self._stream.fd(), src)
        if sent.is_would_block():
            return 0
        if not sent.is_ready():
            raise Error(
                "UpgradedConnection.write: the send failed (errno "
                + String(sent.value())
                + ")"
            )
        return Int(sent.value())
