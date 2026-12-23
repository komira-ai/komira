# =============================================================================
# nfs3_server/connection.mojo — `serve_connection`: the calls of one TCP
# connection, answered in the order they came, until it ends.
# =============================================================================
#
# A connection is read in pieces of at most 64 KiB into one buffer, and its
# records are joined by a `RecordReader` bounded by the server's
# `max_call_bytes`. Each whole record is answered by `NfsServer.answer` into
# one reply buffer, sent as one fragment, before the next record is read, so
# replies leave in the order of their calls and a connection holds one call
# and one reply at a time. Calls a client sends before it reads the replies
# wait in the socket.
#
# The connection's reads and writes park on the caller's reactor (async_rt's
# `TcpStream`); `serve_connection` returns when the connection ends, and
# says how:
#
#   * `PEER_CLOSED`: the client closed it between records;
#   * `CUT_MID_RECORD`: it closed it inside a record, which is not answered;
#   * `RECORD_TOO_LARGE`: a call longer than `max_call_bytes`;
#   * `NOT_A_CALL`: a record that holds no whole call header, or a reply.
#
# A failed read or write raises, as `TcpStream` raises it. The caller owns
# the stream and closes it.
# =============================================================================

from async_rt.ops.waker_sink import WakerSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.tcp_stream import TcpStream

from nfs3_server.filesystem import NfsFileSystem
from nfs3_server.record import RecordReader, _put_record_mark
from nfs3_server.server import NfsServer
from nfs3_server.xdr import _put_u32

comptime _READ_PIECE = 64 * 1024
"""The most bytes one read of the connection takes."""


@fieldwise_init
struct ConnectionEnd(Equatable, ImplicitlyCopyable, Writable):
    """How a connection ended. It writes its name."""

    var _value: Int

    comptime PEER_CLOSED = ConnectionEnd(0)
    """The client closed the connection between records."""
    comptime CUT_MID_RECORD = ConnectionEnd(1)
    """The client closed the connection inside a record."""
    comptime RECORD_TOO_LARGE = ConnectionEnd(2)
    """A record longer than the server's `max_call_bytes`."""
    comptime NOT_A_CALL = ConnectionEnd(3)
    """A record that is not a call the server can address a reply to."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("PEER_CLOSED")
        elif self._value == 1:
            writer.write("CUT_MID_RECORD")
        elif self._value == 2:
            writer.write("RECORD_TOO_LARGE")
        else:
            writer.write("NOT_A_CALL")


def serve_connection[
    F: NfsFileSystem, S: WakerSink & Movable & Deinitable
](
    mut server: NfsServer[F], mut stream: TcpStream, mut reactor: Reactor[S]
) raises -> ConnectionEnd:
    """Answers the calls of `stream`, one after another, until it ends, and
    returns how it ended."""
    var reader = RecordReader(server.config.max_call_bytes)
    var piece = List[UInt8](length=_READ_PIECE, fill=0)
    var reply = List[UInt8]()
    while True:
        var got = Int(stream.read(reactor, Span(piece)))
        if got == 0:
            if reader.started():
                return ConnectionEnd.CUT_MID_RECORD
            return ConnectionEnd.PEER_CLOSED
        var used = 0
        while used < got:
            try:
                used += reader.push(Span(piece)[used:got])
            except:
                return ConnectionEnd.RECORD_TOO_LARGE
            if not reader.ready():
                continue
            reply.resize(0, 0)
            _put_u32(reply, 0)  # the record mark, written below
            if not server.answer(reader.record(), reply):
                return ConnectionEnd.NOT_A_CALL
            _put_record_mark(reply, 0)
            _send(stream, reactor, reply)
            reader.next()


def _send[
    S: WakerSink & Movable & Deinitable
](mut stream: TcpStream, mut reactor: Reactor[S], bytes: List[UInt8]) raises:
    """Writes all of `bytes`, as many writes as the socket takes."""
    var sent = 0
    while sent < len(bytes):
        sent += Int(stream.write(reactor, Span(bytes)[sent : len(bytes)]))
