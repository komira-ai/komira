# =============================================================================
# fuse/opcode.mojo — the opcodes the package decodes, with their values in
# the Linux uapi `fuse.h`.
# =============================================================================
#
# The list is `tsfuse`'s (`crates/tsfuse/src/opcode.rs` of
# komira-ai/tierstore): the opcodes a read-only tree and a directory that
# takes writes are served with. SYMLINK, MKNOD, RMDIR, LINK, SETXATTR and
# REMOVEXATTR are in it so that a file system can refuse them with an errno
# of its own; an `ENOSYS` would reach the caller as `ENOSYS`, or for an
# extended attribute as `EOPNOTSUPP`. Every other opcode is refused
# `UNIMPLEMENTED_OPCODE` and answered `ENOSYS`.
# =============================================================================


@fieldwise_init
struct Opcode(Equatable, ImplicitlyCopyable, Writable):
    """An opcode the package decodes: one of the values below, each its uapi
    number. `Opcode.from_code` reads a header's raw opcode. It writes the
    opcode's kernel name without `FUSE_` (`READ`, `BATCH_FORGET`)."""

    var _code: UInt32

    comptime LOOKUP = Opcode(1)
    """`FUSE_LOOKUP`: a name in a directory."""
    comptime FORGET = Opcode(2)
    """`FUSE_FORGET`: the kernel drops lookups of a node (no reply)."""
    comptime GETATTR = Opcode(3)
    """`FUSE_GETATTR`."""
    comptime SETATTR = Opcode(4)
    """`FUSE_SETATTR`."""
    comptime READLINK = Opcode(5)
    """`FUSE_READLINK`."""
    comptime SYMLINK = Opcode(6)
    """`FUSE_SYMLINK`."""
    comptime MKNOD = Opcode(8)
    """`FUSE_MKNOD`."""
    comptime MKDIR = Opcode(9)
    """`FUSE_MKDIR`."""
    comptime UNLINK = Opcode(10)
    """`FUSE_UNLINK`."""
    comptime RMDIR = Opcode(11)
    """`FUSE_RMDIR`."""
    comptime RENAME = Opcode(12)
    """`FUSE_RENAME`."""
    comptime LINK = Opcode(13)
    """`FUSE_LINK`."""
    comptime OPEN = Opcode(14)
    """`FUSE_OPEN`."""
    comptime READ = Opcode(15)
    """`FUSE_READ`."""
    comptime WRITE = Opcode(16)
    """`FUSE_WRITE`."""
    comptime STATFS = Opcode(17)
    """`FUSE_STATFS`."""
    comptime RELEASE = Opcode(18)
    """`FUSE_RELEASE`."""
    comptime FSYNC = Opcode(20)
    """`FUSE_FSYNC`."""
    comptime SETXATTR = Opcode(21)
    """`FUSE_SETXATTR`."""
    comptime REMOVEXATTR = Opcode(24)
    """`FUSE_REMOVEXATTR`."""
    comptime FLUSH = Opcode(25)
    """`FUSE_FLUSH`."""
    comptime INIT = Opcode(26)
    """`FUSE_INIT`."""
    comptime OPENDIR = Opcode(27)
    """`FUSE_OPENDIR`."""
    comptime READDIR = Opcode(28)
    """`FUSE_READDIR`."""
    comptime RELEASEDIR = Opcode(29)
    """`FUSE_RELEASEDIR`."""
    comptime CREATE = Opcode(35)
    """`FUSE_CREATE`."""
    comptime INTERRUPT = Opcode(36)
    """`FUSE_INTERRUPT`: answered only `EAGAIN`, when its request is not
    known yet."""
    comptime DESTROY = Opcode(38)
    """`FUSE_DESTROY`."""
    comptime BATCH_FORGET = Opcode(42)
    """`FUSE_BATCH_FORGET`: FORGET of several nodes (no reply)."""
    comptime READDIRPLUS = Opcode(44)
    """`FUSE_READDIRPLUS`."""
    comptime RENAME2 = Opcode(45)
    """`FUSE_RENAME2`: a rename with the `RENAME_*` flags of
    `renameat2(2)`."""

    @staticmethod
    def from_code(code: UInt32) -> Optional[Opcode]:
        """The opcode of uapi value `code`, or none for one the package does
        not decode."""
        if (
            (code >= 1 and code <= 6)
            or (code >= 8 and code <= 18)
            or code == 20
            or code == 21
            or (code >= 24 and code <= 29)
            or code == 35
            or code == 36
            or code == 38
            or code == 42
            or code == 44
            or code == 45
        ):
            return Opcode(code)
        return None

    def code(self) -> UInt32:
        """The opcode's uapi value."""
        return self._code

    def no_reply(self) -> Bool:
        """Whether the kernel expects no reply: FORGET, BATCH_FORGET and
        INTERRUPT (an INTERRUPT is answered only `EAGAIN`, when its request
        is not known yet)."""
        if self._code == 2:
            return True
        if self._code == 36:
            return True
        if self._code == 42:
            return True
        return False

    def __eq__(self, other: Self) -> Bool:
        return self._code == other._code

    def write_to(self, mut writer: Some[Writer]):
        writer.write(_name(self._code))


def _name(code: UInt32) -> StaticString:
    if code == 1:
        return "LOOKUP"
    if code == 2:
        return "FORGET"
    if code == 3:
        return "GETATTR"
    if code == 4:
        return "SETATTR"
    if code == 5:
        return "READLINK"
    if code == 6:
        return "SYMLINK"
    if code == 8:
        return "MKNOD"
    if code == 9:
        return "MKDIR"
    if code == 10:
        return "UNLINK"
    if code == 11:
        return "RMDIR"
    if code == 12:
        return "RENAME"
    if code == 13:
        return "LINK"
    if code == 14:
        return "OPEN"
    if code == 15:
        return "READ"
    if code == 16:
        return "WRITE"
    if code == 17:
        return "STATFS"
    if code == 18:
        return "RELEASE"
    if code == 20:
        return "FSYNC"
    if code == 21:
        return "SETXATTR"
    if code == 24:
        return "REMOVEXATTR"
    if code == 25:
        return "FLUSH"
    if code == 26:
        return "INIT"
    if code == 27:
        return "OPENDIR"
    if code == 28:
        return "READDIR"
    if code == 29:
        return "RELEASEDIR"
    if code == 35:
        return "CREATE"
    if code == 36:
        return "INTERRUPT"
    if code == 38:
        return "DESTROY"
    if code == 42:
        return "BATCH_FORGET"
    if code == 44:
        return "READDIRPLUS"
    return "RENAME2"
