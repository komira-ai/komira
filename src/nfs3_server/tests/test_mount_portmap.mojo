# =============================================================================
# nfs3_server/tests/test_mount_portmap.mojo — MOUNT version 3 and the
# portmapper's GETPORT.
# =============================================================================
#
# Over a tree whose root holds `trees/t1` and the file `f`, behind
# `_Faulty`. Each test holds that:
#   * MNT of the export answers the root's handle and the flavours AUTH_NONE
#     and AUTH_SYS; MNT of a path below it answers that directory's handle,
#     slashes, empty components and white space at the ends ignored;
#   * MNT of a path outside the export, of one that only starts with its
#     name, of a missing file, and through a file answers MNT3ERR_NOENT and
#     nothing else; an export written with slashes at either end is the
#     same export;
#   * UMNT and UMNTALL answer nothing, EXPORT the one export with no groups,
#     and DUMP and an unknown procedure PROC_UNAVAIL; another MOUNT version
#     is PROG_MISMATCH 3 to 3;
#   * GETPORT answers the server's port for NFS 3 and MOUNT 3 over TCP and
#     0 for any other program, version or protocol; NULL answers nothing,
#     another procedure PROC_UNAVAIL, another version PROG_MISMATCH 2 to 2;
#   * a mount path over 1024 bytes and arguments cut short are GARBAGE_ARGS.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from nfs3_server import (
    IPPROTO_TCP,
    MOUNT_PROGRAM,
    MOUNT_VERSION,
    NFS_PROGRAM,
    NFS_VERSION,
    PORTMAP_PROGRAM,
    PORTMAP_VERSION,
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
# The tree: root 1, `trees` 2, `trees/t1` 3, `f` 4.
# -----------------------------------------------------------------------------


def _server(export: String = "/", port: UInt16 = 20_049) raises -> NfsServer[_Faulty]:
    var tree = MemoryTree()
    var trees = tree.add_dir(tree.root(), "trees")
    _ = tree.add_dir(trees, "t1")
    _ = tree.add_file(tree.root(), "f", _blob(1))
    return NfsServer(_Faulty(tree^), NfsConfig(port=port, export=export))


def _mnt(path: String) -> List[UInt8]:
    var args = List[UInt8]()
    _opaque(args, path.as_bytes())
    return _call(MOUNT_PROGRAM, MOUNT_VERSION, 1, args, user=False)


def _mounted(mut server: NfsServer[_Faulty], path: String) raises -> UInt64:
    """The file the mount of `path` names, after checking the flavours."""
    var body = _reply(server, _mnt(path))
    assert_equal(body.u32(), 0, "MNT3_OK for " + path)
    var handle = body.opaque()
    assert_equal(len(handle), 8)
    assert_equal(body.u32(), 2, "two flavours")
    assert_equal(body.u32(), 0, "AUTH_NONE")
    assert_equal(body.u32(), 1, "AUTH_SYS")
    assert_true(body.done())
    var id = UInt64(0)
    for byte in handle:
        id = (id << 8) | UInt64(byte)
    return id


def _refused(mut server: NfsServer[_Faulty], path: String) raises:
    var body = _reply(server, _mnt(path))
    assert_equal(body.u32(), 2, "MNT3ERR_NOENT for " + path)
    assert_true(body.done())


def _getport(prog: UInt32, vers: UInt32, prot: UInt32) -> List[UInt8]:
    var args = List[UInt8]()
    _be32(args, prog)
    _be32(args, vers)
    _be32(args, prot)
    _be32(args, 0)
    return _call(PORTMAP_PROGRAM, PORTMAP_VERSION, 3, args, user=False)


# -----------------------------------------------------------------------------
# Tests.
# -----------------------------------------------------------------------------


def test_mnt_of_the_export_and_below_it_answers_the_handle_and_flavours() raises:
    var server = _server()
    assert_equal(_mounted(server, "/"), 1)
    assert_equal(_mounted(server, "/trees"), 2)
    assert_equal(_mounted(server, "/trees/t1"), 3)
    assert_equal(_mounted(server, "//trees//t1//"), 3, "empty components")
    assert_equal(_mounted(server, "/ trees/t1 /"), 3, "spaces at the ends")
    assert_equal(_mounted(server, "/\ttrees/t1\r\n"), 3, "tab, return, newline")
    assert_equal(_mounted(server, "/\x0btrees/t1\x0c"), 3, "vertical tab, form feed")


def test_mnt_outside_the_export_or_of_a_missing_file_is_noent() raises:
    var server = _server(export="/export")
    assert_equal(_mounted(server, "/export"), 1)
    assert_equal(_mounted(server, "/export/"), 1)
    assert_equal(_mounted(server, "/export/trees/t1"), 3)
    _refused(server, "/other")
    _refused(server, "/exportx")
    _refused(server, "/exporu")
    _refused(server, "/other/export")
    _refused(server, "/exp")
    _refused(server, "")
    _refused(server, "/export/nope")
    _refused(server, "/export/f/x")
    var root = _server()
    _refused(root, "")
    _refused(root, "/trees/t2")
    _refused(root, "/\x01trees/t1")  # control bytes that are not white space
    _refused(root, "/\x0etrees/t1")


def test_an_export_with_slashes_at_either_end_is_the_same_export() raises:
    var cases: List[String] = ["export", "export/", "//export//"]
    for export in cases:
        var server = _server(export=export)
        assert_equal(_mounted(server, "/export/trees"), 2, export)
        var body = _reply(server, _call(MOUNT_PROGRAM, MOUNT_VERSION, 5, List[UInt8](), user=False))
        assert_equal(body.u32(), 1)
        assert_equal(String(unsafe_from_utf8=Span(body.opaque())), "/export")


def test_umnt_umntall_export_dump_and_versions() raises:
    var server = _server(export="/e")
    var path = List[UInt8]()
    _opaque(path, "/e".as_bytes())
    assert_true(_reply(server, _call(MOUNT_PROGRAM, 3, 0, List[UInt8](), user=False)).done(), "NULL")
    assert_true(_reply(server, _call(MOUNT_PROGRAM, 3, 3, path, user=False)).done(), "UMNT")
    assert_true(_reply(server, _call(MOUNT_PROGRAM, 3, 4, List[UInt8](), user=False)).done(), "UMNTALL")
    var exports = _reply(server, _call(MOUNT_PROGRAM, 3, 5, List[UInt8](), user=False))
    assert_equal(exports.u32(), 1, "an export")
    assert_equal(String(unsafe_from_utf8=Span(exports.opaque())), "/e")
    assert_equal(exports.u32(), 0, "no groups")
    assert_equal(exports.u32(), 0, "no other export")
    assert_true(exports.done())
    assert_true(_reply(server, _call(MOUNT_PROGRAM, 3, 2, List[UInt8](), user=False), accept=3).done(), "DUMP")
    assert_true(_reply(server, _call(MOUNT_PROGRAM, 3, 6, List[UInt8](), user=False), accept=3).done())
    var versions: List[UInt32] = [1, 2, 4]
    for vers in versions:
        var mismatch = _reply(server, _call(MOUNT_PROGRAM, vers, 1, path, user=False), accept=2)
        assert_equal(mismatch.u32(), 3, "low")
        assert_equal(mismatch.u32(), 3, "high")
        assert_true(mismatch.done())


def test_getport_answers_the_port_for_nfs3_and_mount3_over_tcp_only() raises:
    var server = _server(port=20_049)
    var served_progs: List[UInt32] = [NFS_PROGRAM, MOUNT_PROGRAM]
    var served_vers: List[UInt32] = [NFS_VERSION, MOUNT_VERSION]
    for i in range(len(served_progs)):
        var body = _reply(server, _getport(served_progs[i], served_vers[i], IPPROTO_TCP))
        assert_equal(body.u32(), 20_049)
        assert_true(body.done())
        var udp = _reply(server, _getport(served_progs[i], served_vers[i], 17))
        assert_equal(udp.u32(), 0, "UDP is not served")
    var progs: List[UInt32] = [NFS_PROGRAM, NFS_PROGRAM, MOUNT_PROGRAM, 100227, PORTMAP_PROGRAM]
    var vers: List[UInt32] = [2, 4, 1, 3, 2]
    for i in range(len(progs)):
        var body = _reply(server, _getport(progs[i], vers[i], IPPROTO_TCP))
        assert_equal(body.u32(), 0, String(progs[i]) + " " + String(vers[i]))
        assert_true(body.done())


def test_portmap_null_other_procedures_and_versions() raises:
    var server = _server()
    assert_true(_reply(server, _call(PORTMAP_PROGRAM, 2, 0, List[UInt8](), user=False)).done(), "NULL")
    var procs: List[UInt32] = [1, 2, 4, 5]
    for proc in procs:
        assert_true(_reply(server, _call(PORTMAP_PROGRAM, 2, proc, List[UInt8](), user=False), accept=3).done())
    var versions: List[UInt32] = [3, 4]
    for vers in versions:
        var mismatch = _reply(server, _call(PORTMAP_PROGRAM, vers, 3, List[UInt8](), user=False), accept=2)
        assert_equal(mismatch.u32(), 2)
        assert_equal(mismatch.u32(), 2)
        assert_true(mismatch.done())


def test_a_long_mount_path_and_arguments_cut_short_are_garbage_args() raises:
    var server = _server()
    var long = String()
    for _ in range(1025):
        long += "a"
    assert_true(_reply(server, _mnt(long), accept=4).done(), "1025 bytes")
    var most = String("/")
    for _ in range(1023):
        most += "a"
    _refused(server, most)
    assert_true(_reply(server, _call(MOUNT_PROGRAM, 3, 1, List[UInt8](), user=False), accept=4).done())
    assert_true(_reply(server, _call(MOUNT_PROGRAM, 3, 3, List[UInt8](), user=False), accept=4).done())
    var full = _getport(NFS_PROGRAM, NFS_VERSION, IPPROTO_TCP)
    for words in range(4):
        var args = List[UInt8]()
        _be32(args, NFS_PROGRAM)
        _be32(args, NFS_VERSION)
        _be32(args, IPPROTO_TCP)
        args.resize(words * 4, 0)
        assert_true(_reply(server, _call(PORTMAP_PROGRAM, 2, 3, args, user=False), accept=4).done(), String(words))
    var port = _reply(server, full)
    assert_equal(port.u32(), 20_049)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
