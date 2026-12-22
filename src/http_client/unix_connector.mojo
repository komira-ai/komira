# =============================================================================
# src/http_client/unix_connector.mojo — HTTP over a Unix-domain socket
# =============================================================================
#
# A service on the same host (a mount provider) listens on a socket path,
# not on a TCP port. `UnixConnector` connects to that path, so `HttpClient`
# carries HTTP/1.1, or HTTP/2 under a TLS connector, over it unchanged.
#
#   * `UnixConnector(path)` connects to `path` on every `connect`; the
#     address and port the client passes are not read. It conforms to
#     `NoDialAddress`, so the client looks no host up: the URL's host (say
#     `localhost`) only sets `Host` and the pool key.
#   * `UnixIoStream` is the connected socket as an `IoStream`: the same
#     non-blocking reads and writes `TcpIoStream` makes on a TCP socket,
#     on the descriptor of an `async_rt` `UnixStream`.
#
# A missing path or a path nobody listens on raises as `UnixStream.connect`
# does (ENOENT, ECONNREFUSED), naming the path.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.reactor.socket_io import TryIoResult, try_io_read, try_io_write
from async_rt.runtime.runtime_trait import Runtime
from async_rt.runtime.unix_stream import UnixStream
from http_core.transport.io_stream import (
    Connector,
    IoStream,
    NEGOTIATED_HTTP_1_1,
    NoDialAddress,
    StreamIo,
    TRANSPORT_KIND_KERNEL_TCP,
)


def _stream_io(r: TryIoResult, fd: Int32, is_write: Bool) -> StreamIo:
    """A socket call's result as the client reads it: bytes moved, end of
    stream (a read of 0), an errno, or a wait whose token is
    `(fd << 1) | is_write`, the encoding `TcpIoStream` uses."""
    if r.is_ready():
        if r.value() == Int64(0) and not is_write:
            return StreamIo.eof()
        return StreamIo.ready(r.value())
    if r.is_error():
        return StreamIo.error(r.value())
    var direction = Int64(1) if is_write else Int64(0)
    return StreamIo.pending((Int64(fd) << 1) | direction)


struct UnixIoStream(IoStream, Movable, Deinitable):
    """A connected Unix-domain stream socket as an `IoStream`. Owns the
    socket and closes it when dropped. It holds no bytes of its own, so it
    keeps the trait's `unread`, which refuses: a reader that read past its
    message closes the connection instead of caching it."""

    var _stream: UnixStream

    def __init__(out self, var stream: UnixStream):
        self._stream = stream^

    def try_read[
        RT: Runtime, o: Origin[mut=True],
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        dst: Span[UInt8, o],
    ) raises -> StreamIo:
        return _stream_io(
            try_io_read(self._stream.fd(), dst), self._stream.fd(), False
        )

    def try_write[RT: Runtime](
        mut self,
        mut reactor: Reactor[RT.Sink],
        src: Span[UInt8, _],
    ) raises -> StreamIo:
        return _stream_io(
            try_io_write(self._stream.fd(), src), self._stream.fd(), True
        )

    def close(var self):
        _ = self._stream^

    def negotiated_protocol(self) -> UInt8:
        return NEGOTIATED_HTTP_1_1

    def fd(self) -> Int32:
        return self._stream.fd()


struct UnixConnector(Connector, NoDialAddress, Movable, Deinitable):
    """A connector that connects to one Unix-domain socket path."""

    comptime Stream = UnixIoStream

    var _path: String

    def __init__(out self, path: String):
        """A connector for the socket at `path`. Nothing is opened until
        `connect`."""
        self._path = path

    def connect[RT: Runtime](
        mut self,
        mut reactor: Reactor[RT.Sink],
        ip_be: UInt32,
        port: UInt16,
    ) raises -> UnixIoStream:
        """Connect to the path. `ip_be` and `port` are not read."""
        return UnixIoStream(UnixStream.connect(self._path))

    def ignores_dial_address(self) -> Bool:
        return True

    def transport_kind(self) -> UInt8:
        return TRANSPORT_KIND_KERNEL_TCP

    def is_tls(self) -> Bool:
        return False

    def set_dial_host(mut self, var host: String):
        """No name travels over a Unix socket: nothing to do."""
        pass

    def path(self) -> String:
        """The socket path every `connect` opens."""
        return self._path
