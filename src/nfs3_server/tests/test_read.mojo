# =============================================================================
# nfs3_server/tests/test_read.mojo — READ, sized from the file's attributes.
# =============================================================================
#
# Over a tree of a ten-byte file, a five-byte file, an empty file, a
# directory and a link, behind `_Faulty`. Each test holds that:
#   * a READ at the end, past it, a TiB past it and at the largest offset
#     answers no bytes and eof, and the file system is not asked;
#   * a READ that runs past the end answers the bytes to the end and eof,
#     and asks the file system for those bytes only;
#   * a READ that ends at the end is eof; one inside the file is not, and
#     answers exactly the bytes asked for; a READ of no bytes inside the
#     file answers none and is not eof; an empty file is eof at once;
#   * a READ is cut at `rtmax`, and the cut read is not eof;
#   * an odd length is padded with zeros to four bytes;
#   * a file system that appends fewer bytes answers a short read that is
#     not eof; bytes it appends past the count are not sent;
#   * a directory is NFS3ERR_ISDIR and a link NFS3ERR_INVAL, with their
#     attributes;
#   * a handle the file system refuses, attributes it cannot give, and a
#     read it fails each answer its status, with no attributes for the
#     first two and the file's for the last;
#   * a handle over 64 bytes and a call cut short are GARBAGE_ARGS.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from nfs3_server import (
    AuthSys,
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


struct _Faulty(NfsFileSystem):
    """A MemoryTree whose calls fail on request, and that keeps what READ
    and READDIR asked of it."""

    var tree: MemoryTree
    var refuse: Optional[NfsStatus]
    """`authorize` raises it."""
    var fail_id: Optional[NfsStatus]
    var fail_getattr: Optional[NfsStatus]
    var fail_getattr_of: UInt64
    """Only this file's GETATTR fails (with `fail_getattr`); 0 for all."""
    var fail_lookup: Optional[NfsStatus]
    var fail_access: Optional[NfsStatus]
    var fail_readlink: Optional[NfsStatus]
    var fail_read: Optional[NfsStatus]
    var fail_readdir: Optional[NfsStatus]
    var short_by: Int
    """READ appends this many bytes fewer than asked."""
    var extra: Int
    """READ appends this many bytes more than asked."""
    var reads: List[Tuple[UInt64, Int]]
    var pages: List[Tuple[UInt64, Int]]
    var never_end: Bool
    """READDIR never says its page is the end."""

    def __init__(out self, var tree: MemoryTree):
        self.tree = tree^
        self.refuse = None
        self.fail_id = None
        self.fail_getattr = None
        self.fail_getattr_of = 0
        self.fail_lookup = None
        self.fail_access = None
        self.fail_readlink = None
        self.fail_read = None
        self.fail_readdir = None
        self.short_by = 0
        self.extra = 0
        self.reads = List[Tuple[UInt64, Int]]()
        self.pages = List[Tuple[UInt64, Int]]()
        self.never_end = False

    def root(self) -> FileId:
        return self.tree.root()

    def handle_of(self, id: FileId) -> List[UInt8]:
        return self.tree.handle_of(id)

    def id_of(self, handle: List[UInt8]) raises NfsError -> FileId:
        if self.fail_id:
            raise NfsError(self.fail_id.value())
        return self.tree.id_of(handle)

    def authorize(self, auth: Optional[AuthSys]) raises NfsError:
        if self.refuse:
            raise NfsError(self.refuse.value())

    def getattr(mut self, id: FileId) raises NfsError -> FileAttr:
        if self.fail_getattr:
            if self.fail_getattr_of == 0 or self.fail_getattr_of == id.value:
                raise NfsError(self.fail_getattr.value())
        return self.tree.getattr(id)

    def lookup(mut self, dir: FileId, name: List[UInt8]) raises NfsError -> FileId:
        if self.fail_lookup:
            raise NfsError(self.fail_lookup.value())
        return self.tree.lookup(dir, name)

    def access(
        mut self, id: FileId, auth: Optional[AuthSys], requested: UInt32
    ) raises NfsError -> UInt32:
        if self.fail_access:
            raise NfsError(self.fail_access.value())
        return self.tree.access(id, auth, requested)

    def readlink(mut self, id: FileId, mut target: List[UInt8]) raises NfsError:
        if self.fail_readlink:
            raise NfsError(self.fail_readlink.value())
        self.tree.readlink(id, target)

    def read(
        mut self, id: FileId, offset: UInt64, count: Int, mut into: List[UInt8]
    ) raises NfsError:
        self.reads.append((offset, count))
        if self.fail_read:
            raise NfsError(self.fail_read.value())
        self.tree.read(id, offset, count - self.short_by, into)
        for _ in range(self.extra):
            into.append(0xEE)

    def readdir(
        mut self, dir: FileId, after: FileId, max_entries: Int, mut page: DirPage
    ) raises NfsError:
        self.pages.append((after.value, max_entries))
        if self.fail_readdir:
            raise NfsError(self.fail_readdir.value())
        self.tree.readdir(dir, after, max_entries, page)
        if self.never_end:
            page.end = False


# -----------------------------------------------------------------------------
# The tree.
# -----------------------------------------------------------------------------

comptime _TEN: UInt64 = 2
comptime _DIR: UInt64 = 3
comptime _LINK: UInt64 = 4
comptime _EMPTY: UInt64 = 5
comptime _FIVE: UInt64 = 6


def _server(rtmax: UInt32 = 1024 * 1024) raises -> NfsServer[_Faulty]:
    var tree = MemoryTree(uid=501, gid=20, time=NfsTime(1_800_000_000, 5))
    _ = tree.add_file(tree.root(), "ten", _blob(10))
    _ = tree.add_dir(tree.root(), "dir")
    _ = tree.add_symlink(tree.root(), "link", "ten")
    _ = tree.add_file(tree.root(), "empty", List[UInt8]())
    _ = tree.add_file(tree.root(), "five", _blob(5))
    return NfsServer(_Faulty(tree^), NfsConfig(rtmax=rtmax))


def _read(id: UInt64, offset: UInt64, count: UInt32) -> List[UInt8]:
    var args = _fh(id)
    _be64(args, offset)
    _be32(args, count)
    return _nfs(6, args)


struct _Read(Movable):
    var status: UInt32
    var attr: Optional[FileAttr]
    var count: UInt32
    var eof: Bool
    var data: List[UInt8]

    def __init__(out self, var body: _Dec) raises:
        self.status = body.u32()
        self.attr = body.post_op_attr()
        self.count = 0
        self.eof = False
        self.data = List[UInt8]()
        if self.status == 0:
            self.count = body.u32()
            var eof = body.u32()
            assert_true(eof <= 1, "eof is a boolean")
            self.eof = eof == 1
            self.data = body.opaque()
            assert_equal(Int(self.count), len(self.data), "the count is the data's length")
        assert_true(body.done(), "nothing after the results")


def _ok(mut server: NfsServer[_Faulty], id: UInt64, offset: UInt64, count: UInt32) raises -> _Read:
    var read = _Read(_reply(server, _read(id, offset, count)))
    assert_equal(read.status, 0, "NFS3_OK")
    assert_true(Bool(read.attr), "with the file's attributes")
    return read^


# -----------------------------------------------------------------------------
# Tests.
# -----------------------------------------------------------------------------


def test_a_read_at_or_past_the_end_answers_no_bytes_and_eof() raises:
    var server = _server()
    var offsets: List[UInt64] = [10, 11, 1 << 40, UInt64.MAX]
    for offset in offsets:
        var read = _ok(server, _TEN, offset, 100)
        assert_equal(read.count, 0, String(offset))
        assert_true(read.eof, String(offset))
        assert_equal(read.attr.value().size, 10)
    assert_equal(len(server.fs.reads), 0, "the file system is not asked")


def test_a_read_that_runs_past_the_end_answers_the_bytes_to_the_end_and_eof() raises:
    var server = _server()
    var read = _ok(server, _TEN, 6, 100)
    assert_equal(read.count, 4)
    assert_true(read.eof)
    var whole = _blob(10)
    assert_equal(_to_hex(Span(read.data)), _to_hex(Span(whole)[6:10]))
    assert_equal(len(server.fs.reads), 1)
    assert_equal(server.fs.reads[0][0], 6, "asked from the offset")
    assert_equal(server.fs.reads[0][1], 4, "for the bytes before the end")


def test_a_read_that_ends_at_the_end_is_eof_and_one_inside_is_not() raises:
    var server = _server()
    var whole = _blob(10)
    var to_end = _ok(server, _TEN, 0, 10)
    assert_equal(to_end.count, 10)
    assert_true(to_end.eof)
    assert_equal(_to_hex(Span(to_end.data)), _to_hex(Span(whole)))
    var inside = _ok(server, _TEN, 2, 3)
    assert_equal(inside.count, 3)
    assert_false(inside.eof)
    assert_equal(_to_hex(Span(inside.data)), _to_hex(Span(whole)[2:5]))
    var one_short = _ok(server, _TEN, 0, 9)
    assert_false(one_short.eof, "one byte before the end is not the end")


def test_a_read_of_no_bytes_inside_the_file_answers_none_and_is_not_eof() raises:
    var server = _server()
    var read = _ok(server, _TEN, 3, 0)
    assert_equal(read.count, 0)
    assert_false(read.eof)
    assert_equal(len(server.fs.reads), 0)


def test_an_empty_file_is_eof_at_once() raises:
    var server = _server()
    var read = _ok(server, _EMPTY, 0, 4096)
    assert_equal(read.count, 0)
    assert_true(read.eof)


def test_a_read_is_cut_at_rtmax_and_the_cut_read_is_not_eof() raises:
    var server = _server(rtmax=4)
    var read = _ok(server, _TEN, 0, 100)
    assert_equal(read.count, 4)
    assert_false(read.eof)
    assert_equal(server.fs.reads[0][1], 4)
    var last = _ok(server, _TEN, 8, 100)
    assert_equal(last.count, 2, "the rest is under rtmax")
    assert_true(last.eof)


def test_an_odd_length_is_padded_with_zeros() raises:
    var server = _server()
    var out = List[UInt8]()
    assert_true(server.answer(Span(_read(_FIVE, 0, 100)), out))
    # header 24, status 4, attributes 4 + 84, count 4, eof 4, length 4, five
    # bytes and three of padding.
    assert_equal(len(out), 24 + 4 + 88 + 12 + 8)
    for i in range(len(out) - 3, len(out)):
        assert_equal(out[i], 0, "padding")
    var read = _Read(_Dec(out^, 24))
    assert_equal(read.count, 5)
    assert_true(read.eof)


def test_a_short_read_from_the_file_system_is_answered_short_and_not_eof() raises:
    var server = _server()
    server.fs.short_by = 3
    var read = _ok(server, _TEN, 0, 10)
    assert_equal(read.count, 7)
    assert_false(read.eof)


def test_bytes_past_the_count_are_not_sent() raises:
    var server = _server()
    server.fs.extra = 5
    var read = _ok(server, _TEN, 4, 2)
    assert_equal(read.count, 2)
    assert_false(read.eof)
    assert_equal(_to_hex(Span(read.data)), _to_hex(Span(_blob(10))[4:6]))


def test_a_directory_is_isdir_and_a_link_inval_with_their_attributes() raises:
    var server = _server()
    var dir = _Read(_reply(server, _read(_DIR, 0, 10)))
    assert_equal(dir.status, NfsStatus.ISDIR.value)
    assert_equal(dir.attr.value().kind, FileType.DIR)
    var link = _Read(_reply(server, _read(_LINK, 0, 10)))
    assert_equal(link.status, NfsStatus.INVAL.value)
    assert_equal(link.attr.value().kind, FileType.LNK)
    assert_equal(len(server.fs.reads), 0)


def test_a_handle_the_file_system_refuses_answers_its_status_with_no_attributes() raises:
    var server = _server()
    var short = List[UInt8]()
    _opaque(short, Span(_handle(2))[0:4])
    _be64(short, 0)
    _be32(short, 10)
    var bad = _Read(_reply(server, _nfs(6, short)))
    assert_equal(bad.status, NfsStatus.BADHANDLE.value)
    assert_false(Bool(bad.attr))
    var stale = _Read(_reply(server, _read(99, 0, 10)))
    assert_equal(stale.status, NfsStatus.STALE.value)
    assert_false(Bool(stale.attr))


def test_attributes_that_cannot_be_had_answer_that_error_and_nothing_is_read() raises:
    var server = _server()
    server.fs.fail_getattr = NfsStatus.IO
    var read = _Read(_reply(server, _read(_TEN, 0, 10)))
    assert_equal(read.status, NfsStatus.IO.value)
    assert_false(Bool(read.attr))
    assert_equal(len(server.fs.reads), 0)


def test_a_read_the_file_system_fails_answers_its_status_and_the_attributes() raises:
    var server = _server()
    server.fs.fail_read = NfsStatus.JUKEBOX
    var read = _Read(_reply(server, _read(_TEN, 0, 10)))
    assert_equal(read.status, NfsStatus.JUKEBOX.value)
    assert_equal(read.attr.value().fileid, FileId(_TEN))
    assert_equal(len(server.fs.reads), 1)


def test_a_handle_over_64_bytes_and_a_call_cut_short_are_garbage_args() raises:
    var server = _server()
    var long = List[UInt8]()
    var bytes = List[UInt8]()
    for _ in range(65):
        bytes.append(1)
    _opaque(long, Span(bytes))
    _be64(long, 0)
    _be32(long, 10)
    assert_true(_reply(server, _nfs(6, long), accept=4).done())
    var cut = _fh(_TEN)
    _be64(cut, 0)
    assert_true(_reply(server, _nfs(6, cut), accept=4).done())
    var exactly = List[UInt8]()
    var sixty_four = List[UInt8]()
    for _ in range(64):
        sixty_four.append(1)
    _opaque(exactly, Span(sixty_four))
    _be64(exactly, 0)
    _be32(exactly, 10)
    var answered = _Read(_reply(server, _nfs(6, exactly)))
    assert_equal(answered.status, NfsStatus.BADHANDLE.value, "64 bytes are read")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
