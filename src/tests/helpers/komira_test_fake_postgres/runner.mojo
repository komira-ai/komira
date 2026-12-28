# =============================================================================
# komira_test_fake_postgres/runner.mojo -- the fake and a client body, on two
# threads
# =============================================================================
#
# `run_fake_postgres(script, client)` binds a listener on 127.0.0.1 port 0
# BEFORE any thread starts (a backlog of 16, so a client may have more than
# eight connections waiting), so the client knows the port, then runs with
# `fork_join`: thread 0 serves the script (on one thread per scripted
# connection, so connections are served at the same time), thread 1 runs
# `client.run(port)`.
# It returns the log of what the connections sent.
#
# FAILURES. A failure of either side is rethrown after both threads are
# joined, named by side: `fake postgres server failed: ...` or
# `client body failed: ...` (the server's first when both failed). A client
# body that wants to look at an error it expects catches it itself and keeps
# it in its own fields. The server closes its listener and connections when it
# returns, so a client never waits on a server that failed. A client that is
# done (or failed) before it connected, or before the last scripted
# connection, wakes the server's accept wait through a socket pair the runner
# closes then; so the server never waits for a client that is gone, and a
# connection the client closed is a normal end for it.
# =============================================================================

from std.builtin.swap import swap
from std.memory import Pointer

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.socket_setup import close_fd
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.tcp_stream import TcpListener, TcpStream
from fork_join import ForkJoinBody, fork_join

from .script import FakePgLog, FakePgScript
from .server import FakePgServer


trait FakePgClient(Movable):
    """The client side of a run: one method, given the port the fake listens
    on (host 127.0.0.1)."""

    def run(mut self, port: UInt16) raises:
        ...


struct _Duet[
    C: FakePgClient, so: MutOrigin, co: MutOrigin
](ForkJoinBody):
    """The two-thread body: tid 0 the server, tid 1 the client."""

    # SAFETY: both fields borrow `run_fake_postgres`'s locals with concrete
    # origins; that frame outlives both threads because `fork_join` joins
    # inside it. `run` mutates through an immutably borrowed `self`, which is
    # sound because tid 0 alone dereferences `server` and tid 1 alone
    # dereferences `client`.
    var server: Pointer[FakePgServer, Self.so]
    var client: Pointer[Self.C, Self.co]
    var port: UInt16
    var wake_write_fd: Int32

    def __init__(
        out self,
        server: Pointer[FakePgServer, Self.so],
        client: Pointer[Self.C, Self.co],
        port: UInt16,
        wake_write_fd: Int32,
    ):
        self.server = server
        self.client = client
        self.port = port
        self.wake_write_fd = wake_write_fd

    def run(self, tid: Int) raises:
        if tid == 0:
            try:
                self.server[].serve()
            except e:
                raise Error("fake postgres server failed: " + String(e))
            return
        var failed = False
        var reason = String("")
        try:
            self.client[].run(self.port)
        except e:
            failed = True
            reason = String(e)
        # The client is done: end the server's accept wait.
        close_fd(self.wake_write_fd)
        if failed:
            raise Error("client body failed: " + reason)


def run_fake_postgres[
    C: FakePgClient
](var script: FakePgScript, mut client: C) raises -> FakePgLog:
    """Run the fake with `script` and `client.run(port)` on two threads and
    return what the connections sent."""
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var listener = TcpListener.bind_loopback(port=UInt16(0), backlog=Int32(16))
    var port = listener.local_port()
    # The wake pair: the server watches `wake_read`, the client's thread
    # closes `wake_write` when the body is done.
    var wake_listener = TcpListener.bind_loopback(
        port=UInt16(0), backlog=Int32(1)
    )
    var wake_write = TcpStream.connect_loopback[NoopSink](
        reactor, wake_listener.local_port()
    )
    var wake_read = wake_listener.accept[NoopSink](reactor)
    var wake_read_fd = wake_read.release_fd()
    var wake_write_fd = wake_write.release_fd()

    var server = FakePgServer(script^, listener^, wake_read_fd)
    var duet = _Duet(
        Pointer(to=server), Pointer(to=client), port, wake_write_fd
    )
    try:
        fork_join(duet, 2)
    finally:
        close_fd(wake_read_fd)
    _ = duet^
    var log = FakePgLog()
    swap(log, server.log)
    return log^
