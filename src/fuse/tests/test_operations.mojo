# =============================================================================
# fuse/tests/test_operations.mojo — the body of a request read as its
# opcode's arguments, and every body refused by name.
# =============================================================================
#
# The cases are those of `crates/tsfuse/tests/abi_parse.rs` of
# komira-ai/tierstore (SHA-256
# 19047ed0d0613662b587027549fb564bac66c53d818e8ed8136f8499b6420d0e), which
# ports the tests of `src/ll/request.rs` of fuser 0.18.0 (MIT; the notice is
# in NOTICE). Each test holds that:
#   * every opcode whose body is one struct reads it whole and with trailing
#     bytes, and refuses one byte less `SHORT_BODY`, naming both sizes;
#   * READLINK, STATFS, DESTROY and SETXATTR read nothing of their body;
#   * a name ends at its NUL (an empty name is a name, padding after the NUL
#     is not), and a name with no NUL is refused `MISSING_NUL`;
#   * MKDIR, CREATE, MKNOD and LINK read their struct then the name; RENAME
#     and RENAME2 both names; SYMLINK the name then the target;
#   * WRITE's data is exactly `size` bytes, and fewer is refused;
#   * BATCH_FORGET yields `count` nodes, and fewer nodes, up to a count of
#     `UInt32.MAX`, is refused;
#   * INIT reads the full struct, an old kernel's 16 bytes with the rest as
#     zeros, or part of `flags2`; 15 bytes are refused;
#   * an opcode not implemented is refused `UNIMPLEMENTED_OPCODE` and
#     answered `ENOSYS`; a short body and a missing NUL are answered `EIO`;
#   * an argument asked of an opcode that does not carry it is refused
#     `NOT_THIS_OPCODE`;
#   * every refusal writes its name, and every errno its number.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from fuse import (
    BatchForgetIn,
    CreateIn,
    Errno,
    FlushIn,
    ForgetIn,
    ForgetOne,
    FsyncIn,
    FuseError,
    FuseRefusal,
    GetattrIn,
    InHeader,
    InitIn,
    InterruptIn,
    LinkIn,
    MkdirIn,
    MknodIn,
    OpenIn,
    Opcode,
    Operation,
    ReadIn,
    ReleaseIn,
    Rename2In,
    RenameIn,
    SetattrIn,
    WriteIn,
    parse_operation,
    parse_request,
)


def _frame(opcode: UInt32, body: List[UInt8]) -> List[UInt8]:
    """A request of `opcode` with `body`, as the kernel writes it."""
    var header = InHeader(
        len=UInt32(InHeader.SIZE + len(body)),
        opcode=opcode,
        unique=0x0102_0304_0506_0708,
        nodeid=0x11,
        uid=1000,
        gid=1001,
        pid=4242,
    )
    var out = header.encode()
    for i in range(len(body)):
        out.append(body[i])
    return out^


def _parse[
    o: Origin[mut=False]
](frame: Span[UInt8, o]) raises FuseError -> Operation[o]:
    return parse_operation(parse_request(frame))


def _refusal(opcode: UInt32, body: List[UInt8]) -> String:
    """`REFUSAL: message` for a request of `opcode` with `body`, or
    `accepted`."""
    var frame = _frame(opcode, body)
    try:
        _ = _parse(Span(frame))
    except e:
        return String(e.refusal) + ": " + e.message
    return "accepted"


def _short(op: StaticString, have: Int, need: Int) -> String:
    return (
        "SHORT_BODY: FUSE "
        + String(op)
        + " request body has "
        + String(have)
        + " bytes; its arguments need "
        + String(need)
    )


def _no_nul(op: StaticString) -> String:
    return (
        "MISSING_NUL: FUSE "
        + String(op)
        + " request has a name with no NUL terminator"
    )


def _distinct() -> List[UInt8]:
    """The bytes 1 to 200: a field read from the wrong offset differs."""
    var out = List[UInt8]()
    for i in range(1, 201):
        out.append(UInt8(i))
    return out^


def _cut(bytes: List[UInt8], count: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(count):
        out.append(bytes[i])
    return out^


def _cat(a: List[UInt8], b: List[UInt8]) -> List[UInt8]:
    var out = a.copy()
    for i in range(len(b)):
        out.append(b[i])
    return out^


def _text(text: String) -> List[UInt8]:
    """The bytes of `text`."""
    var out = List[UInt8]()
    var b = text.as_bytes()
    for i in range(len(b)):
        out.append(b[i])
    return out^


def _z(text: String) -> List[UInt8]:
    """The bytes of `text` and a NUL: one name as the kernel sends it."""
    var out = _text(text)
    out.append(0)
    return out^


def _zeros(count: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for _ in range(count):
        out.append(0)
    return out^


def _str(bytes: Span[UInt8, _]) -> String:
    """An ASCII name as text."""
    var out = String()
    for i in range(len(bytes)):
        out += chr(Int(bytes[i]))
    return out^


def test_every_fixed_struct_opcode_reads_its_argument() raises:
    var d = _distinct()
    var forget = _frame(2, _cut(d, ForgetIn.SIZE))
    assert_true(_parse(Span(forget)).forget_in() == ForgetIn.decode(Span(d)))
    var getattr = _frame(3, _cut(d, GetattrIn.SIZE))
    assert_true(_parse(Span(getattr)).getattr_in() == GetattrIn.decode(Span(d)))
    var setattr = _frame(4, _cut(d, SetattrIn.SIZE))
    assert_true(_parse(Span(setattr)).setattr_in() == SetattrIn.decode(Span(d)))
    var open_frame = _frame(14, _cut(d, OpenIn.SIZE))
    assert_true(_parse(Span(open_frame)).open_in() == OpenIn.decode(Span(d)))
    var opendir = _frame(27, _cut(d, OpenIn.SIZE))
    assert_true(_parse(Span(opendir)).open_in() == OpenIn.decode(Span(d)))
    var read = _frame(15, _cut(d, ReadIn.SIZE))
    var read_in = _parse(Span(read)).read_in()
    assert_true(read_in == ReadIn.decode(Span(d)))
    assert_equal(read_in.fh, 0x0807_0605_0403_0201)
    assert_equal(read_in.size, 0x1413_1211)
    assert_equal(read_in.flags, 0x2423_2221)
    var readdir = _frame(28, _cut(d, ReadIn.SIZE))
    assert_true(_parse(Span(readdir)).read_in() == ReadIn.decode(Span(d)))
    var plus = _frame(44, _cut(d, ReadIn.SIZE))
    assert_true(_parse(Span(plus)).read_in() == ReadIn.decode(Span(d)))
    var release = _frame(18, _cut(d, ReleaseIn.SIZE))
    assert_true(_parse(Span(release)).release_in() == ReleaseIn.decode(Span(d)))
    var releasedir = _frame(29, _cut(d, ReleaseIn.SIZE))
    assert_true(
        _parse(Span(releasedir)).release_in() == ReleaseIn.decode(Span(d))
    )
    var fsync = _frame(20, _cut(d, FsyncIn.SIZE))
    assert_true(_parse(Span(fsync)).fsync_in() == FsyncIn.decode(Span(d)))
    var flush = _frame(25, _cut(d, FlushIn.SIZE))
    assert_true(_parse(Span(flush)).flush_in() == FlushIn.decode(Span(d)))
    var interrupt = _frame(36, _cut(d, InterruptIn.SIZE))
    assert_true(
        _parse(Span(interrupt)).interrupt_in() == InterruptIn.decode(Span(d))
    )


def test_every_fixed_struct_opcode_ignores_trailing_bytes_and_refuses_one_less() raises:
    var d = _distinct()
    var codes: List[UInt32] = [2, 3, 4, 14, 15, 18, 20, 25, 27, 28, 29, 36, 44]
    var names: List[StaticString] = [
        "FORGET",
        "GETATTR",
        "SETATTR",
        "OPEN",
        "READ",
        "RELEASE",
        "FSYNC",
        "FLUSH",
        "OPENDIR",
        "READDIR",
        "RELEASEDIR",
        "INTERRUPT",
        "READDIRPLUS",
    ]
    var sizes: List[Int] = [
        ForgetIn.SIZE,
        GetattrIn.SIZE,
        SetattrIn.SIZE,
        OpenIn.SIZE,
        ReadIn.SIZE,
        ReleaseIn.SIZE,
        FsyncIn.SIZE,
        FlushIn.SIZE,
        OpenIn.SIZE,
        ReadIn.SIZE,
        ReleaseIn.SIZE,
        InterruptIn.SIZE,
        ReadIn.SIZE,
    ]
    var trailing: List[UInt8] = [0xEE, 0xEE, 0xEE, 0xEE, 0xEE, 0xEE, 0xEE, 0xEE]
    for i in range(len(codes)):
        var whole = _cut(d, sizes[i])
        assert_equal(_refusal(codes[i], whole), "accepted", String(names[i]))
        var padded = _frame(codes[i], _cat(whole, trailing))
        var op = _parse(Span(padded))
        assert_true(op.opcode == Opcode.from_code(codes[i]).value())
        assert_equal(len(op.name), 0)
        assert_equal(len(op.second_name), 0)
        assert_equal(len(op.data), 0)
        assert_equal(
            _refusal(codes[i], _cut(d, sizes[i] - 1)),
            _short(names[i], sizes[i] - 1, sizes[i]),
        )


def test_opcodes_without_arguments_ignore_their_body() raises:
    var codes: List[UInt32] = [5, 17, 38, 21]
    var three: List[UInt8] = [1, 2, 3]
    var bodies: List[List[UInt8]] = [
        List[UInt8](),
        three^,
        _cat(_z("user.x"), _text("v")),
    ]
    for i in range(len(codes)):
        for j in range(len(bodies)):
            var frame = _frame(codes[i], bodies[j])
            var op = _parse(Span(frame))
            assert_equal(op.opcode.code(), codes[i])
            assert_equal(len(op.name), 0)
            assert_equal(len(op.data), 0)


def test_a_name_ends_at_its_nul_and_one_without_is_refused() raises:
    var codes: List[UInt32] = [1, 10, 11, 24]
    var names: List[StaticString] = ["LOOKUP", "UNLINK", "RMDIR", "REMOVEXATTR"]
    for i in range(len(codes)):
        var foo = _frame(codes[i], _z("foo"))
        assert_equal(_str(_parse(Span(foo)).name), "foo")
        # An empty name is a name: the kernel's to refuse, not the parse's.
        var empty = _frame(codes[i], _z(""))
        assert_equal(len(_parse(Span(empty)).name), 0)
        # Padding after the NUL is not part of the name.
        var padded = _frame(codes[i], _cat(_z("a.c"), _zeros(4)))
        assert_equal(_str(_parse(Span(padded)).name), "a.c")
        assert_equal(_refusal(codes[i], _text("foo")), _no_nul(names[i]))
        assert_equal(_refusal(codes[i], List[UInt8]()), _no_nul(names[i]))


def test_mkdir_and_create_read_their_argument_then_the_name() raises:
    var mkdir_bytes = _distinct()
    var mkdir = MkdirIn.decode(Span(mkdir_bytes))
    var body = _cat(mkdir.encode(), _z("dir"))
    var frame = _frame(9, body)
    var op = _parse(Span(frame))
    assert_true(op.mkdir_in() == mkdir)
    assert_equal(_str(op.name), "dir")
    assert_equal(_refusal(9, mkdir.encode()), _no_nul("MKDIR"))
    assert_equal(_refusal(9, _cut(body, 7)), _short("MKDIR", 7, 8))

    var create_bytes = _distinct()
    var create = CreateIn.decode(Span(create_bytes))
    var cbody = _cat(create.encode(), _z("new.o"))
    var cframe = _frame(35, cbody)
    var cop = _parse(Span(cframe))
    assert_true(cop.create_in() == create)
    assert_equal(_str(cop.name), "new.o")
    assert_equal(_refusal(35, _cut(cbody, 15)), _short("CREATE", 15, 16))
    assert_equal(_refusal(35, _cut(cbody, 21)), _no_nul("CREATE"))


def test_rename_reads_both_names() raises:
    var arg = RenameIn(newdir=0x77)
    var body = _cat(arg.encode(), _cat(_z("old"), _z("new")))
    var frame = _frame(12, body)
    var op = _parse(Span(frame))
    assert_true(op.rename_in() == arg)
    assert_equal(_str(op.name), "old")
    assert_equal(_str(op.second_name), "new")
    var empty_second = _frame(12, _cat(arg.encode(), _cat(_z("old"), _z(""))))
    var eop = _parse(Span(empty_second))
    assert_equal(_str(eop.name), "old")
    assert_equal(len(eop.second_name), 0)
    assert_equal(
        _refusal(12, _cat(arg.encode(), _cat(_z("old"), _text("new")))),
        _no_nul("RENAME"),
    )
    assert_equal(_refusal(12, _cut(body, 4)), _short("RENAME", 4, 8))


def test_rename2_reads_its_flags_then_both_names() raises:
    var arg_bytes = _distinct()
    var arg = Rename2In.decode(Span(arg_bytes))
    var body = _cat(arg.encode(), _cat(_z("a.part"), _z("a")))
    var frame = _frame(45, body)
    var op = _parse(Span(frame))
    var got = op.rename2_in()
    assert_true(got == arg)
    # The flags are the bytes after `newdir`, little-endian.
    assert_equal(got.newdir, 0x0807_0605_0403_0201)
    assert_equal(got.flags, 0x0C0B_0A09)
    assert_equal(_str(op.name), "a.part")
    assert_equal(_str(op.second_name), "a")
    assert_equal(
        _refusal(45, _cat(arg.encode(), _cat(_z("old"), _text("new")))),
        _no_nul("RENAME2"),
    )
    assert_equal(_refusal(45, _cut(body, 15)), _short("RENAME2", 15, 16))


def test_symlink_reads_the_name_then_the_target() raises:
    var frame = _frame(6, _cat(_z("c.part"), _z("a.part")))
    var op = _parse(Span(frame))
    assert_equal(_str(op.name), "c.part")
    assert_equal(_str(op.second_name), "a.part")
    assert_equal(
        _refusal(6, _cat(_z("c.part"), _text("a.part"))), _no_nul("SYMLINK")
    )
    assert_equal(_refusal(6, List[UInt8]()), _no_nul("SYMLINK"))


def test_mknod_and_link_read_their_argument_then_the_name() raises:
    var mknod = MknodIn.decode(Span(_distinct()))
    var body = _cat(mknod.encode(), _z("d.part"))
    var frame = _frame(8, body)
    var op = _parse(Span(frame))
    assert_true(op.mknod_in() == mknod)
    assert_equal(_str(op.name), "d.part")
    assert_equal(_refusal(8, _cut(body, 15)), _short("MKNOD", 15, 16))
    assert_equal(_refusal(8, mknod.encode()), _no_nul("MKNOD"))

    var link = LinkIn(oldnodeid=0x99)
    var lbody = _cat(link.encode(), _z("b.part"))
    var lframe = _frame(13, lbody)
    var lop = _parse(Span(lframe))
    assert_true(lop.link_in() == link)
    assert_equal(_str(lop.name), "b.part")
    assert_equal(_refusal(13, _cut(lbody, 7)), _short("LINK", 7, 8))
    assert_equal(_refusal(13, link.encode()), _no_nul("LINK"))


def test_write_data_is_exactly_size_bytes() raises:
    var arg = WriteIn(fh=3, offset=4096, size=5)
    var body = _cat(arg.encode(), _text("hello"))
    var frame = _frame(16, body)
    var op = _parse(Span(frame))
    assert_true(op.write_in() == arg)
    assert_equal(_str(op.data), "hello")
    # Bytes after `size` are not data.
    var longer = _frame(16, _cat(arg.encode(), _text("hello, world")))
    assert_equal(_str(_parse(Span(longer)).data), "hello")
    assert_equal(
        _refusal(16, _cat(arg.encode(), _text("hell"))), _short("WRITE", 44, 45)
    )
    var empty = WriteIn(fh=3, offset=4096, size=0)
    var eframe = _frame(16, empty.encode())
    var eop = _parse(Span(eframe))
    assert_true(eop.write_in() == empty)
    assert_equal(len(eop.data), 0)
    assert_equal(_refusal(16, _cut(body, 39)), _short("WRITE", 39, 40))


def test_batch_forget_yields_count_nodes_and_refuses_fewer() raises:
    var one = ForgetOne(nodeid=5, nlookup=2)
    var two = ForgetOne(nodeid=9, nlookup=1)
    var nodes = _cat(one.encode(), two.encode())
    var arg = BatchForgetIn(count=2)
    var frame = _frame(42, _cat(arg.encode(), nodes))
    var op = _parse(Span(frame))
    assert_true(op.batch_forget_in() == arg)
    var got = op.forget_nodes()
    assert_equal(len(got), 2)
    assert_true(got[0] == one)
    assert_true(got[1] == two)
    # Bytes after `count` nodes are not nodes.
    var first = _frame(42, _cat(BatchForgetIn(count=1).encode(), nodes))
    var fop = _parse(Span(first))
    var only = fop.forget_nodes()
    assert_equal(len(only), 1)
    assert_true(only[0] == one)
    assert_equal(
        _refusal(42, _cat(BatchForgetIn(count=3).encode(), nodes)),
        _short("BATCH_FORGET", 8 + 32, 8 + 48),
    )
    assert_equal(
        _refusal(42, BatchForgetIn(count=UInt32.MAX).encode()),
        _short("BATCH_FORGET", 8, 8 + Int(UInt32.MAX) * 16),
    )
    var none = _frame(42, BatchForgetIn(count=0).encode())
    assert_equal(len(_parse(Span(none)).forget_nodes()), 0)
    var seven: List[UInt8] = [0, 0, 0, 0, 0, 0, 0]
    assert_equal(_refusal(42, seven), _short("BATCH_FORGET", 7, 8))


def test_init_reads_the_full_struct_or_an_old_kernels_sixteen_bytes() raises:
    var full = InitIn(
        major=7, minor=45, max_readahead=131_072, flags=0x4000_0001, flags2=0x80
    )
    var frame = _frame(26, full.encode())
    assert_true(_parse(Span(frame)).init_in() == full)
    # A kernel before 7.36 sends major, minor, max_readahead and flags only.
    var old = _frame(26, _cut(full.encode(), 16))
    var got = _parse(Span(old)).init_in()
    assert_equal(got.flags2, 0)
    assert_equal(got.major, 7)
    assert_equal(got.minor, 45)
    assert_equal(got.max_readahead, 131_072)
    assert_equal(got.flags, 0x4000_0001)
    # Some bytes of flags2, but not all: the rest read as zero.
    var partial = _frame(26, _cut(full.encode(), 17))
    assert_equal(_parse(Span(partial)).init_in().flags2, 0x80)
    # Bytes past the struct are not read.
    var tail: List[UInt8] = [0xFF, 0xFF]
    var longer = _frame(26, _cat(full.encode(), tail))
    assert_true(_parse(Span(longer)).init_in() == full)
    assert_equal(_refusal(26, _cut(full.encode(), 15)), _short("INIT", 15, 16))


def test_an_unimplemented_opcode_is_refused_with_enosys() raises:
    # 7 is no opcode; 22 and 23 (GETXATTR, LISTXATTR) and 46 (LSEEK) are
    # not implemented.
    var codes: List[UInt32] = [7, 22, 23, 46, 52, 4096]
    var body = List[UInt8]()
    for _ in range(64):
        body.append(0)
    for i in range(len(codes)):
        var e = _error_of(codes[i], body)
        assert_true(e.refusal == FuseRefusal.UNIMPLEMENTED_OPCODE)
        assert_true(e.errno() == Errno.ENOSYS)
        assert_equal(
            e.message, "FUSE opcode " + String(codes[i]) + " is not implemented"
        )


def _error_of(opcode: UInt32, body: List[UInt8]) -> FuseError:
    var frame = _frame(opcode, body)
    try:
        _ = _parse(Span(frame))
    except e:
        return e.copy()
    return FuseError(FuseRefusal.SHORT_HEADER, "accepted")


def test_a_malformed_body_is_answered_eio_with_a_message_naming_it() raises:
    var short = _error_of(15, _cut(_distinct(), 39))
    assert_true(short.errno() == Errno.EIO)
    assert_equal(
        String(short), "FUSE READ request body has 39 bytes; its arguments need 40"
    )
    var no_nul = _error_of(1, _text("foo"))
    assert_true(no_nul.errno() == Errno.EIO)
    assert_equal(
        String(no_nul), "FUSE LOOKUP request has a name with no NUL terminator"
    )


def _wrong[o: Origin[mut=False]](op: Operation[o], which: Int) -> String:
    """`REFUSAL: message` for accessor `which` of `op`, or `accepted`."""
    try:
        if which == 0:
            _ = op.forget_in()
        elif which == 1:
            _ = op.getattr_in()
        elif which == 2:
            _ = op.setattr_in()
        elif which == 3:
            _ = op.mkdir_in()
        elif which == 4:
            _ = op.mknod_in()
        elif which == 5:
            _ = op.rename_in()
        elif which == 6:
            _ = op.rename2_in()
        elif which == 7:
            _ = op.link_in()
        elif which == 8:
            _ = op.open_in()
        elif which == 9:
            _ = op.create_in()
        elif which == 10:
            _ = op.read_in()
        elif which == 11:
            _ = op.write_in()
        elif which == 12:
            _ = op.release_in()
        elif which == 13:
            _ = op.flush_in()
        elif which == 14:
            _ = op.fsync_in()
        elif which == 15:
            _ = op.interrupt_in()
        elif which == 16:
            _ = op.init_in()
        elif which == 17:
            _ = op.batch_forget_in()
        else:
            _ = op.forget_nodes()
    except e:
        return String(e.refusal) + ": " + e.message
    return "accepted"


def test_an_argument_an_opcode_does_not_carry_is_refused() raises:
    var structs: List[StaticString] = [
        "fuse_forget_in",
        "fuse_getattr_in",
        "fuse_setattr_in",
        "fuse_mkdir_in",
        "fuse_mknod_in",
        "fuse_rename_in",
        "fuse_rename2_in",
        "fuse_link_in",
        "fuse_open_in",
        "fuse_create_in",
        "fuse_read_in",
        "fuse_write_in",
        "fuse_release_in",
        "fuse_flush_in",
        "fuse_fsync_in",
        "fuse_interrupt_in",
        "fuse_init_in",
        "fuse_batch_forget_in",
        "fuse_forget_one",
    ]
    var statfs = _frame(17, List[UInt8]())
    var op = _parse(Span(statfs))
    for which in range(len(structs)):
        assert_equal(
            _wrong(op, which),
            "NOT_THIS_OPCODE: FUSE STATFS request has no " + String(structs[which]),
        )
    # The accessor of the opcode's own struct answers.
    var read = _frame(15, _cut(_distinct(), ReadIn.SIZE))
    assert_equal(_wrong(_parse(Span(read)), 10), "accepted")
    assert_equal(
        _wrong(_parse(Span(read)), 8),
        "NOT_THIS_OPCODE: FUSE READ request has no fuse_open_in",
    )


def test_every_refusal_writes_its_name_and_every_errno_its_number() raises:
    var names: List[StaticString] = [
        "SHORT_HEADER",
        "BAD_LENGTH",
        "SHORT_FRAME",
        "UNIMPLEMENTED_OPCODE",
        "SHORT_BODY",
        "MISSING_NUL",
        "NOT_THIS_OPCODE",
        "UNSUPPORTED_PROTOCOL",
        "INVALID_NAME",
    ]
    var refusals: List[FuseRefusal] = [
        FuseRefusal.SHORT_HEADER,
        FuseRefusal.BAD_LENGTH,
        FuseRefusal.SHORT_FRAME,
        FuseRefusal.UNIMPLEMENTED_OPCODE,
        FuseRefusal.SHORT_BODY,
        FuseRefusal.MISSING_NUL,
        FuseRefusal.NOT_THIS_OPCODE,
        FuseRefusal.UNSUPPORTED_PROTOCOL,
        FuseRefusal.INVALID_NAME,
    ]
    for i in range(len(names)):
        assert_equal(String(refusals[i]), String(names[i]))
        for j in range(len(names)):
            assert_equal(refusals[i] == refusals[j], i == j)
    var errnos: List[Errno] = [
        Errno.EINTR,
        Errno.EIO,
        Errno.EAGAIN,
        Errno.ENOSYS,
        Errno.EPROTO,
    ]
    var numbers: List[StaticString] = ["4", "5", "11", "38", "71"]
    for i in range(len(errnos)):
        assert_equal(String(errnos[i]), String(numbers[i]))
    assert_false(Errno.EIO == Errno.EINTR)
    # Every refusal but two is answered EIO.
    for i in range(len(refusals)):
        var want = Errno.EIO
        if refusals[i] == FuseRefusal.UNIMPLEMENTED_OPCODE:
            want = Errno.ENOSYS
        if refusals[i] == FuseRefusal.UNSUPPORTED_PROTOCOL:
            want = Errno.EPROTO
        assert_true(
            FuseError(refusals[i], "x").errno() == want, String(names[i])
        )


def _decode_short(bytes: List[UInt8]) -> String:
    try:
        _ = ReadIn.decode(Span(bytes))
    except e:
        return String(e.refusal) + ": " + e.message
    return "accepted"


def test_a_struct_cut_short_is_refused_by_its_name() raises:
    assert_equal(
        _decode_short(_cut(_distinct(), 39)),
        "SHORT_BODY: fuse_read_in has 39 bytes; it needs 40",
    )
    assert_equal(_decode_short(_cut(_distinct(), 40)), "accepted")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
