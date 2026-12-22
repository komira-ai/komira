# nfs3_server

A read-only NFSv3 server over TCP, behind a file-system trait: XDR (RFC 4506),
ONC RPC with TCP record marking and `AUTH_SYS` (RFC 5531), the NFSv3
procedures (RFC 1813) that `nfsserve`, the Rust crate
[tierstore](https://github.com/komira-ai/tierstore) serves its trees with
today, dispatches, MOUNT version 3, and the portmapper's GETPORT. The tests
answer the calls tierstore's NFS wire client writes, byte for byte.

- `NfsFileSystem` is what a file system implements: `root`, `handle_of` and
  `id_of` (handles of at most 64 bytes, `FHSIZE3`), `authorize` (the caller's
  `AuthSys`, or none), `getattr`, `lookup`, `access`, `readlink`, `read` and
  `readdir`. Each raises `NfsError`, whose `NfsStatus` the call is answered
  with. A file is a `FileId`; its attributes are a `FileAttr` of a
  `FileType`, with `NfsTime` times; `readdir` fills a `DirPage` with
  `DirEntry`s.
- `NfsServer(fs, config).answer(record, out)` appends the reply to one call
  record and returns True, or returns False for a record that is no call.
  Every procedure that would change a file is answered `NFS3ERR_ROFS`; MKNOD,
  LINK and COMMIT are `PROC_UNAVAIL`. A READ is sized from the file's
  attributes: a READ at or past the end answers no bytes and eof, and the file
  system is asked only for bytes inside the file, at most `rtmax`. READDIR and
  READDIRPLUS page as `nfsserve` pages them, by `count`, `maxcount` and
  `dircount`; a page into which no entry fits is `NFS3ERR_TOOSMALL`.
- `NfsConfig` holds the fixed answers: the port GETPORT answers, the export
  MOUNT serves, FSINFO's fields, the most entries one READDIR asks for
  (`max_dir_page`) and the longest call a connection takes
  (`max_call_bytes`). The defaults are tierstore's.
- `RecordReader` joins the fragments of a record (`RecordError` when one is
  longer than its limit), and `serve_connection(server, stream, reactor)`
  answers the calls of an `async_rt` `TcpStream` in order until it ends,
  returning a `ConnectionEnd`.
- `MemoryTree` is a file system held in memory, for examples and tests.

The server keeps no state between calls but its file system's, and no cache
of earlier replies. Accepting connections, and the threads that serve them,
are the caller's.

## Examples

A tree in memory, a GETATTR of its root as a client writes it, and the reply:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from nfs3_server import (
    NFS_PROGRAM,
    NFS_VERSION,
    FileType,
    MemoryTree,
    NfsConfig,
    NfsServer,
    NfsStatus,
    RecordReader,
)


def word(mut out: List[UInt8], value: UInt32):
    for i in range(4):
        out.append(UInt8((value >> UInt32(24 - 8 * i)) & 0xFF))


def main() raises:
    var tree = MemoryTree(uid=501, gid=20)
    var bin = tree.add_dir(tree.root(), "bin")
    _ = tree.add_file(bin, "tool", List[UInt8](length=10, fill=7))
    var server = NfsServer(tree^, NfsConfig(port=2049))

    # xid 1, CALL, RPC 2, NFS 3, GETATTR, AUTH_NONE and an empty verifier,
    # then the root's handle; framed as one last fragment.
    var call = List[UInt8]()
    for value in [UInt32(1), 0, 2, NFS_PROGRAM, NFS_VERSION, 1, 0, 0, 0, 0]:
        word(call, value)
    var handle = server.fs.handle_of(server.fs.root())
    word(call, UInt32(len(handle)))
    for b in handle:
        call.append(b)
    var wire = List[UInt8]()
    word(wire, 0x8000_0000 | UInt32(len(call)))
    for b in call:
        wire.append(b)

    var reader = RecordReader(1024)
    _ = reader.push(Span(wire))
    assert_true(reader.ready())
    var reply = List[UInt8]()
    assert_true(server.answer(reader.record(), reply))
    # the header (24 bytes), NFS3_OK, then the root's 84 bytes of attributes
    assert_equal(len(reply), 24 + 4 + 84)
    assert_equal(reply[27], UInt8(NfsStatus.OK.value))
    assert_equal(reply[31], UInt8(FileType.DIR.value))
```

A file system of one's own: one file, `hello`, in the root, served only to a
caller who names a user:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from nfs3_server import (
    ACCESS3_READ,
    AuthSys,
    DirEntry,
    DirPage,
    FileAttr,
    FileId,
    FileType,
    NfsError,
    NfsFileSystem,
    NfsStatus,
    NfsTime,
)


def bytes_of(text: StringSlice) -> List[UInt8]:
    var out = List[UInt8]()
    for b in text.as_bytes():
        out.append(b)
    return out^


struct OneFile(NfsFileSystem):
    var data: List[UInt8]

    def __init__(out self):
        self.data = List[UInt8](length=5, fill=104)

    def _attr(self, id: FileId) -> FileAttr:
        var kind = FileType.REG
        var size = UInt64(len(self.data))
        if id == self.root():
            kind = FileType.DIR
            size = 4096
        var t = NfsTime(seconds=1_800_000_000, nseconds=0)
        return FileAttr(kind, 0o755, 1, 0, 0, size, size, 0, 0, 1, id, t, t, t)

    def root(self) -> FileId:
        return FileId(1)

    def handle_of(self, id: FileId) -> List[UInt8]:
        return [UInt8(id.value)]

    def id_of(self, handle: List[UInt8]) raises NfsError -> FileId:
        if len(handle) != 1 or handle[0] < 1 or handle[0] > 2:
            raise NfsError(NfsStatus.STALE, "not a handle of this tree")
        return FileId(UInt64(handle[0]))

    def authorize(self, auth: Optional[AuthSys]) raises NfsError:
        if not auth:
            raise NfsError(NfsStatus.ACCES, "a call that names no user")

    def getattr(mut self, id: FileId) raises NfsError -> FileAttr:
        return self._attr(id)

    def lookup(mut self, dir: FileId, name: List[UInt8]) raises NfsError -> FileId:
        if dir == self.root() and name == bytes_of("hello"):
            return FileId(2)
        raise NfsError(NfsStatus.NOENT)

    def access(mut self, id: FileId, auth: Optional[AuthSys], requested: UInt32) raises NfsError -> UInt32:
        return requested & ACCESS3_READ

    def readlink(mut self, id: FileId, mut target: List[UInt8]) raises NfsError:
        raise NfsError(NfsStatus.INVAL, "no links here")

    def read(mut self, id: FileId, offset: UInt64, count: Int, mut into: List[UInt8]) raises NfsError:
        # The server asks only for bytes inside the file.
        for i in range(count):
            into.append(self.data[Int(offset) + i])

    def readdir(mut self, dir: FileId, after: FileId, max_entries: Int, mut page: DirPage) raises NfsError:
        if after == FileId(0):
            page.push(DirEntry(FileId(2), bytes_of("hello"), self._attr(FileId(2))))
        page.end = True


def main() raises:
    var fs = OneFile()
    var me = Optional(AuthSys(stamp=0, machine=bytes_of("mac"), uid=501, gid=20, gids=List[UInt32]()))
    fs.authorize(me)
    var page = DirPage()
    fs.readdir(fs.root(), FileId(0), 16, page)
    assert_equal(len(page.entries), 1)
    var bytes = List[UInt8]()
    fs.read(fs.lookup(fs.root(), bytes_of("hello")), 1, 3, bytes)
    assert_equal(len(bytes), 3)
    var refused = False
    try:
        fs.authorize(None)
    except e:
        refused = e.status == NfsStatus.ACCES
    assert_true(refused)
```

Serving connections: each accepted `TcpStream` answered until it ends. The
function is compiled here, not run, since it waits for clients:

<!-- mojo-hidden from std.testing import assert_true -->
```mojo
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, Reactor
from async_rt.runtime.tcp_stream import TcpListener

from nfs3_server import ConnectionEnd, MemoryTree, NfsConfig, NfsServer, serve_connection


def serve(port: UInt16, connections: Int) raises:
    var reactor = Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    var listener = TcpListener.bind_loopback(port=port, backlog=Int32(16))
    var server = NfsServer(MemoryTree(), NfsConfig(port=listener.local_port()))
    for _ in range(connections):
        var stream = listener.accept[NoopSink](reactor)
        var end = serve_connection(server, stream, reactor)
        if not (end == ConnectionEnd.PEER_CLOSED):
            print("a connection ended", end)


def main() raises:
    assert_true(String(ConnectionEnd.CUT_MID_RECORD) == "CUT_MID_RECORD")
```
