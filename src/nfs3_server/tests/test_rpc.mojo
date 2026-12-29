# =============================================================================
# nfs3_server/tests/test_rpc.mojo — the ONC RPC header (RFC 5531) and
# AUTH_SYS, as `NfsServer.answer` reads them.
# =============================================================================
#
# Each test holds that:
#   * a record without a whole call header, a reply, or a credential or
#     verifier over 400 bytes is not answered: `answer` returns False and
#     leaves its output as it was;
#   * an RPC version other than 2 is MSG_DENIED RPC_MISMATCH 2 to 2, and an
#     AUTH_SYS credential that does not decode (cut short, a machine name
#     over 255 bytes, more than 16 groups, bytes after the groups) is
#     MSG_DENIED AUTH_BADCRED, both byte for byte;
#   * an AUTH_SYS credential reaches the file system as its stamp, machine,
#     uid, gid and groups; AUTH_NONE and any other flavour as no user;
#   * NFS versions other than 3 are PROG_MISMATCH 3 to 3, and NFS_ACL, the
#     id mapper and any other program PROG_UNAVAIL;
#   * arguments that do not decode are GARBAGE_ARGS for each program, with
#     nothing of the procedure's reply before it, and every reply is
#     appended after what the output held;
#   * `AuthSys` is equal only when each field is.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from nfs3_server import (
    ACCESS3_READ,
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
# A tree that keeps the caller ACCESS names.
# -----------------------------------------------------------------------------


struct _Recording(NfsFileSystem):
    var tree: MemoryTree
    var callers: List[Optional[AuthSys]]

    def __init__(out self):
        self.tree = MemoryTree()
        self.callers = List[Optional[AuthSys]]()

    def root(self) -> FileId:
        return self.tree.root()

    def handle_of(self, id: FileId) -> List[UInt8]:
        return self.tree.handle_of(id)

    def id_of(self, handle: List[UInt8]) raises NfsError -> FileId:
        return self.tree.id_of(handle)

    def authorize(self, auth: Optional[AuthSys]) raises NfsError:
        pass

    def getattr(mut self, id: FileId) raises NfsError -> FileAttr:
        return self.tree.getattr(id)

    def lookup(mut self, dir: FileId, name: List[UInt8]) raises NfsError -> FileId:
        return self.tree.lookup(dir, name)

    def access(mut self, id: FileId, auth: Optional[AuthSys], requested: UInt32) raises NfsError -> UInt32:
        self.callers.append(auth.copy())
        return self.tree.access(id, auth, requested)

    def readlink(mut self, id: FileId, mut target: List[UInt8]) raises NfsError:
        self.tree.readlink(id, target)

    def read(mut self, id: FileId, offset: UInt64, count: Int, mut into: List[UInt8]) raises NfsError:
        self.tree.read(id, offset, count, into)

    def readdir(mut self, dir: FileId, after: FileId, max_entries: Int, mut page: DirPage) raises NfsError:
        self.tree.readdir(dir, after, max_entries, page)


def _server() -> NfsServer[_Recording]:
    return NfsServer(_Recording(), NfsConfig())


def _header(rpcvers: UInt32, prog: UInt32, vers: UInt32, proc: UInt32, flavor: UInt32, cred: List[UInt8]) -> List[UInt8]:
    """A call header of xid `_XID` with the credential `flavor` and body
    `cred`, and an AUTH_NONE verifier."""
    var out = List[UInt8]()
    _be32(out, _XID)
    _be32(out, 0)
    _be32(out, rpcvers)
    _be32(out, prog)
    _be32(out, vers)
    _be32(out, proc)
    _be32(out, flavor)
    _opaque(out, Span(cred))
    _be32(out, 0)
    _be32(out, 0)
    return out^


def _sys(stamp: UInt32, machine: String, uid: UInt32, gid: UInt32, gids: List[UInt32]) -> List[UInt8]:
    var out = List[UInt8]()
    _be32(out, stamp)
    _opaque(out, machine.as_bytes())
    _be32(out, uid)
    _be32(out, gid)
    _be32(out, UInt32(len(gids)))
    for g in gids:
        _be32(out, g)
    return out^


def _access_args() -> List[UInt8]:
    var args = _fh(1)
    _be32(args, ACCESS3_READ)
    return args^


def _not_answered(record: List[UInt8]) raises:
    var server = _server()
    var out: List[UInt8] = [7, 7]
    assert_false(server.answer(Span(record), out))
    assert_equal(len(out), 2, "the output is as it was")


def _denied(record: List[UInt8]) raises -> String:
    var server = _server()
    var out = List[UInt8]()
    assert_true(server.answer(Span(record), out))
    return _to_hex(Span(out))


# -----------------------------------------------------------------------------
# Tests.
# -----------------------------------------------------------------------------


def test_a_record_without_a_whole_call_header_is_not_answered() raises:
    var call = _nfs(0, List[UInt8]())
    var cuts: List[Int] = [0, 3, 4, 8, 12, 16, 20, 24, 28, 30, len(call) - 4, len(call) - 1]
    for cut in cuts:
        var record = List[UInt8]()
        for i in range(cut):
            record.append(call[i])
        _not_answered(record)
    var reply = _nfs(0, List[UInt8]())
    reply[7] = 1  # REPLY
    _not_answered(reply)
    var big = List[UInt8]()
    for _ in range(401):
        big.append(0)
    _not_answered(_header(2, 100003, 3, 0, 1, big))
    var verifier = _header(2, 100003, 3, 0, 0, List[UInt8]())
    verifier.resize(len(verifier) - 4, 0)
    _be32(verifier, 401)
    _not_answered(verifier)


def test_an_rpc_version_other_than_2_is_rpc_mismatch() raises:
    var versions: List[UInt32] = [0, 1, 3, 0xFFFF_FFFF]
    for vers in versions:
        var hex = _denied(_header(vers, 100003, 3, 0, 0, List[UInt8]()))
        # xid, REPLY, MSG_DENIED, RPC_MISMATCH, low 2, high 2
        assert_equal(hex, "0a0b0c0d" + "00000001" + "00000001" + "00000000" + "00000002" + "00000002")


def test_an_auth_sys_credential_that_does_not_decode_is_auth_badcred() raises:
    var no_gids = List[UInt32]()
    var whole = _sys(1, "m", 0, 0, no_gids)
    var bad = List[List[UInt8]]()
    for cut in range(0, len(whole), 4):
        var short = List[UInt8]()
        for i in range(cut):
            short.append(whole[i])
        bad.append(short^)
    var long_name = String()
    for _ in range(256):
        long_name += "m"
    bad.append(_sys(1, long_name, 0, 0, no_gids))
    var many = List[UInt32]()
    for g in range(17):
        many.append(UInt32(g))
    bad.append(_sys(1, "m", 0, 0, many))
    var trailing = _sys(1, "m", 0, 0, no_gids)
    _be32(trailing, 0)
    bad.append(trailing^)
    var short_gids = _sys(1, "m", 0, 0, no_gids)
    short_gids.resize(len(short_gids) - 4, 0)
    _be32(short_gids, 2)
    _be32(short_gids, 5)
    bad.append(short_gids^)
    for cred in bad:
        var hex = _denied(_header(2, 100003, 3, 4, 1, cred))
        # xid, REPLY, MSG_DENIED, AUTH_ERROR, AUTH_BADCRED
        assert_equal(hex, "0a0b0c0d" + "00000001" + "00000001" + "00000001" + "00000001")


def test_an_auth_sys_credential_reaches_the_file_system_field_by_field() raises:
    var server = _server()
    var name = String()
    for _ in range(255):
        name += "n"
    var gids = List[UInt32]()
    for g in range(16):
        gids.append(UInt32(100 + g))
    var calls = List[List[UInt8]]()
    calls.append(_join(_header(2, 100003, 3, 4, 1, _sys(42, name, 501, 20, gids)), _access_args()))
    calls.append(_join(_header(2, 100003, 3, 4, 1, _sys(0, "", 0, 0, List[UInt32]())), _access_args()))
    calls.append(_join(_header(2, 100003, 3, 4, 0, List[UInt8]()), _access_args()))
    var gss: List[UInt8] = [1, 2, 3, 4, 5]
    calls.append(_join(_header(2, 100003, 3, 4, 6, gss), _access_args()))
    calls.append(_join(_header(2, 100003, 3, 4, 2, List[UInt8]()), _access_args()))
    for call in calls:
        var body = _reply(server, call)
        assert_equal(body.u32(), 0)
    var callers = server.fs.callers.copy()
    assert_equal(len(callers), 5)
    var first = callers[0].value().copy()
    assert_equal(first.stamp, 42)
    assert_equal(len(first.machine), 255)
    assert_equal(first.uid, 501)
    assert_equal(first.gid, 20)
    assert_equal(len(first.gids), 16)
    assert_equal(first.gids[15], 115)
    var second = callers[1].value().copy()
    assert_equal(len(second.machine), 0)
    assert_equal(len(second.gids), 0)
    assert_false(Bool(callers[2]), "AUTH_NONE names no user")
    assert_false(Bool(callers[3]), "RPCSEC_GSS names no user here")
    assert_false(Bool(callers[4]), "nor does AUTH_SHORT")


def test_other_versions_and_programs_are_mismatch_and_unavailable() raises:
    var server = _server()
    var versions: List[UInt32] = [2, 4]
    for vers in versions:
        var body = _reply(server, _call(100003, vers, 1, _fh(1)), accept=2)
        assert_equal(body.u32(), 3)
        assert_equal(body.u32(), 3)
        assert_true(body.done())
    var programs: List[UInt32] = [100227, 100270, 400122, 1, 0]
    for prog in programs:
        assert_true(_reply(server, _call(prog, 3, 0, List[UInt8]()), accept=1).done(), String(prog))


def test_arguments_that_do_not_decode_are_garbage_args_for_each_program() raises:
    var server = _server()
    var calls = List[List[UInt8]]()
    calls.append(_nfs(1, List[UInt8]()))
    calls.append(_call(100005, 3, 1, List[UInt8]()))
    calls.append(_call(100000, 2, 3, List[UInt8]()))
    for call in calls:
        var out: List[UInt8] = [9, 9, 9, 9]
        assert_true(server.answer(Span(call), out))
        assert_equal(len(out), 4 + 24, "the reply follows what the output held")
        assert_equal(out[0], 9)
        var body = _Dec(out^, 4)
        assert_equal(body.u32(), _XID)
        _ = body.u32()
        _ = body.u32()
        _ = body.u32()
        _ = body.u32()
        assert_equal(body.u32(), 4, "GARBAGE_ARGS")
        assert_true(body.done(), "nothing of the procedure's reply")
    var out: List[UInt8] = [1]
    assert_true(server.answer(Span(_nfs(0, List[UInt8]())), out))
    assert_equal(len(out), 1 + 24, "a reply is appended")


def test_auth_sys_is_equal_only_when_each_field_is() raises:
    var base = AuthSys(1, [UInt8(109)], 2, 3, [UInt32(4)])
    assert_true(base == AuthSys(1, [UInt8(109)], 2, 3, [UInt32(4)]))
    assert_false(base == AuthSys(9, [UInt8(109)], 2, 3, [UInt32(4)]), "stamp")
    assert_false(base == AuthSys(1, [UInt8(110)], 2, 3, [UInt32(4)]), "machine")
    assert_false(base == AuthSys(1, [UInt8(109)], 9, 3, [UInt32(4)]), "uid")
    assert_false(base == AuthSys(1, [UInt8(109)], 2, 9, [UInt32(4)]), "gid")
    assert_false(base == AuthSys(1, [UInt8(109)], 2, 3, [UInt32(5)]), "gids")
    assert_false(base == AuthSys(1, [UInt8(109)], 2, 3, List[UInt32]()), "fewer gids")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
