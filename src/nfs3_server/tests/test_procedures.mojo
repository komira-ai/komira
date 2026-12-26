# =============================================================================
# nfs3_server/tests/test_procedures.mojo — the NFSv3 procedures other than
# READ and READDIR, each answered and each refused.
# =============================================================================
#
# Over a small tree behind `_Faulty`. Each test holds that:
#   * NULL answers nothing, and is answered even when calls are refused;
#   * GETATTR answers the attributes; a handle the file system refuses and
#     attributes it cannot give answer their status and nothing else;
#   * LOOKUP answers the handle and the attributes of the file and of the
#     directory, `.` and `..` included; a missing name answers NOENT with
#     the directory's attributes, and either attributes are left out when
#     they cannot be had;
#   * ACCESS answers the bits the file system grants of those asked, with
#     the attributes; READLINK the target, and INVAL for a file that is not
#     a link; FSSTAT, FSINFO and PATHCONF their fixed answers, FSINFO those
#     of the config;
#   * a refused authorization answers its status and the empty failure body
#     of the procedure asked, for every procedure served (RENAME's is two
#     wcc_data); a procedure not served is PROC_UNAVAIL to every caller;
#   * every procedure that would change the tree is ROFS with an empty
#     wcc_data before its arguments are read; MKNOD, LINK, COMMIT and a
#     procedure past COMMIT are PROC_UNAVAIL;
#   * each procedure's arguments cut short are GARBAGE_ARGS, and a handle
#     each refuses answers its status and its empty body;
#   * a name longer than the call is GARBAGE_ARGS.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from nfs3_server import (
    ACCESS3_EXECUTE,
    ACCESS3_LOOKUP,
    ACCESS3_MODIFY,
    ACCESS3_READ,
    FSF3_HOMOGENEOUS,
    FSF3_SYMLINK,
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
# The tree: the root holds `d` (2), which holds `f` (3), and the link `l`
# (4) to `d/f`.
# -----------------------------------------------------------------------------

comptime _ROOT: UInt64 = 1
comptime _D: UInt64 = 2
comptime _F: UInt64 = 3
comptime _L: UInt64 = 4


def _server() raises -> NfsServer[_Faulty]:
    var tree = MemoryTree(uid=501, gid=20, time=NfsTime(1_800_000_000, 0))
    var d = tree.add_dir(tree.root(), "d")
    _ = tree.add_file(d, "f", _blob(7))
    _ = tree.add_symlink(tree.root(), "l", "d/f")
    var config = NfsConfig(rtmax=65_536, rtpref=32_768, dtpref=8192, time_delta=NfsTime(0, 1000))
    return NfsServer(_Faulty(tree^), config^)


def _lookup(dir: UInt64, name: String) -> List[UInt8]:
    var args = _fh(dir)
    _opaque(args, name.as_bytes())
    return _nfs(3, args)


def _ok(mut server: NfsServer[_Faulty], record: List[UInt8]) raises -> _Dec:
    var body = _reply(server, record)
    assert_equal(body.u32(), 0, "NFS3_OK")
    return body^


def _failed(mut server: NfsServer[_Faulty], record: List[UInt8], status: NfsStatus) raises -> _Dec:
    var body = _reply(server, record)
    assert_equal(body.u32(), status.value, String(status))
    return body^


# -----------------------------------------------------------------------------
# Tests.
# -----------------------------------------------------------------------------


def test_null_answers_nothing_even_when_calls_are_refused() raises:
    var server = _server()
    assert_true(_reply(server, _nfs(0, List[UInt8]())).done())
    server.fs.refuse = NfsStatus.ACCES
    assert_true(_reply(server, _nfs(0, List[UInt8](), user=False)).done())


def test_getattr_answers_the_attributes_or_only_the_status() raises:
    var server = _server()
    var body = _ok(server, _nfs(1, _fh(_F)))
    var attr = body.attr()
    assert_true(body.done())
    assert_equal(attr.kind, FileType.REG)
    assert_equal(attr.size, 7)
    assert_equal(attr.uid, 501)
    assert_true(_failed(server, _nfs(1, _fh(9)), NfsStatus.STALE).done())
    server.fs.fail_getattr = NfsStatus.IO
    assert_true(_failed(server, _nfs(1, _fh(_F)), NfsStatus.IO).done())


def test_lookup_answers_the_handle_and_both_attributes() raises:
    var server = _server()
    var dirs: List[UInt64] = [_ROOT, _D, _D, _D]
    var names: List[String] = ["d", "f", ".", ".."]
    var found: List[UInt64] = [_D, _F, _D, _ROOT]
    for i in range(len(names)):
        var body = _ok(server, _lookup(dirs[i], names[i]))
        assert_equal(_to_hex(Span(body.opaque())), _to_hex(Span(_handle(found[i]))), names[i])
        assert_equal(body.post_op_attr().value().fileid, FileId(found[i]))
        assert_equal(body.post_op_attr().value().fileid, FileId(dirs[i]))
        assert_true(body.done())


def test_lookup_of_a_missing_name_is_noent_with_the_directory_attributes() raises:
    var server = _server()
    var body = _failed(server, _lookup(_D, "g"), NfsStatus.NOENT)
    assert_equal(body.post_op_attr().value().fileid, FileId(_D))
    assert_true(body.done())
    var in_file = _failed(server, _lookup(_F, "g"), NfsStatus.NOTDIR)
    assert_equal(in_file.post_op_attr().value().fileid, FileId(_F))
    assert_true(in_file.done())


def test_lookup_leaves_out_attributes_it_cannot_have() raises:
    var server = _server()
    server.fs.fail_getattr = NfsStatus.IO
    server.fs.fail_getattr_of = _F
    var found = _ok(server, _lookup(_D, "f"))
    _ = found.opaque()
    assert_false(Bool(found.post_op_attr()), "no attributes of the file")
    assert_equal(found.post_op_attr().value().fileid, FileId(_D))
    server.fs.fail_getattr_of = _D
    var dir = _ok(server, _lookup(_D, "f"))
    _ = dir.opaque()
    assert_equal(dir.post_op_attr().value().fileid, FileId(_F))
    assert_false(Bool(dir.post_op_attr()), "no attributes of the directory")
    var missing = _failed(server, _lookup(_D, "g"), NfsStatus.NOENT)
    assert_false(Bool(missing.post_op_attr()))
    assert_true(missing.done())


def test_access_answers_the_granted_bits_with_the_attributes() raises:
    var server = _server()
    var args = _fh(_F)
    _be32(args, ACCESS3_READ | ACCESS3_MODIFY | ACCESS3_EXECUTE)
    var body = _ok(server, _nfs(4, args))
    assert_equal(body.post_op_attr().value().fileid, FileId(_F))
    assert_equal(body.u32(), ACCESS3_READ, "of those asked, what the tree grants")
    assert_true(body.done())
    var dir = _fh(_D)
    _be32(dir, ACCESS3_LOOKUP)
    var looked = _ok(server, _nfs(4, dir))
    _ = looked.post_op_attr()
    assert_equal(looked.u32(), ACCESS3_LOOKUP)
    server.fs.fail_access = NfsStatus.SERVERFAULT
    var failed = _failed(server, _nfs(4, args), NfsStatus.SERVERFAULT)
    assert_equal(failed.post_op_attr().value().fileid, FileId(_F))
    assert_true(failed.done())
    server.fs.fail_getattr = NfsStatus.IO
    var bare = _failed(server, _nfs(4, args), NfsStatus.SERVERFAULT)
    assert_false(Bool(bare.post_op_attr()))
    server.fs.fail_access = None
    var plain = _ok(server, _nfs(4, args))
    assert_false(Bool(plain.post_op_attr()))
    assert_equal(plain.u32(), ACCESS3_READ)


def test_readlink_answers_the_target_or_inval() raises:
    var server = _server()
    var body = _ok(server, _nfs(5, _fh(_L)))
    assert_equal(body.post_op_attr().value().kind, FileType.LNK)
    assert_equal(String(unsafe_from_utf8=Span(body.opaque())), "d/f")
    assert_true(body.done())
    var file = _failed(server, _nfs(5, _fh(_F)), NfsStatus.INVAL)
    assert_equal(file.post_op_attr().value().fileid, FileId(_F))
    assert_true(file.done())
    server.fs.fail_readlink = NfsStatus.IO
    var failed = _failed(server, _nfs(5, _fh(_L)), NfsStatus.IO)
    assert_equal(failed.post_op_attr().value().fileid, FileId(_L))
    server.fs.fail_getattr = NfsStatus.JUKEBOX
    var no_attr = _failed(server, _nfs(5, _fh(_L)), NfsStatus.JUKEBOX)
    assert_false(Bool(no_attr.post_op_attr()))
    assert_true(no_attr.done())


def test_fsstat_answers_its_fixed_sizes() raises:
    var server = _server()
    var body = _ok(server, _nfs(18, _fh(_ROOT)))
    assert_equal(body.post_op_attr().value().fileid, FileId(_ROOT))
    comptime TIB: UInt64 = 1 << 40
    comptime GI: UInt64 = 1 << 30
    var expect: List[UInt64] = [TIB, TIB, TIB, GI, GI, GI]
    for value in expect:
        assert_equal(body.u64(), value)
    assert_equal(body.u32(), UInt32.MAX, "invarsec")
    assert_true(body.done())
    server.fs.fail_getattr = NfsStatus.IO
    var bare = _ok(server, _nfs(18, _fh(_ROOT)))
    assert_false(Bool(bare.post_op_attr()))


def test_fsinfo_answers_the_config() raises:
    var server = _server()
    var body = _ok(server, _nfs(19, _fh(_ROOT)))
    assert_equal(body.post_op_attr().value().fileid, FileId(_ROOT))
    var words: List[UInt32] = [65_536, 32_768, 4096, 0, 0, 0, 8192]
    for word in words:
        assert_equal(body.u32(), word)
    assert_equal(body.u64(), UInt64.MAX >> 1, "maxfilesize")
    assert_equal(body.u32(), 0, "time_delta seconds")
    assert_equal(body.u32(), 1000, "time_delta nanoseconds")
    assert_equal(body.u32(), FSF3_SYMLINK | FSF3_HOMOGENEOUS)
    assert_true(body.done())
    server.fs.fail_getattr = NfsStatus.IO
    var bare = _ok(server, _nfs(19, _fh(_ROOT)))
    assert_false(Bool(bare.post_op_attr()))


def test_pathconf_answers_its_fixed_limits() raises:
    var server = _server()
    var body = _ok(server, _nfs(20, _fh(_D)))
    assert_equal(body.post_op_attr().value().fileid, FileId(_D))
    var words: List[UInt32] = [0, 32768, 1, 1, 0, 1]
    for word in words:
        assert_equal(body.u32(), word)
    assert_true(body.done())
    server.fs.fail_getattr = NfsStatus.IO
    var bare = _ok(server, _nfs(20, _fh(_D)))
    assert_false(Bool(bare.post_op_attr()))


def test_a_refused_authorization_answers_each_procedures_empty_failure_body() raises:
    var server = _server()
    server.fs.refuse = NfsStatus.PERM
    # Each served procedure and the zero words after its status.
    var procs: List[UInt32] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12, 13, 14, 16, 17, 18, 19, 20]
    var words: List[Int] = [0, 2, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 4, 1, 1, 1, 1, 1]
    for i in range(len(procs)):
        var body = _failed(server, _nfs(procs[i], List[UInt8](), user=False), NfsStatus.PERM)
        for _ in range(words[i]):
            assert_equal(body.u32(), 0, String(procs[i]))
        assert_true(body.done(), String(procs[i]))
    # A procedure the server does not answer is unavailable to every caller.
    var unavailable: List[UInt32] = [11, 15, 21, 22]
    for proc in unavailable:
        assert_true(_reply(server, _nfs(proc, List[UInt8](), user=False), accept=3).done(), String(proc))


def test_changes_are_rofs_before_their_arguments_are_read_and_the_rest_unavailable() raises:
    var server = _server()
    var changes: List[UInt32] = [2, 7, 8, 9, 10, 12, 13, 14]
    for proc in changes:
        var body = _failed(server, _nfs(proc, List[UInt8]()), NfsStatus.ROFS)
        var wcc = 1
        if proc == 14:
            wcc = 2  # RENAME: the source and the target directory
        for _ in range(wcc):
            assert_equal(body.u32(), 0, "no attributes before")
            assert_equal(body.u32(), 0, "none after")
        assert_true(body.done(), String(proc))
    var unavailable: List[UInt32] = [11, 15, 21, 22, 1000]
    for proc in unavailable:
        assert_true(_reply(server, _nfs(proc, _fh(_F)), accept=3).done(), String(proc))


def test_arguments_cut_short_are_garbage_args_and_a_refused_handle_its_status() raises:
    var server = _server()
    var procs: List[UInt32] = [1, 3, 4, 5, 18, 19, 20]
    for proc in procs:
        assert_true(_reply(server, _nfs(proc, List[UInt8]()), accept=4).done(), String(proc))
    var no_name = _fh(_D)
    assert_true(_reply(server, _nfs(3, no_name), accept=4).done(), "LOOKUP without its name")
    assert_true(_reply(server, _nfs(4, _fh(_D)), accept=4).done(), "ACCESS without its bits")
    var long_name = _fh(_D)
    _be32(long_name, 1000)
    assert_true(_reply(server, _nfs(3, long_name), accept=4).done(), "a name past the call")
    # A refused handle: GETATTR answers the status alone; the others a
    # post_op_attr after it.
    var refused: List[UInt32] = [1, 3, 4, 5, 18, 19, 20]
    var empty_words: List[Int] = [0, 1, 1, 1, 1, 1, 1]
    for i in range(len(refused)):
        var args = _fh(42)
        if refused[i] == 3:
            _opaque(args, "f".as_bytes())
        if refused[i] == 4:
            _be32(args, ACCESS3_READ)
        var body = _failed(server, _nfs(refused[i], args), NfsStatus.STALE)
        for _ in range(empty_words[i]):
            assert_equal(body.u32(), 0)
        assert_true(body.done(), String(refused[i]))
    server.fs.fail_id = NfsStatus.BADHANDLE
    assert_true(_failed(server, _nfs(1, _fh(_F)), NfsStatus.BADHANDLE).done())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
