# =============================================================================
# nfs3_server/tests/test_wire_frames.mojo — the calls tierstore's NFS wire
# client writes for a mount and a build, answered over a MemoryTree in the
# shape of tierstore's sample tree.
# =============================================================================
#
# The frames are those `crates/tierstore/src/server/treefs/nfs/wire_client.rs`
# of komira-ai/tierstore (SHA-256
# 748453ba63b3a4af755e5b5666e51d9fa5d6c547d50b80a2ebca86254ea2ee35) writes:
# its `Client::send` record (one fragment, xid from 101 up, AUTH_SYS of stamp
# 7 and machine `test` with no groups, an AUTH_NONE verifier, version 3 for
# every program) around the arguments its tests encode with `Enc`, for the
# calls of `wire_tests.rs` (SHA-256
# 408870690e9ce46070f02b1893a91475535f48d67c427e907f661f0aab065ef0), with the
# handles this tree gives (eight bytes of the file number). `_Client` is a
# port of that client; the first test holds it to the frames, so the paging
# test, which needs cookies the replies give, sends what the client sends.
#
# The file system is the tree behind `_UserOnly`, which refuses a call that
# names no user as tierstore's `TreeNfs::authorize` does. Each test holds
# that:
#   * MNT of `/` answers the root's handle and AUTH_NONE and AUTH_SYS;
#     GETATTR, the LOOKUPs of `trees/<digest>/bin/tool`, a missing name
#     (NFS3ERR_NOENT with the directory's attributes), READ of a whole small
#     file (its ten bytes and eof) and of a piece of a large one (4096 bytes,
#     no eof), READLINK, ACCESS and FSINFO answer as the wire tests expect;
#   * a READ past the end answers no bytes and eof;
#   * READDIRPLUS lists every entry with its cookie, handle and attributes,
#     and pages bounded by maxcount and by dircount resume at the last
#     cookie without repeating or skipping an entry, each reply within
#     maxcount;
#   * every procedure that would change the tree is NFS3ERR_ROFS with an
#     empty wcc_data (RENAME two), and LINK is PROC_UNAVAIL;
#   * a call that names no user is NFS3ERR_ACCES with GETATTR's empty body;
#   * six replies are the bytes RFC 5531 and RFC 1813 give, word for word.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from nfs3_server import (
    ACCESS3_LOOKUP,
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
    RecordReader,
)

comptime _MOUNT: UInt32 = 100005
comptime _NFS: UInt32 = 100003
comptime _ME_UID = 1234
comptime _ME_GID = 20
comptime _DIGEST = "6f3c8a2e9d1b4f7a0c5e8b3d6a9f2c4e7b1d0a3f6c9e2b5d8a1f4c7e0b3d6a9f"

comptime _MNT_ROOT = (
    "80000048000000650000000000000002000186a5000000030000000100000001"
    + "0000001800000007000000047465737400000000000000000000000000000000"
    + "00000000000000012f000000"
)
comptime _GETATTR_ROOT = (
    "8000004c000000660000000000000002000186a3000000030000000100000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "00000000000000080000000000000001"
)
comptime _LOOKUP_TREES = (
    "80000058000000670000000000000002000186a3000000030000000300000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "00000000000000080000000000000001000000057472656573000000"
)
comptime _LOOKUP_TREE = (
    "80000090000000680000000000000002000186a3000000030000000300000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "0000000000000008000000000000000200000040366633633861326539643162"
    + "3466376130633565386233643661396632633465376231643061336636633965"
    + "3262356438613166346337653062336436613966"
)
comptime _LOOKUP_BIN = (
    "80000054000000690000000000000002000186a3000000030000000300000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "000000000000000800000000000000030000000362696e00"
)
comptime _LOOKUP_TOOL = (
    "800000540000006a0000000000000002000186a3000000030000000300000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "0000000000000008000000000000000500000004746f6f6c"
)
comptime _LOOKUP_NOPE = (
    "800000540000006b0000000000000002000186a3000000030000000300000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "00000000000000080000000000000003000000046e6f7065"
)
comptime _READ_TOOL = (
    "800000580000006c0000000000000002000186a3000000030000000600000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "0000000000000008000000000000000a000000000000000000000064"
)
comptime _READ_BIG = (
    "800000580000006d0000000000000002000186a3000000030000000600000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "0000000000000008000000000000000400000000000186a000001000"
)
comptime _READ_PAST_END = (
    "800000580000006e0000000000000002000186a3000000030000000600000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "0000000000000008000000000000000a000000000000000a00000064"
)
comptime _READLINK_LIB = (
    "8000004c0000006f0000000000000002000186a3000000030000000500000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "00000000000000080000000000000008"
)
comptime _ACCESS_BIN = (
    "80000050000000700000000000000002000186a3000000030000000400000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "000000000000000800000000000000050000003f"
)
comptime _FSINFO_ROOT = (
    "8000004c000000710000000000000002000186a3000000030000001300000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "00000000000000080000000000000001"
)
comptime _READDIRPLUS_TREE = (
    "80000064000000720000000000000002000186a3000000030000001100000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "0000000000000008000000000000000300000000000000000000000000000000"
    + "0000200000010000"
)
comptime _SETATTR_BIG = (
    "80000068000000730000000000000002000186a3000000030000000200000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "0000000000000008000000000000000400000000000000000000000000000000"
    + "000000000000000000000000"
)
comptime _WRITE_BIG = (
    "80000064000000740000000000000002000186a3000000030000000700000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "0000000000000008000000000000000400000000000000000000000100000000"
    + "0000000178000000"
)
comptime _CREATE_N = (
    "80000070000000750000000000000002000186a3000000030000000800000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "00000000000000080000000000000003000000016e0000000000000000000000"
    + "0000000000000000000000000000000000000000"
)
comptime _MKDIR_N = (
    "8000006c000000760000000000000002000186a3000000030000000900000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "00000000000000080000000000000003000000016e0000000000000000000000"
    + "00000000000000000000000000000000"
)
comptime _REMOVE_BIG = (
    "80000058000000770000000000000002000186a3000000030000000c00000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "00000000000000080000000000000003000000076269672e62696e00"
)
comptime _RMDIR_BIN = (
    "80000054000000780000000000000002000186a3000000030000000d00000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "000000000000000800000000000000030000000362696e00"
)
comptime _RENAME_LIB = (
    "80000068000000790000000000000002000186a3000000030000000e00000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "00000000000000080000000000000003000000036c6962000000000800000000"
    + "00000003000000046c696232"
)
comptime _SYMLINK_L = (
    "800000740000007a0000000000000002000186a3000000030000000a00000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "00000000000000080000000000000003000000016c0000000000000000000000"
    + "000000000000000000000000000000000000000174000000"
)
comptime _LINK_H = (
    "800000600000007b0000000000000002000186a3000000030000000f00000001"
    + "00000018000000070000000474657374000004d2000000140000000000000000"
    + "0000000000000008000000000000000400000008000000000000000300000001"
    + "68000000"
)
comptime _GETATTR_NO_USER = (
    "800000340000007c0000000000000002000186a3000000030000000100000000"
    + "000000000000000000000000000000080000000000000001"
)
comptime _GOLD_MNT_ROOT = (
    "0000006500000001000000000000000000000000000000000000000000000008"
    + "0000000000000001000000020000000000000001"
)
comptime _GOLD_GETATTR_ROOT = (
    "0000006600000001000000000000000000000000000000000000000000000002"
    + "000001c900000002000004d20000001400000000000010000000000000001000"
    + "0000000000000000000000000000000100000000000000016ab13b8000000000"
    + "6ab13b80000000006ab13b8000000000"
)
comptime _GOLD_LOOKUP_NOPE = (
    "0000006b00000001000000000000000000000000000000000000000200000001"
    + "00000002000001ed00000002000004d200000014000000000000100000000000"
    + "000010000000000000000000000000000000000100000000000000036ab13b80"
    + "000000006ab13b80000000006ab13b8000000000"
)
comptime _GOLD_READ_PAST_END = (
    "0000006e00000001000000000000000000000000000000000000000000000001"
    + "00000001000001a400000001000004d200000014000000000000000a00000000"
    + "0000000a00000000000000000000000000000001000000000000000a6ab13b80"
    + "000000006ab13b80000000006ab13b8000000000000000000000000100000000"
)
comptime _GOLD_SETATTR_BIG = (
    "0000007300000001000000000000000000000000000000000000001e00000000"
    + "00000000"
)
comptime _GOLD_LINK_H = (
    "0000007b0000000100000000000000000000000000000003"
)


# -----------------------------------------------------------------------------
# Bytes.
# -----------------------------------------------------------------------------


def _nibble(c: UInt8) -> Int:
    if c >= UInt8(ord("a")):
        return Int(c) - ord("a") + 10
    return Int(c) - ord("0")


def _hex(text: String) -> List[UInt8]:
    var chars = text.as_bytes()
    var out = List[UInt8](capacity=len(chars) // 2)
    for i in range(0, len(chars), 2):
        out.append(UInt8(_nibble(chars[i]) * 16 + _nibble(chars[i + 1])))
    return out^


def _to_hex(bytes: List[UInt8]) -> String:
    var digits = "0123456789abcdef".as_bytes()
    var out = List[UInt8](capacity=2 * len(bytes))
    for i in range(len(bytes)):
        out.append(digits[Int(bytes[i] >> 4)])
        out.append(digits[Int(bytes[i] & 0x0F)])
    return String(unsafe_from_utf8=Span(out))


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
    var out = List[UInt8]()
    _be64(out, id)
    return out^


def _fh(id: UInt64) -> List[UInt8]:
    """The handle of `id` as a call's argument (`nfs_fh3`)."""
    var out = List[UInt8]()
    _opaque(out, Span(_handle(id)))
    return out^


def _blob(n: Int) -> List[UInt8]:
    var out = List[UInt8](capacity=n)
    for i in range(n):
        out.append(UInt8((i * 31 + 7) % 251))
    return out^


# -----------------------------------------------------------------------------
# The client: a port of wire_client.rs's `Client::send`.
# -----------------------------------------------------------------------------


struct _Client(Movable):
    var xid: UInt32

    def __init__(out self):
        self.xid = 100

    def frame(
        mut self, program: UInt32, procedure: UInt32, user: Bool, uid: UInt32, gid: UInt32, args: List[UInt8]
    ) -> List[UInt8]:
        """The record `send` writes: AUTH_SYS of `uid` and `gid` when
        `user`, AUTH_NONE otherwise."""
        self.xid += 1
        var body = List[UInt8]()
        var flavor = UInt32(0)
        if user:
            flavor = 1
            _be32(body, 7)
            _opaque(body, "test".as_bytes())
            _be32(body, uid)
            _be32(body, gid)
            _be32(body, 0)
        var record = List[UInt8]()
        _be32(record, self.xid)
        _be32(record, 0)
        _be32(record, 2)
        _be32(record, program)
        _be32(record, 3)
        _be32(record, procedure)
        _be32(record, flavor)
        _opaque(record, Span(body))
        _be32(record, 0)
        _be32(record, 0)
        for i in range(len(args)):
            record.append(args[i])
        var out = List[UInt8]()
        _be32(out, 0x8000_0000 | UInt32(len(record)))
        for i in range(len(record)):
            out.append(record[i])
        return out^

    def me(mut self, procedure: UInt32, args: List[UInt8]) -> List[UInt8]:
        return self.frame(_NFS, procedure, True, _ME_UID, _ME_GID, args)


# -----------------------------------------------------------------------------
# The reply: a cursor over its words.
# -----------------------------------------------------------------------------


struct _Dec(Movable):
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
        var out = List[UInt8]()
        for i in range(n):
            out.append(self.data[self.at + i])
        self.at += (n + 3) // 4 * 4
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
        return FileAttr(kind, mode, nlink, uid, gid, size, used, major, minor, fsid, fileid, atime, mtime, ctime)

    def post_op_attr(mut self) raises -> Optional[FileAttr]:
        if self.u32() == 1:
            return self.attr()
        return None

    def done(self) -> Bool:
        return self.at == len(self.data)


# -----------------------------------------------------------------------------
# The tree and the server.
# -----------------------------------------------------------------------------


def _sample() raises -> MemoryTree:
    """tierstore's sample tree: `trees/<digest>/` holding `big.bin`, `bin/`
    (`cc`, `tool`), `empty.h`, `include/` and the link `lib` to `bin`."""
    var tree = MemoryTree(
        uid=_ME_UID, gid=_ME_GID, time=NfsTime(seconds=1_790_000_000, nseconds=0), root_mode=0o711
    )
    var trees = tree.add_dir(tree.root(), "trees")
    var top = tree.add_dir(trees, _DIGEST)
    _ = tree.add_file(top, "big.bin", _blob(300_000))
    var bin = tree.add_dir(top, "bin")
    _ = tree.add_file(top, "empty.h", List[UInt8]())
    _ = tree.add_dir(top, "include")
    _ = tree.add_symlink(top, "lib", "bin")
    _ = tree.add_file(bin, "cc", _blob(20), mode=0o755)
    _ = tree.add_file(bin, "tool", _blob(10))
    return tree^


struct _UserOnly(NfsFileSystem):
    """The tree, refusing a call that names no user as tierstore does."""

    var tree: MemoryTree

    def __init__(out self, var tree: MemoryTree):
        self.tree = tree^

    def root(self) -> FileId:
        return self.tree.root()

    def handle_of(self, id: FileId) -> List[UInt8]:
        return self.tree.handle_of(id)

    def id_of(self, handle: List[UInt8]) raises NfsError -> FileId:
        return self.tree.id_of(handle)

    def authorize(self, auth: Optional[AuthSys]) raises NfsError:
        if not auth:
            raise NfsError(NfsStatus.ACCES, "a call that names no user")

    def getattr(mut self, id: FileId) raises NfsError -> FileAttr:
        return self.tree.getattr(id)

    def lookup(mut self, dir: FileId, name: List[UInt8]) raises NfsError -> FileId:
        return self.tree.lookup(dir, name)

    def access(mut self, id: FileId, auth: Optional[AuthSys], requested: UInt32) raises NfsError -> UInt32:
        return self.tree.access(id, auth, requested)

    def readlink(mut self, id: FileId, mut target: List[UInt8]) raises NfsError:
        self.tree.readlink(id, target)

    def read(mut self, id: FileId, offset: UInt64, count: Int, mut into: List[UInt8]) raises NfsError:
        self.tree.read(id, offset, count, into)

    def readdir(mut self, dir: FileId, after: FileId, max_entries: Int, mut page: DirPage) raises NfsError:
        self.tree.readdir(dir, after, max_entries, page)


def _server() raises -> NfsServer[_UserOnly]:
    return NfsServer(_UserOnly(_sample()), NfsConfig())


def _answer(mut server: NfsServer[_UserOnly], frame: List[UInt8]) raises -> List[UInt8]:
    """The reply to the one record of `frame`, without its record mark."""
    var reader = RecordReader(1 << 20)
    assert_equal(reader.push(Span(frame)), len(frame))
    assert_true(reader.ready())
    var out = List[UInt8]()
    assert_true(server.answer(reader.record(), out))
    return out^


def _results(mut server: NfsServer[_UserOnly], frame: List[UInt8], accept: UInt32 = 0) raises -> _Dec:
    """The results of the reply to `frame`, after checking its header: the
    frame's xid, REPLY, MSG_ACCEPTED, the empty verifier, `accept`."""
    var reply = _Dec(_answer(server, frame))
    var call = _Dec(frame.copy(), 4)
    assert_equal(reply.u32(), call.u32(), "the reply answers the call")
    assert_equal(reply.u32(), 1, "it is a reply")
    assert_equal(reply.u32(), 0, "the call was accepted")
    assert_equal(reply.u32(), 0, "the verifier is AUTH_NONE")
    assert_equal(reply.u32(), 0, "and empty")
    assert_equal(reply.u32(), accept, "the accept status")
    return reply^


def _ok(mut server: NfsServer[_UserOnly], frame: List[UInt8]) raises -> _Dec:
    var body = _results(server, frame)
    assert_equal(body.u32(), NfsStatus.OK.value, "NFS3_OK")
    return body^


def _fixtures() -> List[String]:
    """Every fixture frame, in the order the client wrote them."""
    return [
        _MNT_ROOT,
        _GETATTR_ROOT,
        _LOOKUP_TREES,
        _LOOKUP_TREE,
        _LOOKUP_BIN,
        _LOOKUP_TOOL,
        _LOOKUP_NOPE,
        _READ_TOOL,
        _READ_BIG,
        _READ_PAST_END,
        _READLINK_LIB,
        _ACCESS_BIN,
        _FSINFO_ROOT,
        _READDIRPLUS_TREE,
        _SETATTR_BIG,
        _WRITE_BIG,
        _CREATE_N,
        _MKDIR_N,
        _REMOVE_BIG,
        _RMDIR_BIN,
        _RENAME_LIB,
        _SYMLINK_L,
        _LINK_H,
        _GETATTR_NO_USER,
    ]


def _void_sattr() -> List[UInt8]:
    var out = List[UInt8]()
    for _ in range(6):
        _be32(out, 0)
    return out^


def _dirop(dir: UInt64, name: String) -> List[UInt8]:
    var out = List[UInt8]()
    _opaque(out, Span(_handle(dir)))
    _opaque(out, name.as_bytes())
    return out^


# -----------------------------------------------------------------------------
# Tests.
# -----------------------------------------------------------------------------


def test_the_client_port_writes_the_fixture_frames() raises:
    var c = _Client()
    var frames = List[List[UInt8]]()
    var mount_path = List[UInt8]()
    _opaque(mount_path, "/".as_bytes())
    frames.append(c.frame(_MOUNT, 1, True, 0, 0, mount_path))
    frames.append(c.me(1, _fh(1)))
    frames.append(c.me(3, _dirop(1, "trees")))
    frames.append(c.me(3, _dirop(2, _DIGEST)))
    frames.append(c.me(3, _dirop(3, "bin")))
    frames.append(c.me(3, _dirop(5, "tool")))
    frames.append(c.me(3, _dirop(3, "nope")))
    var read_tool = _fh(10)
    _be64(read_tool, 0)
    _be32(read_tool, 100)
    frames.append(c.me(6, read_tool))
    var read_big = _fh(4)
    _be64(read_big, 100_000)
    _be32(read_big, 4096)
    frames.append(c.me(6, read_big))
    var past = _fh(10)
    _be64(past, 10)
    _be32(past, 100)
    frames.append(c.me(6, past))
    frames.append(c.me(5, _fh(8)))
    var access = _fh(5)
    _be32(access, 0x3F)
    frames.append(c.me(4, access))
    frames.append(c.me(19, _fh(1)))
    frames.append(c.me(17, _plus_args(0, 8192, 65_536)))
    var setattr = _fh(4)
    for b in _void_sattr():
        setattr.append(b)
    _be32(setattr, 0)
    frames.append(c.me(2, setattr))
    var write = _fh(4)
    _be64(write, 0)
    _be32(write, 1)
    _be32(write, 0)
    _opaque(write, "x".as_bytes())
    frames.append(c.me(7, write))
    var create = _dirop(3, "n")
    _be32(create, 0)
    for b in _void_sattr():
        create.append(b)
    frames.append(c.me(8, create))
    var mkdir = _dirop(3, "n")
    for b in _void_sattr():
        mkdir.append(b)
    frames.append(c.me(9, mkdir))
    frames.append(c.me(12, _dirop(3, "big.bin")))
    frames.append(c.me(13, _dirop(3, "bin")))
    var rename = _dirop(3, "lib")
    for b in _dirop(3, "lib2"):
        rename.append(b)
    frames.append(c.me(14, rename))
    var symlink = _dirop(3, "l")
    for b in _void_sattr():
        symlink.append(b)
    _opaque(symlink, "t".as_bytes())
    frames.append(c.me(10, symlink))
    var link = _fh(4)
    for b in _dirop(3, "h"):
        link.append(b)
    frames.append(c.me(15, link))
    frames.append(c.frame(_NFS, 1, False, 0, 0, _fh(1)))
    var fixtures = _fixtures()
    assert_equal(len(frames), len(fixtures))
    for i in range(len(fixtures)):
        assert_equal(_to_hex(frames[i]), fixtures[i], String(i))


def _plus_args(cookie: UInt64, dircount: UInt32, maxcount: UInt32) -> List[UInt8]:
    var out = _fh(3)
    _be64(out, cookie)
    _be64(out, 0)
    _be32(out, dircount)
    _be32(out, maxcount)
    return out^


def test_mount_then_lookup_then_read_a_file_as_a_mount_and_a_build_do() raises:
    var server = _server()
    var mnt = _ok(server, _hex(_MNT_ROOT))
    assert_equal(_to_hex(mnt.opaque()), _to_hex(_handle(1)), "the root's handle")
    assert_equal(mnt.u32(), 2, "two flavours")
    assert_equal(mnt.u32(), 0, "AUTH_NONE")
    assert_equal(mnt.u32(), 1, "AUTH_SYS")
    assert_true(mnt.done())

    var root_reply = _ok(server, _hex(_GETATTR_ROOT))
    var root = root_reply.attr()
    assert_equal(root.kind, FileType.DIR)
    assert_equal(root.mode, 0o711)
    assert_equal(root.uid, 1234)
    assert_equal(root.fileid, FileId(1))
    assert_equal(root.mtime, NfsTime(1_790_000_000, 0))

    var names: List[String] = [_LOOKUP_TREES, _LOOKUP_TREE, _LOOKUP_BIN, _LOOKUP_TOOL]
    var ids: List[UInt64] = [2, 3, 5, 10]
    for i in range(len(names)):
        var found = _ok(server, _hex(names[i]))
        assert_equal(_to_hex(found.opaque()), _to_hex(_handle(ids[i])))
        var attr = found.post_op_attr()
        assert_true(Bool(attr))
        assert_equal(attr.value().fileid, FileId(ids[i]))
        assert_true(Bool(found.post_op_attr()), "the directory's attributes")
        assert_true(found.done())

    var missing = _results(server, _hex(_LOOKUP_NOPE))
    assert_equal(missing.u32(), NfsStatus.NOENT.value, "NFS3ERR_NOENT")
    assert_equal(missing.post_op_attr().value().fileid, FileId(3))
    assert_true(missing.done())

    var small = _ok(server, _hex(_READ_TOOL))
    assert_equal(small.post_op_attr().value().size, 10)
    assert_equal(small.u32(), 10, "ten bytes")
    assert_equal(small.u32(), 1, "end of file")
    assert_equal(_to_hex(small.opaque()), _to_hex(_blob(10)))
    assert_true(small.done())

    var piece = _ok(server, _hex(_READ_BIG))
    _ = piece.post_op_attr()
    assert_equal(piece.u32(), 4096)
    assert_equal(piece.u32(), 0, "not the end")
    var want = _blob(300_000)
    var data = piece.opaque()
    assert_equal(len(data), 4096)
    for i in range(4096):
        assert_equal(data[i], want[100_000 + i])
    assert_true(piece.done())

    var link = _ok(server, _hex(_READLINK_LIB))
    assert_equal(link.post_op_attr().value().kind, FileType.LNK)
    assert_equal(String(unsafe_from_utf8=Span(link.opaque())), "bin")
    assert_true(link.done())

    var access = _ok(server, _hex(_ACCESS_BIN))
    _ = access.post_op_attr()
    assert_equal(access.u32(), ACCESS3_READ | ACCESS3_LOOKUP)
    assert_true(access.done())

    var info = _ok(server, _hex(_FSINFO_ROOT))
    assert_equal(info.post_op_attr().value().fileid, FileId(1))
    assert_equal(info.u32(), 1024 * 1024, "rtmax")
    for _ in range(6):
        _ = info.u32()
    _ = info.u64()
    _ = info.u64()
    assert_equal(info.u32(), FSF3_SYMLINK | FSF3_HOMOGENEOUS)
    assert_true(info.done())


def test_a_read_past_the_end_answers_no_bytes_and_eof() raises:
    var server = _server()
    var c = _Client()
    c.xid = 109
    var past = _fh(10)
    _be64(past, 10)
    _be32(past, 100)
    var frame = c.me(6, past)
    assert_equal(_to_hex(frame), _READ_PAST_END)
    var body = _ok(server, frame)
    assert_equal(body.post_op_attr().value().size, 10)
    assert_equal(body.u32(), 0, "no bytes")
    assert_equal(body.u32(), 1, "eof")
    assert_equal(len(body.opaque()), 0)
    assert_true(body.done())


def _page(
    mut server: NfsServer[_UserOnly], mut c: _Client, cookie: UInt64, dircount: UInt32, maxcount: UInt32
) raises -> Tuple[List[String], List[UInt64], Bool, Int]:
    """One READDIRPLUS page of the tree's top directory: the names, the
    cookies, whether it is the last, and the bytes of the reply after its
    accept status."""
    var reply = _answer(server, c.me(17, _plus_args(cookie, dircount, maxcount)))
    var length = len(reply) - 24
    var body = _Dec(reply^, 24)
    assert_equal(body.u32(), 0)
    _ = body.post_op_attr()
    _ = body.u64()
    var names = List[String]()
    var cookies = List[UInt64]()
    while body.u32() == 1:
        var fileid = body.u64()
        names.append(String(unsafe_from_utf8=Span(body.opaque())))
        var cookie_of = body.u64()
        assert_equal(cookie_of, fileid, "the cookie is the file's number")
        var attr = body.post_op_attr()
        assert_equal(attr.value().fileid, FileId(fileid))
        assert_equal(attr.value().uid, 1234)
        assert_equal(body.u32(), 1, "a handle")
        assert_equal(_to_hex(body.opaque()), _to_hex(_handle(fileid)))
        cookies.append(cookie_of)
    var end = body.u32() == 1
    assert_true(body.done())
    return (names^, cookies^, end, length)


def test_readdirplus_pages_resume_at_the_last_cookie_without_repeating_or_skipping() raises:
    var server = _server()
    var c = _Client()
    c.xid = 113
    var whole = _page(server, c, 0, 8192, 65_536)
    var expect: List[String] = ["big.bin", "bin", "empty.h", "include", "lib"]
    assert_equal(len(whole[0]), len(expect))
    for i in range(len(expect)):
        assert_equal(whole[0][i], expect[i])
    assert_true(whole[2], "the whole directory is the end")
    var dircounts: List[UInt32] = [8192, 40]
    var maxcounts: List[UInt32] = [512, 65_536]
    for k in range(len(dircounts)):
        var seen = List[String]()
        var cookie = UInt64(0)
        var pages = 0
        while True:
            var page = _page(server, c, cookie, dircounts[k], maxcounts[k])
            assert_true(len(page[0]) >= 1, "a page holds an entry")
            assert_true(len(page[0]) <= 2, "and at most two")
            assert_true(page[3] + 24 <= Int(maxcounts[k]), "within maxcount")
            cookie = page[1][len(page[1]) - 1]
            for name in page[0]:
                seen.append(name)
            pages += 1
            if page[2]:
                break
        assert_true(pages > 1)
        assert_equal(len(seen), len(expect))
        for i in range(len(expect)):
            assert_equal(seen[i], expect[i])


def test_every_change_is_answered_rofs_and_link_is_unavailable() raises:
    var server = _server()
    var changes: List[String] = [
        _SETATTR_BIG, _WRITE_BIG, _CREATE_N, _MKDIR_N, _REMOVE_BIG, _RMDIR_BIN, _RENAME_LIB, _SYMLINK_L
    ]
    for i in range(len(changes)):
        var body = _results(server, _hex(changes[i]))
        assert_equal(body.u32(), NfsStatus.ROFS.value, "NFS3ERR_ROFS")
        var wcc = 1
        if i == 6:
            wcc = 2  # RENAME: the source and the target directory
        for _ in range(wcc):
            assert_equal(body.u32(), 0, "no attributes before")
            assert_equal(body.u32(), 0, "none after")
        assert_true(body.done())
    var link = _results(server, _hex(_LINK_H), accept=3)
    assert_true(link.done(), "PROC_UNAVAIL has no results")


def test_a_call_that_names_no_user_is_refused_with_its_empty_body() raises:
    var server = _server()
    var body = _results(server, _hex(_GETATTR_NO_USER))
    assert_equal(body.u32(), NfsStatus.ACCES.value, "NFS3ERR_ACCES")
    assert_true(body.done(), "GETATTR's failure has no body")
    var tree = NfsServer(_sample(), NfsConfig())
    var out = List[UInt8]()
    var reader = RecordReader(1024)
    var frame = _hex(_GETATTR_NO_USER)
    _ = reader.push(Span(frame))
    assert_true(tree.answer(reader.record(), out))
    var served = _Dec(out^, 24)
    assert_equal(served.u32(), 0, "a tree that serves every caller answers it")


def test_replies_are_the_rfc_bytes_word_for_word() raises:
    var server = _server()
    var calls: List[String] = [_MNT_ROOT, _GETATTR_ROOT, _LOOKUP_NOPE, _READ_PAST_END, _SETATTR_BIG, _LINK_H]
    var replies: List[String] = [
        _GOLD_MNT_ROOT,
        _GOLD_GETATTR_ROOT,
        _GOLD_LOOKUP_NOPE,
        _GOLD_READ_PAST_END,
        _GOLD_SETATTR_BIG,
        _GOLD_LINK_H,
    ]
    for i in range(len(calls)):
        assert_equal(_to_hex(_answer(server, _hex(calls[i]))), replies[i])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
