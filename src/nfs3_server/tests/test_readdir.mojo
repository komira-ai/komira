# =============================================================================
# nfs3_server/tests/test_readdir.mojo — READDIR and READDIRPLUS pages.
# =============================================================================
#
# Over a directory of six files behind `_Faulty`. Each test holds that:
#   * READDIR lists every entry with its number and cookie, after the
#     directory's attributes and its mtime as the cookie verifier, and the
#     page of the whole directory is the end;
#   * READDIR resumes after its cookie, as READDIRPLUS does;
#   * pages bounded by count, maxcount or dircount list every entry once,
#     in order, each reply within its maxcount;
#   * the file system is asked for count / 16 entries, at least one and at
#     most `max_dir_page`, after the cookie's entry;
#   * a page the file system ends early is not the end, and one cut by a
#     size is not the end even when the file system says it is;
#   * a size into which not even one entry fits is NFS3ERR_TOOSMALL, while
#     an empty directory answers an empty page that is the end;
#   * a directory whose attributes cannot be had answers no attributes and
#     a verifier of zeros;
#   * a cookie the file system refuses, a handle it refuses, and a file that
#     is not a directory answer their status;
#   * READDIRPLUS gives each entry its attributes and handle;
#   * arguments cut short are GARBAGE_ARGS.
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
# The tree: the root holds `d` (2), whose entries are files 3 to 8, and
# `empty` (9), an empty directory, and `f` (10), a file.
# -----------------------------------------------------------------------------

comptime _D: UInt64 = 2
comptime _EMPTY_DIR: UInt64 = 9
comptime _FILE: UInt64 = 10


def _names() -> List[String]:
    return ["a", "bb", "ccc", "dddd", "eeeee", "ffffff"]


def _server(max_dir_page: Int = 4096) raises -> NfsServer[_Faulty]:
    var tree = MemoryTree(uid=501, gid=20, time=NfsTime(1_800_000_000, 123_456_789))
    var d = tree.add_dir(tree.root(), "d")
    for name in _names():
        _ = tree.add_file(d, name, _blob(3))
    _ = tree.add_dir(tree.root(), "empty")
    _ = tree.add_file(tree.root(), "f", _blob(1))
    return NfsServer(_Faulty(tree^), NfsConfig(max_dir_page=max_dir_page))


def _args(dir: UInt64, cookie: UInt64, plus: Bool, dircount: UInt32, maxcount: UInt32) -> List[UInt8]:
    var args = _fh(dir)
    _be64(args, cookie)
    _be64(args, 0xDEAD_BEEF)  # a verifier the server does not check
    if plus:
        _be32(args, dircount)
    _be32(args, maxcount)
    return args^


struct _Listing(Movable):
    var status: UInt32
    var dir_attr: Optional[FileAttr]
    var verifier: UInt64
    var names: List[String]
    var cookies: List[UInt64]
    var end: Bool
    var length: Int
    """The reply's bytes, its RPC header included."""

    def __init__(out self, var reply: List[UInt8], plus: Bool) raises:
        self.length = len(reply)
        var body = _Dec(reply^, 24)
        self.status = body.u32()
        self.dir_attr = body.post_op_attr()
        self.verifier = 0
        self.names = List[String]()
        self.cookies = List[UInt64]()
        self.end = False
        if self.status == 0:
            self.verifier = body.u64()
            while True:
                var more = body.u32()
                assert_true(more <= 1, "value_follows is a boolean")
                if more == 0:
                    break
                var fileid = body.u64()
                self.names.append(String(unsafe_from_utf8=Span(body.opaque())))
                var cookie = body.u64()
                assert_equal(cookie, fileid, "an entry's cookie is its number")
                if plus:
                    var attr = body.post_op_attr()
                    assert_equal(attr.value().fileid, FileId(fileid))
                    assert_equal(body.u32(), 1, "a handle follows")
                    assert_equal(_to_hex(Span(body.opaque())), _to_hex(Span(_handle(fileid))))
                self.cookies.append(cookie)
            var eof = body.u32()
            assert_true(eof <= 1, "eof is a boolean")
            self.end = eof == 1
        assert_true(body.done(), "nothing after the results")


def _list(
    mut server: NfsServer[_Faulty],
    dir: UInt64,
    cookie: UInt64,
    plus: Bool,
    dircount: UInt32,
    maxcount: UInt32,
) raises -> _Listing:
    var proc = UInt32(16)
    if plus:
        proc = 17
    var out = List[UInt8]()
    assert_true(server.answer(Span(_nfs(proc, _args(dir, cookie, plus, dircount, maxcount))), out))
    assert_equal(_reply_header_status(out), 0, "SUCCESS")
    return _Listing(out^, plus)


def _reply_header_status(reply: List[UInt8]) raises -> UInt32:
    var head = _Dec(reply.copy())
    assert_equal(head.u32(), _XID)
    _ = head.u32()
    _ = head.u32()
    _ = head.u32()
    _ = head.u32()
    return head.u32()


def _walk(
    mut server: NfsServer[_Faulty], plus: Bool, dircount: UInt32, maxcount: UInt32
) raises -> Tuple[List[String], Int]:
    """Every entry of `d` page by page, and the pages it took."""
    var seen = List[String]()
    var cookie = UInt64(0)
    var pages = 0
    while True:
        var page = _list(server, _D, cookie, plus, dircount, maxcount)
        assert_equal(page.status, 0)
        assert_true(len(page.names) > 0, "every page lists an entry")
        assert_true(page.length <= Int(maxcount), "within maxcount")
        for name in page.names:
            seen.append(name)
        cookie = page.cookies[len(page.cookies) - 1]
        pages += 1
        if page.end:
            break
        assert_true(pages < 100, "the listing ends")
    return (seen^, pages)


def _assert_all(seen: List[String]) raises:
    var names = _names()
    assert_equal(len(seen), len(names))
    for i in range(len(names)):
        assert_equal(seen[i], names[i])


# -----------------------------------------------------------------------------
# Tests.
# -----------------------------------------------------------------------------


def test_readdir_lists_every_entry_after_the_attributes_and_the_mtime_verifier() raises:
    var server = _server()
    var page = _list(server, _D, 0, False, 0, 65_536)
    assert_equal(page.status, 0)
    assert_equal(page.dir_attr.value().fileid, FileId(_D))
    assert_equal(page.verifier, (UInt64(1_800_000_000) << 32) | 123_456_789)
    _assert_all(page.names)
    var cookies: List[UInt64] = [3, 4, 5, 6, 7, 8]
    for i in range(len(cookies)):
        assert_equal(page.cookies[i], cookies[i])
    assert_true(page.end)


def test_readdir_resumes_after_its_cookie() raises:
    var server = _server()
    var page = _list(server, _D, 5, False, 0, 65_536)
    assert_equal(len(page.names), 3)
    assert_equal(page.names[0], "dddd")
    assert_true(page.end)
    assert_equal(server.fs.pages[0][0], 5, "asked after the cookie's entry")
    var plus = _list(server, _D, 7, True, 65_536, 65_536)
    assert_equal(len(plus.names), 1)
    assert_equal(plus.names[0], "ffffff")
    assert_true(plus.end)


def test_pages_bounded_by_a_size_list_every_entry_once_and_in_order() raises:
    # A READDIR entry here is 28 or 32 bytes, so 128 + 124 (the header, the
    # status, the attributes and the verifier) + 60 leaves room for two.
    var server = _server()
    var small = _walk(server, False, 0, 128 + 124 + 60)
    _assert_all(small[0])
    assert_true(small[1] >= 3)
    # READDIRPLUS entries here are 132 or 136 bytes: maxcount 400 holds one.
    var by_max = _walk(server, True, 65_536, 400)
    _assert_all(by_max[0])
    assert_equal(by_max[1], 6, "one entry a page")
    # dircount 48: 3 entries asked; each counts 8 + 4 + 8 and its name.
    var by_dir = _walk(server, True, 48, 65_536)
    _assert_all(by_dir[0])
    assert_true(by_dir[1] >= 3)


def test_the_file_system_is_asked_for_count_over_16_entries_bounded() raises:
    var server = _server(max_dir_page=4)
    _ = _list(server, _D, 0, False, 0, 32)  # 2 entries asked; none fit 32 - 128
    _ = _list(server, _D, 0, False, 0, 8)  # less than 16 asks for one
    _ = _list(server, _D, 0, False, 0, 65_536)  # 4096 asked, held to 4
    _ = _list(server, _D, 0, True, 80, 65_536)  # READDIRPLUS by dircount: 5, held to 4
    _ = _list(server, _D, 4, True, 0, 65_536)  # no dircount still asks for one
    var afters: List[UInt64] = [0, 0, 0, 0, 4]
    var asked: List[Int] = [2, 1, 4, 4, 1]
    assert_equal(len(server.fs.pages), len(afters))
    for i in range(len(afters)):
        assert_equal(server.fs.pages[i][0], afters[i], String(i))
        assert_equal(server.fs.pages[i][1], asked[i], String(i))


def test_a_page_the_file_system_ends_early_is_not_the_end() raises:
    var server = _server(max_dir_page=2)
    var page = _list(server, _D, 0, False, 0, 65_536)
    assert_equal(len(page.names), 2)
    assert_false(page.end)
    var walked = _walk(server, False, 0, 65_536)
    _assert_all(walked[0])
    assert_equal(walked[1], 3)


def test_a_page_cut_by_a_size_is_not_the_end_though_the_file_system_says_so() raises:
    var server = _server()
    var page = _list(server, _D, 0, True, 65_536, 400)
    assert_equal(len(page.names), 1)
    assert_false(page.end, "five entries were left out")
    var by_dir = _list(server, _D, 0, True, 48, 65_536)
    assert_true(len(by_dir.names) < 3)
    assert_false(by_dir.end)


def test_a_size_too_small_for_one_entry_is_toosmall_and_an_empty_directory_is_the_end() raises:
    var server = _server()
    var plus: List[Bool] = [False, True, True]
    var dircounts: List[UInt32] = [0, 65_536, 16]
    var maxcounts: List[UInt32] = [200, 300, 65_536]
    for i in range(len(plus)):
        var page = _list(server, _D, 0, plus[i], dircounts[i], maxcounts[i])
        assert_equal(page.status, NfsStatus.TOOSMALL.value)
        assert_equal(page.dir_attr.value().fileid, FileId(_D), "with the directory's attributes")
    var empty = _list(server, _EMPTY_DIR, 0, True, 16, 65_536)
    assert_equal(empty.status, 0)
    assert_equal(len(empty.names), 0)
    assert_true(empty.end)


def test_a_directory_without_attributes_answers_none_and_a_zero_verifier() raises:
    var server = _server()
    server.fs.fail_getattr = NfsStatus.IO
    var page = _list(server, _D, 0, False, 0, 65_536)
    assert_equal(page.status, 0)
    assert_false(Bool(page.dir_attr))
    assert_equal(page.verifier, 0)
    _assert_all(page.names)
    var plus = _list(server, _D, 0, True, 65_536, 65_536)
    assert_equal(plus.status, 0)
    assert_false(Bool(plus.dir_attr))


def test_a_refused_cookie_handle_or_file_answers_its_status() raises:
    var server = _server()
    var cookie = _list(server, _D, 99, False, 0, 65_536)
    assert_equal(cookie.status, NfsStatus.BAD_COOKIE.value)
    assert_equal(cookie.dir_attr.value().fileid, FileId(_D))
    var not_dir = _list(server, _FILE, 0, True, 65_536, 65_536)
    assert_equal(not_dir.status, NfsStatus.NOTDIR.value)
    var stale = _list(server, 77, 0, False, 0, 65_536)
    assert_equal(stale.status, NfsStatus.STALE.value)
    assert_false(Bool(stale.dir_attr))
    server.fs.fail_readdir = NfsStatus.IO
    var failed = _list(server, _D, 0, True, 65_536, 65_536)
    assert_equal(failed.status, NfsStatus.IO.value)


def test_arguments_cut_short_are_garbage_args() raises:
    var server = _server()
    var plus = _args(_D, 0, True, 512, 512)
    var cuts: List[Int] = [4, 16, 20, 28, 32]
    for cut in cuts:
        var args = List[UInt8]()
        for i in range(cut):
            args.append(plus[i])
        assert_true(_reply(server, _nfs(17, args), accept=4).done(), String(cut))
    var dir = _args(_D, 0, False, 0, 512)
    dir.resize(len(dir) - 4, 0)
    assert_true(_reply(server, _nfs(16, dir), accept=4).done())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
