# =============================================================================
# fuse/operation.mojo — a request read from `/dev/fuse`: its frame split into
# the header and the body, and the body parsed by its opcode.
# =============================================================================
#
# `parse_request(frame)` reads `fuse_in_header` from the start of the bytes a
# read returned and takes the body up to the header's `len`. It refuses, by
# name, a frame shorter than the header (`SHORT_HEADER`), a `len` below the
# header (`BAD_LENGTH`), and a `len` past the bytes read (`SHORT_FRAME`).
#
# `parse_operation(request)` reads the body as its opcode's arguments, in
# order: a fixed struct, NUL-terminated names, WRITE's data and BATCH_FORGET's
# nodes. It refuses an opcode the package does not implement
# (`UNIMPLEMENTED_OPCODE`, answered `ENOSYS`), a body shorter than the
# arguments (`SHORT_BODY`) and a name with no NUL (`MISSING_NUL`), both
# answered `EIO`. Bytes after the arguments (padding, or extensions INIT did
# not agree) are not read. SETXATTR's body is not read: its argument struct
# has one of two sizes, by whether INIT agreed `FUSE_SETXATTR_EXT` (which the
# package never asks for), and a file system that keeps no extended attribute
# refuses every SETXATTR alike. The rules and the messages are `tsfuse`'s
# (`crates/tsfuse/src/abi/op.rs` and `src/fs.rs` of komira-ai/tierstore).
#
# Nothing is copied: an `Operation` holds spans of the frame, so the frame
# outlives it, and the argument struct is decoded when it is asked for.
# =============================================================================

from fuse.abi import IN_HEADER_LEN, INIT_IN_COMPAT_SIZE
from fuse.args_file import (
    CreateIn,
    FlushIn,
    FsyncIn,
    OpenIn,
    ReadIn,
    ReleaseIn,
    WriteIn,
)
from fuse.args_node import (
    BatchForgetIn,
    ForgetIn,
    ForgetOne,
    GetattrIn,
    InitIn,
    InterruptIn,
    LinkIn,
    MkdirIn,
    MknodIn,
    Rename2In,
    RenameIn,
    SetattrIn,
)
from fuse.error import FuseError, FuseRefusal
from fuse.header import InHeader
from fuse.opcode import Opcode


struct Request[origin: Origin[mut=False]](Copyable, Movable):
    """A request: its header and its body, the bytes after the header up to
    the header's `len`, borrowed from the frame it was read into."""

    var header: InHeader
    """The header."""
    var body: Span[UInt8, Self.origin]
    """The arguments and whatever follows them, up to `header.len`."""

    def __init__(out self, header: InHeader, body: Span[UInt8, Self.origin]):
        self.header = header
        self.body = body


def parse_request[
    origin: Origin[mut=False]
](frame: Span[UInt8, origin]) raises FuseError -> Request[origin]:
    """The request at the start of `frame`, the bytes one read of the device
    returned. Bytes after the header's `len` are not part of it. Refuses
    `SHORT_HEADER`, `BAD_LENGTH` and `SHORT_FRAME` (the module header)."""
    if len(frame) < IN_HEADER_LEN:
        raise FuseError(
            FuseRefusal.SHORT_HEADER,
            "FUSE request has "
            + String(len(frame))
            + " bytes; its header needs "
            + String(IN_HEADER_LEN),
        )
    var header = InHeader.decode(frame)
    var length = Int(header.len)
    if length < IN_HEADER_LEN:
        raise FuseError(
            FuseRefusal.BAD_LENGTH,
            "FUSE request header gives a length of "
            + String(length)
            + ", less than the "
            + String(IN_HEADER_LEN)
            + " of the header",
        )
    if length > len(frame):
        raise FuseError(
            FuseRefusal.SHORT_FRAME,
            "FUSE request header gives a length of "
            + String(length)
            + "; "
            + String(len(frame))
            + " bytes were read",
        )
    return Request[origin](header, frame[IN_HEADER_LEN:length])


struct Operation[origin: Origin[mut=False]](Copyable, Movable):
    """The arguments of one request of an opcode the package decodes, as
    spans of its frame.

    `name` is the one name of LOOKUP, MKDIR, UNLINK, RMDIR, CREATE, MKNOD and
    REMOVEXATTR, the new name of LINK, the old name of RENAME and RENAME2, and
    the link's name of SYMLINK; `second_name` is the new name of RENAME and
    RENAME2 and the target of SYMLINK. A name is the bytes the kernel sent,
    without the NUL, and may be empty (the kernel's to refuse). `data` is
    WRITE's `size` bytes and BATCH_FORGET's nodes. A span an opcode does not
    carry is empty. The argument struct is read by its accessor
    (`read_in()`, ...), which refuses `NOT_THIS_OPCODE` for an opcode that
    does not carry it."""

    var opcode: Opcode
    """The opcode."""
    var name: Span[UInt8, Self.origin]
    """The first name, without its NUL."""
    var second_name: Span[UInt8, Self.origin]
    """The second name, without its NUL."""
    var data: Span[UInt8, Self.origin]
    """WRITE's data or BATCH_FORGET's nodes."""
    var _args: Span[UInt8, Self.origin]

    def __init__(
        out self,
        opcode: Opcode,
        args: Span[UInt8, Self.origin],
        name: Span[UInt8, Self.origin],
        second_name: Span[UInt8, Self.origin],
        data: Span[UInt8, Self.origin],
    ):
        self.opcode = opcode
        self._args = args
        self.name = name
        self.second_name = second_name
        self.data = data

    def forget_in(self) raises FuseError -> ForgetIn:
        """FORGET's argument."""
        self._expect(self.opcode == Opcode.FORGET, "fuse_forget_in")
        return ForgetIn.decode(self._args)

    def getattr_in(self) raises FuseError -> GetattrIn:
        """GETATTR's argument."""
        self._expect(self.opcode == Opcode.GETATTR, "fuse_getattr_in")
        return GetattrIn.decode(self._args)

    def setattr_in(self) raises FuseError -> SetattrIn:
        """SETATTR's argument."""
        self._expect(self.opcode == Opcode.SETATTR, "fuse_setattr_in")
        return SetattrIn.decode(self._args)

    def mkdir_in(self) raises FuseError -> MkdirIn:
        """MKDIR's argument."""
        self._expect(self.opcode == Opcode.MKDIR, "fuse_mkdir_in")
        return MkdirIn.decode(self._args)

    def mknod_in(self) raises FuseError -> MknodIn:
        """MKNOD's argument."""
        self._expect(self.opcode == Opcode.MKNOD, "fuse_mknod_in")
        return MknodIn.decode(self._args)

    def rename_in(self) raises FuseError -> RenameIn:
        """RENAME's argument."""
        self._expect(self.opcode == Opcode.RENAME, "fuse_rename_in")
        return RenameIn.decode(self._args)

    def rename2_in(self) raises FuseError -> Rename2In:
        """RENAME2's argument."""
        self._expect(self.opcode == Opcode.RENAME2, "fuse_rename2_in")
        return Rename2In.decode(self._args)

    def link_in(self) raises FuseError -> LinkIn:
        """LINK's argument."""
        self._expect(self.opcode == Opcode.LINK, "fuse_link_in")
        return LinkIn.decode(self._args)

    def open_in(self) raises FuseError -> OpenIn:
        """The argument of OPEN and OPENDIR."""
        var carried = self.opcode == Opcode.OPEN
        if self.opcode == Opcode.OPENDIR:
            carried = True
        self._expect(carried, "fuse_open_in")
        return OpenIn.decode(self._args)

    def create_in(self) raises FuseError -> CreateIn:
        """CREATE's argument."""
        self._expect(self.opcode == Opcode.CREATE, "fuse_create_in")
        return CreateIn.decode(self._args)

    def read_in(self) raises FuseError -> ReadIn:
        """The argument of READ, READDIR and READDIRPLUS."""
        var carried = self.opcode == Opcode.READ
        if self.opcode == Opcode.READDIR:
            carried = True
        if self.opcode == Opcode.READDIRPLUS:
            carried = True
        self._expect(carried, "fuse_read_in")
        return ReadIn.decode(self._args)

    def write_in(self) raises FuseError -> WriteIn:
        """WRITE's argument; its data is `data`."""
        self._expect(self.opcode == Opcode.WRITE, "fuse_write_in")
        return WriteIn.decode(self._args)

    def release_in(self) raises FuseError -> ReleaseIn:
        """The argument of RELEASE and RELEASEDIR."""
        var carried = self.opcode == Opcode.RELEASE
        if self.opcode == Opcode.RELEASEDIR:
            carried = True
        self._expect(carried, "fuse_release_in")
        return ReleaseIn.decode(self._args)

    def flush_in(self) raises FuseError -> FlushIn:
        """FLUSH's argument."""
        self._expect(self.opcode == Opcode.FLUSH, "fuse_flush_in")
        return FlushIn.decode(self._args)

    def fsync_in(self) raises FuseError -> FsyncIn:
        """FSYNC's argument."""
        self._expect(self.opcode == Opcode.FSYNC, "fuse_fsync_in")
        return FsyncIn.decode(self._args)

    def interrupt_in(self) raises FuseError -> InterruptIn:
        """INTERRUPT's argument."""
        self._expect(self.opcode == Opcode.INTERRUPT, "fuse_interrupt_in")
        return InterruptIn.decode(self._args)

    def init_in(self) raises FuseError -> InitIn:
        """INIT's argument. The fields a kernel before 7.36 does not send
        (`flags2` and after) read as zeros."""
        self._expect(self.opcode == Opcode.INIT, "fuse_init_in")
        var full = List[UInt8](capacity=InitIn.SIZE)
        for i in range(len(self._args)):
            full.append(self._args[i])
        for _ in range(len(self._args), InitIn.SIZE):
            full.append(0)
        return InitIn.decode(Span(full))

    def batch_forget_in(self) raises FuseError -> BatchForgetIn:
        """BATCH_FORGET's argument; its nodes are `forget_nodes()`."""
        self._expect(self.opcode == Opcode.BATCH_FORGET, "fuse_batch_forget_in")
        return BatchForgetIn.decode(self._args)

    def forget_nodes(self) raises FuseError -> List[ForgetOne]:
        """BATCH_FORGET's `count` nodes, in the order sent."""
        self._expect(self.opcode == Opcode.BATCH_FORGET, "fuse_forget_one")
        var count = len(self.data) // ForgetOne.SIZE
        var nodes = List[ForgetOne](capacity=count)
        for i in range(count):
            nodes.append(ForgetOne.decode(self.data[i * ForgetOne.SIZE :]))
        return nodes^

    def _expect(self, carried: Bool, what: StaticString) raises FuseError:
        if not carried:
            raise FuseError(
                FuseRefusal.NOT_THIS_OPCODE,
                "FUSE "
                + String(self.opcode)
                + " request has no "
                + String(what),
            )


struct _Args[origin: Origin[mut=False]]:
    """A cursor over a request body: fixed structs, NUL-terminated names and
    counted bytes, taken in order."""

    var opcode: Opcode
    var body: Span[UInt8, Self.origin]
    var pos: Int

    def __init__(out self, opcode: Opcode, body: Span[UInt8, Self.origin]):
        self.opcode = opcode
        self.body = body
        self.pos = 0

    def take(mut self, count: Int, need: Int) raises FuseError -> Span[
        UInt8, Self.origin
    ]:
        """The next `count` bytes; `SHORT_BODY` naming `need`, the bytes the
        arguments need, when fewer remain."""
        if len(self.body) - self.pos < count:
            raise FuseError(
                FuseRefusal.SHORT_BODY,
                "FUSE "
                + String(self.opcode)
                + " request body has "
                + String(len(self.body))
                + " bytes; its arguments need "
                + String(need),
            )
        var start = self.pos
        self.pos += count
        return self.body[start : self.pos]

    def fixed(mut self, size: Int) raises FuseError -> Span[UInt8, Self.origin]:
        """The next argument struct of `size` bytes."""
        return self.take(size, size)

    def name(mut self) raises FuseError -> Span[UInt8, Self.origin]:
        """The next name, without its NUL; `MISSING_NUL` when no NUL
        remains."""
        for i in range(self.pos, len(self.body)):
            if self.body[i] == 0:
                var start = self.pos
                self.pos = i + 1
                return self.body[start:i]
        raise FuseError(
            FuseRefusal.MISSING_NUL,
            "FUSE "
            + String(self.opcode)
            + " request has a name with no NUL terminator",
        )


def parse_operation[
    origin: Origin[mut=False]
](request: Request[origin]) raises FuseError -> Operation[origin]:
    """The arguments of `request`, by its opcode. Refuses
    `UNIMPLEMENTED_OPCODE`, `SHORT_BODY` and `MISSING_NUL` (the module
    header)."""
    var code = request.header.opcode
    var found = Opcode.from_code(code)
    if not found:
        raise FuseError(
            FuseRefusal.UNIMPLEMENTED_OPCODE,
            "FUSE opcode " + String(code) + " is not implemented",
        )
    var op = found.value()
    var body = request.body
    var empty = body[0:0]
    var args = empty
    var name = empty
    var second = empty
    var data = empty
    var cursor = _Args[origin](op, body)
    if (
        op == Opcode.LOOKUP
        or op == Opcode.UNLINK
        or op == Opcode.RMDIR
        or op == Opcode.REMOVEXATTR
    ):
        name = cursor.name()
    elif op == Opcode.SYMLINK:
        name = cursor.name()
        second = cursor.name()
    elif op == Opcode.MKDIR:
        args = cursor.fixed(MkdirIn.SIZE)
        name = cursor.name()
    elif op == Opcode.MKNOD:
        args = cursor.fixed(MknodIn.SIZE)
        name = cursor.name()
    elif op == Opcode.CREATE:
        args = cursor.fixed(CreateIn.SIZE)
        name = cursor.name()
    elif op == Opcode.LINK:
        args = cursor.fixed(LinkIn.SIZE)
        name = cursor.name()
    elif op == Opcode.RENAME:
        args = cursor.fixed(RenameIn.SIZE)
        name = cursor.name()
        second = cursor.name()
    elif op == Opcode.RENAME2:
        args = cursor.fixed(Rename2In.SIZE)
        name = cursor.name()
        second = cursor.name()
    elif op == Opcode.WRITE:
        args = cursor.fixed(WriteIn.SIZE)
        var size = Int(WriteIn.decode(args).size)
        data = cursor.take(size, WriteIn.SIZE + size)
    elif op == Opcode.BATCH_FORGET:
        args = cursor.fixed(BatchForgetIn.SIZE)
        var nodes = Int(BatchForgetIn.decode(args).count) * ForgetOne.SIZE
        data = cursor.take(nodes, BatchForgetIn.SIZE + nodes)
    elif op == Opcode.INIT:
        _ = cursor.take(INIT_IN_COMPAT_SIZE, INIT_IN_COMPAT_SIZE)
        args = body[0 : min(len(body), InitIn.SIZE)]
    elif (
        op == Opcode.READLINK
        or op == Opcode.STATFS
        or op == Opcode.DESTROY
        or op == Opcode.SETXATTR
    ):
        pass
    else:
        args = cursor.fixed(_fixed_size(op))
    return Operation[origin](op, args, name, second, data)


def _fixed_size(op: Opcode) -> Int:
    """The argument struct of an opcode whose body is that struct alone."""
    if op == Opcode.FORGET:
        return ForgetIn.SIZE
    if op == Opcode.GETATTR:
        return GetattrIn.SIZE
    if op == Opcode.SETATTR:
        return SetattrIn.SIZE
    if op == Opcode.OPEN or op == Opcode.OPENDIR:
        return OpenIn.SIZE
    if (
        op == Opcode.READ
        or op == Opcode.READDIR
        or op == Opcode.READDIRPLUS
    ):
        return ReadIn.SIZE
    if op == Opcode.RELEASE or op == Opcode.RELEASEDIR:
        return ReleaseIn.SIZE
    if op == Opcode.FSYNC:
        return FsyncIn.SIZE
    if op == Opcode.FLUSH:
        return FlushIn.SIZE
    return InterruptIn.SIZE
