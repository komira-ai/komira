# =============================================================================
# nfs3_server/tests/test_connection.mojo — `serve_connection` over a loopback
# TCP connection.
# =============================================================================
#
# One thread plays both ends: the client writes its calls and shuts its
# write side, `serve_connection` answers them and returns, and the client
# then reads the replies. Each test holds that:
#   * the calls of a connection are answered in order, each reply one
#     fragment with its record mark, and the connection ends PEER_CLOSED;
#   * a record in several fragments, and one longer than a read of the
#     connection, is answered as one;
#   * a connection that ends inside a record header or body ends
#     CUT_MID_RECORD, one that ends at once PEER_CLOSED;
#   * a record longer than `max_call_bytes` ends RECORD_TOO_LARGE, and the
#     calls before it are answered;
#   * a record that is not a call (a reply, an empty record) ends
#     NOT_A_CALL, after the replies to the calls before it;
#   * each `ConnectionEnd` writes its name.
# Linux only: the loopback sockets use epoll (`async_rt`).
# =============================================================================

from std.ffi import external_call
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, Reactor
from async_rt.runtime.tcp_stream import TcpListener, TcpStream

from nfs3_server import (
    AuthSys,
    ConnectionEnd,
    DirPage,
    FileAttr,
    FileId,
    FileType,
    MemoryTree,
    NfsConfig,
    NfsError,
    NfsFileSystem,
    NfsServer,
    NfsStatus,
    NfsTime,
    serve_connection,
)


# -----------------------------------------------------------------------------
# Calls, replies and a file system that fails on request (the same helpers
# open each test file of the package).
# -----------------------------------------------------------------------------

comptime _XID: UInt32 = 0x0A0B0C0D


def _be32(mut out: List[UInt8], value: UInt32):
    for i in range(4):
        out.append(UInt8((value >> UInt32(24 - 8 * i)) & 0xFF))


def _be64(mut out: List[UInt8], value: UInt64):
    _be32(out, UInt32(value >> 32))
    _be32(out, UInt32(value & 0xFFFF_FFFF))


def _opaque(mut out: List[UInt8], bytes: Span[UInt8, _]):
    _be32(out, UInt32(len(bytes)))
    for i in range(len(bytes)):
        out.append(bytes[i])
    while len(out) % 4 != 0:
        out.append(0)


def _handle(id: UInt64) -> List[UInt8]:
    """A handle of a MemoryTree: the file's number, eight bytes."""
    var out = List[UInt8]()
    _be64(out, id)
    return out^


def _fh(id: UInt64) -> List[UInt8]:
    """The handle of `id` as a call's argument (`nfs_fh3`)."""
    var out = List[UInt8]()
    _opaque(out, Span(_handle(id)))
    return out^


def _join(var head: List[UInt8], tail: List[UInt8]) -> List[UInt8]:
    for i in range(len(tail)):
        head.append(tail[i])
    return head^


def _call(
    prog: UInt32, vers: UInt32, proc: UInt32, args: List[UInt8], user: Bool = True
) -> List[UInt8]:
    """A call record (no record mark) of xid `_XID`: AUTH_SYS of user 501,
    group 20 and groups 12 and 61 on machine `mac` when `user`, AUTH_NONE
    otherwise, and an AUTH_NONE verifier."""
    var out = List[UInt8]()
    _be32(out, _XID)
    _be32(out, 0)
    _be32(out, 2)
    _be32(out, prog)
    _be32(out, vers)
    _be32(out, proc)
    if user:
        var cred = List[UInt8]()
        _be32(cred, 99)
        _opaque(cred, "mac".as_bytes())
        _be32(cred, 501)
        _be32(cred, 20)
        _be32(cred, 2)
        _be32(cred, 12)
        _be32(cred, 61)
        _be32(out, 1)
        _opaque(out, Span(cred))
    else:
        _be32(out, 0)
        _be32(out, 0)
    _be32(out, 0)
    _be32(out, 0)
    return _join(out^, args)


def _nfs(proc: UInt32, args: List[UInt8], user: Bool = True) -> List[UInt8]:
    return _call(100003, 3, proc, args, user)


def _to_hex(bytes: Span[UInt8, _]) -> String:
    var digits = "0123456789abcdef".as_bytes()
    var out = List[UInt8](capacity=2 * len(bytes))
    for i in range(len(bytes)):
        out.append(digits[Int(bytes[i] >> 4)])
        out.append(digits[Int(bytes[i] & 0x0F)])
    return String(unsafe_from_utf8=Span(out))


struct _Dec(Movable):
    """A cursor over the words of a reply."""

    var data: List[UInt8]
    var at: Int

    def __init__(out self, var data: List[UInt8], at: Int = 0):
        self.data = data^
        self.at = at

    def u32(mut self) raises -> UInt32:
        if self.at + 4 > len(self.data):
            raise Error("the reply ends at " + String(self.at))
        var v = (
            (UInt32(self.data[self.at]) << 24)
            | (UInt32(self.data[self.at + 1]) << 16)
            | (UInt32(self.data[self.at + 2]) << 8)
            | UInt32(self.data[self.at + 3])
        )
        self.at += 4
        return v

    def u64(mut self) raises -> UInt64:
        var high = self.u32()
        return (UInt64(high) << 32) | UInt64(self.u32())

    def opaque(mut self) raises -> List[UInt8]:
        var n = Int(self.u32())
        if self.at + n > len(self.data):
            raise Error("opaque data past the reply's end")
        var out = List[UInt8]()
        for i in range(n):
            out.append(self.data[self.at + i])
        var padded = (n + 3) // 4 * 4
        for i in range(n, padded):
            if self.data[self.at + i] != 0:
                raise Error("padding that is not zero")
        self.at += padded
        return out^

    def attr(mut self) raises -> FileAttr:
        var kind = FileType(self.u32())
        var mode = self.u32()
        var nlink = self.u32()
        var uid = self.u32()
        var gid = self.u32()
        var size = self.u64()
        var used = self.u64()
        var major = self.u32()
        var minor = self.u32()
        var fsid = self.u64()
        var fileid = FileId(self.u64())
        var atime = NfsTime(self.u32(), self.u32())
        var mtime = NfsTime(self.u32(), self.u32())
        var ctime = NfsTime(self.u32(), self.u32())
        return FileAttr(
            kind, mode, nlink, uid, gid, size, used, major, minor, fsid, fileid, atime, mtime, ctime
        )

    def post_op_attr(mut self) raises -> Optional[FileAttr]:
        if self.u32() == 1:
            return self.attr()
        return None

    def done(self) -> Bool:
        return self.at == len(self.data)


def _reply[
    F: NfsFileSystem
](mut server: NfsServer[F], record: List[UInt8], accept: UInt32 = 0) raises -> _Dec:
    """The results of the reply to `record`, after its header is checked:
    `_XID`, REPLY, MSG_ACCEPTED, the AUTH_NONE verifier, `accept`."""
    var out = List[UInt8]()
    assert_true(server.answer(Span(record), out), "the call is answered")
    var reply = _Dec(out^)
    assert_equal(reply.u32(), _XID, "the reply's xid")
    assert_equal(reply.u32(), 1, "REPLY")
    assert_equal(reply.u32(), 0, "MSG_ACCEPTED")
    assert_equal(reply.u32(), 0, "the verifier's flavour")
    assert_equal(reply.u32(), 0, "the verifier's length")
    assert_equal(reply.u32(), accept, "the accept status")
    return reply^


def _blob(n: Int) -> List[UInt8]:
    var out = List[UInt8](capacity=n)
    for i in range(n):
        out.append(UInt8((i * 31 + 7) % 251))
    return out^



# -----------------------------------------------------------------------------
# The two ends.
# -----------------------------------------------------------------------------


def _server(max_call_bytes: Int = 1024 * 1024 + 4096) raises -> NfsServer[MemoryTree]:
    var tree = MemoryTree(uid=501, gid=20)
    _ = tree.add_file(tree.root(), "f", _blob(20_000))
    return NfsServer(tree^, NfsConfig(max_call_bytes=max_call_bytes))


def _mark(mut out: List[UInt8], length: Int, last: Bool):
    var word = UInt32(length)
    if last:
        word |= 0x8000_0000
    _be32(out, word)


def _framed(record: List[UInt8]) -> List[UInt8]:
    var out = List[UInt8]()
    _mark(out, len(record), True)
    return _join(out^, record)


def _shut_write(fd: Int32) raises:
    # FFI-BOUNDARY: shutdown(2) on the client's socket, which the client's
    # TcpStream owns and closes; no memory crosses, nothing is freed.
    if external_call["shutdown", Int32](fd, Int32(1)) < 0:
        raise Error("shutdown(SHUT_WR) failed")


def _write_all(mut stream: TcpStream, mut reactor: Reactor[NoopSink], bytes: List[UInt8]) raises:
    var sent = 0
    while sent < len(bytes):
        sent += Int(stream.write(reactor, Span(bytes)[sent : len(bytes)]))


struct _Run(Movable):
    var end: ConnectionEnd
    var replies: List[List[UInt8]]
    """Each reply without its record mark."""

    def __init__(out self, end: ConnectionEnd, var replies: List[List[UInt8]]):
        self.end = end
        self.replies = replies^


def _run(mut server: NfsServer[MemoryTree], sent: List[UInt8]) raises -> _Run:
    """Writes `sent` from a client, shuts its write side, serves the
    connection, and reads the replies until the server's end closes."""
    var reactor = Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    var listener = TcpListener.bind_loopback(port=UInt16(0), backlog=Int32(4))
    var client = TcpStream.connect_loopback[NoopSink](reactor, listener.local_port())
    var stream = listener.accept[NoopSink](reactor)
    _write_all(client, reactor, sent)
    _shut_write(client.fd())
    var end = serve_connection(server, stream, reactor)
    _ = stream^  # the server's end closes, so the client reads to the end
    var got = List[UInt8]()
    var piece = List[UInt8](length=65_536, fill=0)
    while True:
        var n = Int(client.read(reactor, Span(piece)))
        if n == 0:
            break
        for i in range(n):
            got.append(piece[i])
    var replies = List[List[UInt8]]()
    var at = 0
    while at < len(got):
        var head = _Dec(got.copy(), at)
        var word = head.u32()
        assert_true((word & 0x8000_0000) != 0, "each reply is one last fragment")
        var length = Int(word & 0x7FFF_FFFF)
        assert_true(at + 4 + length <= len(got), "the whole reply was sent")
        var reply = List[UInt8]()
        for i in range(length):
            reply.append(got[at + 4 + i])
        replies.append(reply^)
        at += 4 + length
    return _Run(end, replies^)


def _getattr(xid: UInt32) -> List[UInt8]:
    var record = _nfs(1, _fh(2))
    record[0] = UInt8(xid >> 24)
    record[1] = UInt8((xid >> 16) & 0xFF)
    record[2] = UInt8((xid >> 8) & 0xFF)
    record[3] = UInt8(xid & 0xFF)
    return record^


def _xid(reply: List[UInt8]) raises -> UInt32:
    var head = _Dec(reply.copy())
    return head.u32()


# -----------------------------------------------------------------------------
# Tests.
# -----------------------------------------------------------------------------


def test_calls_are_answered_in_order_and_the_connection_ends_peer_closed() raises:
    comptime if CompilationTarget.is_linux():
        var server = _server()
        var sent = List[UInt8]()
        var xids: List[UInt32] = [7, 3, 9]
        for xid in xids:
            sent = _join(sent^, _framed(_getattr(xid)))
        var read = _fh(2)
        _be64(read, 0)
        _be32(read, 20_000)
        sent = _join(sent^, _framed(_nfs(6, read)))
        var run = _run(server, sent)
        assert_equal(run.end, ConnectionEnd.PEER_CLOSED)
        assert_equal(len(run.replies), 4)
        for i in range(len(xids)):
            assert_equal(_xid(run.replies[i]), xids[i], "in the order of the calls")
            assert_equal(len(run.replies[i]), 24 + 4 + 84)
        var data = _Dec(run.replies[3].copy(), 24)
        assert_equal(data.u32(), 0)
        _ = data.post_op_attr()
        assert_equal(data.u32(), 20_000)
        assert_equal(data.u32(), 1)
        assert_equal(len(data.opaque()), 20_000)
        assert_true(data.done())


def test_a_record_in_fragments_and_one_longer_than_a_read_is_answered_as_one() raises:
    comptime if CompilationTarget.is_linux():
        var server = _server()
        # A GETATTR whose record ends in 66000 bytes the procedure does not
        # read (more than the 64 KiB one read of the connection takes),
        # sent as three fragments, the first cut inside the RPC header.
        var record = _getattr(11)
        for i in range(66_000):
            record.append(UInt8(i % 7))
        var sent = List[UInt8]()
        var cuts: List[Int] = [0, 10, 40_000, len(record)]
        for i in range(len(cuts) - 1):
            _mark(sent, cuts[i + 1] - cuts[i], i == len(cuts) - 2)
            for j in range(cuts[i], cuts[i + 1]):
                sent.append(record[j])
        sent = _join(sent^, _framed(_getattr(12)))
        var run = _run(server, sent)
        assert_equal(run.end, ConnectionEnd.PEER_CLOSED)
        assert_equal(len(run.replies), 2)
        assert_equal(_xid(run.replies[0]), 11)
        var body = _Dec(run.replies[0].copy(), 24)
        assert_equal(body.u32(), 0, "answered")
        assert_equal(_xid(run.replies[1]), 12)


def test_a_connection_that_ends_inside_a_record_ends_cut_mid_record() raises:
    comptime if CompilationTarget.is_linux():
        var full = _framed(_getattr(5))
        var cuts: List[Int] = [2, 4, 20]
        for cut in cuts:
            var server = _server()
            var sent = _framed(_getattr(4))
            for i in range(cut):
                sent.append(full[i])
            var run = _run(server, sent)
            assert_equal(run.end, ConnectionEnd.CUT_MID_RECORD, String(cut))
            assert_equal(len(run.replies), 1, "the whole call before it is answered")
            assert_equal(_xid(run.replies[0]), 4)
        var server = _server()
        var quiet = _run(server, List[UInt8]())
        assert_equal(quiet.end, ConnectionEnd.PEER_CLOSED)
        assert_equal(len(quiet.replies), 0)


def test_a_record_longer_than_max_call_bytes_ends_record_too_large() raises:
    comptime if CompilationTarget.is_linux():
        # Only the header of the long record is sent: the server reads every
        # byte, so its end closes cleanly.
        var server = _server(max_call_bytes=200)
        var sent = _framed(_getattr(1))
        _mark(sent, 201, True)
        var run = _run(server, sent)
        assert_equal(run.end, ConnectionEnd.RECORD_TOO_LARGE)
        assert_equal(len(run.replies), 1)
        assert_equal(_xid(run.replies[0]), 1)


def test_a_record_that_is_not_a_call_ends_not_a_call() raises:
    comptime if CompilationTarget.is_linux():
        var reply = _getattr(2)
        reply[7] = 1  # REPLY
        var records = List[List[UInt8]]()
        records.append(reply^)
        records.append(List[UInt8]())
        for record in records:
            var server = _server()
            var sent = _join(_framed(_getattr(1)), _framed(record))
            sent = _join(sent^, _framed(_getattr(3)))
            var run = _run(server, sent)
            assert_equal(run.end, ConnectionEnd.NOT_A_CALL)
            assert_equal(len(run.replies), 1, "the call before it, and none after")
            assert_equal(_xid(run.replies[0]), 1)


def test_each_connection_end_writes_its_name() raises:
    assert_equal(String(ConnectionEnd.PEER_CLOSED), "PEER_CLOSED")
    assert_equal(String(ConnectionEnd.CUT_MID_RECORD), "CUT_MID_RECORD")
    assert_equal(String(ConnectionEnd.RECORD_TOO_LARGE), "RECORD_TOO_LARGE")
    assert_equal(String(ConnectionEnd.NOT_A_CALL), "NOT_A_CALL")
    assert_false(ConnectionEnd.PEER_CLOSED == ConnectionEnd.NOT_A_CALL)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
