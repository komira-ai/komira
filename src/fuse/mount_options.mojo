# =============================================================================
# fuse/mount_options.mojo — the options of a FUSE mount, as the `mount(2)`
# data string and flags and as the `fusermount3 -o` string.
# =============================================================================
#
# Ported from `MountOptions` of `crates/tsfuse/src/mount.rs` (komira-ai/
# tierstore): the same options, written in the same order. A value that would
# break an option string (empty, or holding a comma, `=`, NUL or an ASCII
# whitespace byte) is refused before any mount, by `check`.
# =============================================================================

from fuse.mount_error import MountError, MountRefusal

# The mount flags as the C shim reads them (KOMIRA_FUSE_* in _dev_shim.c),
# which turns them into the platform's MS_RDONLY, MS_NOSUID and MS_NODEV.
comptime _FLAG_RDONLY: Int32 = 1
comptime _FLAG_NOSUID: Int32 = 2
comptime _FLAG_NODEV: Int32 = 4

# The digits a byte outside printable ASCII is shown with (`\xNN`).
comptime _HEX_DIGITS = "0123456789abcdef"

# The bytes an option value may not hold: the separators `,` and `=`, NUL,
# and the ASCII whitespace bytes (space, \t, \n, \v, \f, \r).
comptime _REFUSED_BYTES = ",=\0 \t\n\x0b\x0c\r"


struct MountOptions(Copyable, Movable):
    """The options of a mount. `tree(fsname)` and `put(fsname)` are the two
    kinds tierstore mounts; each field can be changed after."""

    var read_only: Bool
    """`ro`: the file system is read-only (a tree mount)."""
    var nosuid: Bool
    """`nosuid`: set-user-id bits are ignored."""
    var nodev: Bool
    """`nodev`: device files are not opened."""
    var default_permissions: Bool
    """`default_permissions`: the kernel checks the mode bits, so the file
    system does not."""
    var allow_other: Bool
    """`allow_other`: users other than the mounting one may enter the mount.
    Through `fusermount3`, a user other than root needs `user_allow_other` in
    the system's FUSE configuration."""
    var fsname: String
    """The source the mount table shows (`fsname=`)."""
    var subtype: Optional[String]
    """The file system type after `fuse.` (`subtype=`); none mounts type
    `fuse`."""

    def __init__(
        out self,
        read_only: Bool,
        nosuid: Bool,
        nodev: Bool,
        default_permissions: Bool,
        allow_other: Bool,
        var fsname: String,
        var subtype: Optional[String],
    ):
        self.read_only = read_only
        self.nosuid = nosuid
        self.nodev = nodev
        self.default_permissions = default_permissions
        self.allow_other = allow_other
        self.fsname = fsname^
        self.subtype = subtype^

    @staticmethod
    def tree(fsname: String) -> MountOptions:
        """A tree mount: `ro`, `nosuid`, `nodev`, `default_permissions`,
        `allow_other`, subtype `tsfuse`."""
        return MountOptions(
            read_only=True,
            nosuid=True,
            nodev=True,
            default_permissions=True,
            allow_other=True,
            fsname=fsname,
            subtype=String("tsfuse"),
        )

    @staticmethod
    def put(fsname: String) -> MountOptions:
        """The put directory: a tree mount that is writable."""
        var o = MountOptions.tree(fsname)
        o.read_only = False
        return o^

    def check(self) raises MountError:
        """Refuses `INVALID_OPTION`, naming the option and its value, an
        fsname or subtype that is empty or holds a comma, `=`, NUL or an
        ASCII whitespace byte."""
        _check_value("fsname", self.fsname)
        if self.subtype:
            _check_value("subtype", self.subtype.value())

    def _flags(self) -> Int32:
        """The `mount(2)` flags, as the C shim reads them."""
        var flags = Int32(0)
        if self.read_only:
            flags |= _FLAG_RDONLY
        if self.nosuid:
            flags |= _FLAG_NOSUID
        if self.nodev:
            flags |= _FLAG_NODEV
        return flags

    def kernel_data(self, fd: Int32, uid: UInt32, gid: UInt32) -> String:
        """The data string of `mount(2)` for the device descriptor `fd`,
        mounted by `uid` and `gid`: `fd=<n>,rootmode=40000,user_id=<uid>,
        group_id=<gid>`, then `default_permissions` and `allow_other` when
        set."""
        var data = String(
            "fd=", fd, ",rootmode=40000,user_id=", uid, ",group_id=", gid
        )
        if self.default_permissions:
            data += ",default_permissions"
        if self.allow_other:
            data += ",allow_other"
        return data^

    def fusermount_options(self) -> String:
        """The `-o` string of `fusermount3`: `ro`, `nosuid`, `nodev`,
        `default_permissions`, `allow_other` when set, then `fsname=` and
        `subtype=`."""
        var out = String()
        if self.read_only:
            out += "ro,"
        if self.nosuid:
            out += "nosuid,"
        if self.nodev:
            out += "nodev,"
        if self.default_permissions:
            out += "default_permissions,"
        if self.allow_other:
            out += "allow_other,"
        out += "fsname=" + self.fsname
        if self.subtype:
            out += ",subtype=" + self.subtype.value()
        return out^

    def fstype(self) -> String:
        """The `mount(2)` file system type: `fuse.<subtype>`, or `fuse`."""
        if self.subtype:
            return "fuse." + self.subtype.value()
        return "fuse"


def _check_value(option: StaticString, value: String) raises MountError:
    var bad = value.byte_length() == 0
    for b in value.as_bytes():
        for r in _REFUSED_BYTES.as_bytes():
            if b == r:
                bad = True
    if bad:
        raise MountError(
            MountRefusal.INVALID_OPTION,
            0,
            String(
                "mount option ",
                option,
                '="',
                _shown(value),
                "\" is empty or holds a comma, '=', NUL or whitespace",
            ),
        )


def _shown(value: String) -> String:
    """`value` with each byte outside printable ASCII written `\\xNN`."""
    var out = String()
    for b in value.as_bytes():
        # One test for both ends: below 0x20 the subtraction wraps above 0x5E.
        if b - 0x20 > 0x5E:
            var digits = _HEX_DIGITS.as_bytes()
            out += "\\x"
            out += chr(Int(digits[Int(b >> 4)]))
            out += chr(Int(digits[Int(b & 0xF)]))
        else:
            out += chr(Int(b))
    return out^
