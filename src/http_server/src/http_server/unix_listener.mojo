# =============================================================================
# src/http_server/src/http_server/unix_listener.mojo — an HttpServer on a Unix socket path
# =============================================================================
#
# `UnixSocketHttpServer` listens on an AF_UNIX stream socket at a path, for a
# server that local processes reach through the file system rather than a
# TCP port. It holds async_rt's `UnixListener` and an `HttpServer` built over
# the listener's descriptor (`HttpServer.from_listening_fd`, which leaves the
# descriptor to its owner). Every serve loop of `HttpServer` then runs on it
# unchanged: the accept loop's non-blocking accept, and every read and write
# of a connection, are plain socket calls on a descriptor and do not care
# about the address family. Plaintext only; TLS is a TCP server's.
#
# The socket file stays when the server is dropped, as `UnixListener` leaves
# it: removing it, or a file left by an earlier process, is the caller's
# decision. Binding a path where a file exists is refused (EADDRINUSE).
# =============================================================================

from async_rt.runtime.unix_stream import UnixListener
from http_core.transport.grpc_emit import NoopGrpcDispatch
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig


struct UnixSocketHttpServer(Movable):
    """A plaintext `HttpServer` that listens on an AF_UNIX socket path.

    Make it with `bind`, then drive `server()` with any of `HttpServer`'s
    serve loops, or with `serve_one_iteration_streamed`. The server's
    `config.port` and `config.bind_addr_be` are not used, and its
    `local_port()` has no meaning here: the address is `path()`."""

    var _server: HttpServer[NoopGrpcDispatch]
    var _listener: UnixListener
    var _path: String

    def __init__(
        out self,
        var server: HttpServer[NoopGrpcDispatch],
        var listener: UnixListener,
        path: String,
    ):
        """Use `bind`: `server` must serve `listener`'s descriptor."""
        self._server = server^
        self._listener = listener^
        self._path = path

    @staticmethod
    def bind(
        path: String, config: HttpServerConfig, var router: Router
    ) raises -> UnixSocketHttpServer:
        """A server listening on a new socket file at `path`, with
        `config.backlog` pending connections and `config`'s request limits.
        Raises as `UnixListener.bind` does: EADDRINUSE when a file is already
        at `path`, and for an empty path or one too long for an AF_UNIX
        address (107 bytes on Linux, 103 on macOS; a relative path is
        resolved against the working directory)."""
        var listener = UnixListener.bind(path, Int(config.backlog))
        var server = HttpServer.from_listening_fd(
            config=config, router=router^, listen_fd=listener.fd()
        )
        return UnixSocketHttpServer(server^, listener^, path)

    def server(
        ref self,
    ) -> ref [self._server] HttpServer[NoopGrpcDispatch]:
        """The server to drive: its serve loops accept on the socket path."""
        return self._server

    def path(self) -> String:
        """The socket path the server listens on, as `bind` was given it."""
        return self._path
