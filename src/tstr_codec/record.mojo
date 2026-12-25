# =============================================================================
# tstr_codec/record.mojo — the TSTR folder record, version 1: one directory of
# a tree as canonical bytes, and the reader that refuses every other form.
# =============================================================================
#
# The format is tierstore's (`docs/design/node-local-trees.md`, section 4.2,
# and `docs/stored-formats.md`, "Tree record", of komira-ai/tierstore):
#
#   "TSTR"  version u8 (1)  mode u16 (big endian)  count uvarint  child*
#   child:  kind u8 (1 file, 2 dir, 3 symlink)  name_len uvarint  name
#           file:    mode u16 (big endian)  size uvarint  sha256 (32 bytes)
#           dir:     sha256 of the child's record (32 bytes)
#           symlink: target_len uvarint  target
#
# A uvarint is LEB128: seven bits per byte, least significant first, the high
# bit set on every byte but the last. Children are strictly sorted by name,
# bytewise; every varint is in its shortest form; nothing follows the last
# child. So one directory has one encoding, and its digest, the SHA-256 of
# those bytes, names it. The root's digest names the tree.
#
# `FolderRecord.decode` refuses whatever is not that one encoding, in the order
# tierstore's reader does: the magic, the version, the mode, the count (above
# `MAX_DIR_ENTRIES` before any child is read), each child as it is read (a cut
# field, a long varint, text that is not UTF-8, a mode bit above 07777, an
# unknown kind once its name is read), trailing bytes, then the names (each
# valid, then strictly sorted). A refusal's message is tierstore's for the
# same input, a name written as Rust's `{:?}` writes it.
# =============================================================================

from tstr_codec.digest import DIGEST_BYTES, TreeDigest
from tstr_codec.error import TstrError, TstrRefusal


comptime TSTR_MAGIC: StaticString = "TSTR"
"""The first four bytes of every folder record."""
comptime TSTR_VERSION: UInt8 = 1
"""The only version of the record format."""
comptime MODE_MAX: UInt16 = 0o7777
"""The largest mode: permission bits with setuid, setgid and sticky."""
comptime MAX_DIR_ENTRIES: Int = 1_000_000
"""The most children of one directory (`trees.max_dir_entries`, default
1,000,000, in tierstore's design, section 4.4): a record with more is refused
`DIRECTORY_TOO_LARGE`, by its count, before any child is read."""


@fieldwise_init
struct ChildKind(Equatable, ImplicitlyCopyable, Writable):
    """What a child of a directory is: `FILE`, `DIR` or `SYMLINK`, written as
    its kind byte (1, 2, 3). It writes its name."""

    var _value: UInt8

    comptime FILE = ChildKind(1)
    """A regular file: its mode, size and the SHA-256 of its contents."""
    comptime DIR = ChildKind(2)
    """A directory: the digest of its own record."""
    comptime SYMLINK = ChildKind(3)
    """A symbolic link: its target."""

    def byte(self) -> UInt8:
        """The kind byte of the record: 1, 2 or 3."""
        return self._value

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 1:
            writer.write("file")
        elif self._value == 2:
            writer.write("dir")
        else:
            writer.write("symlink")


struct FolderChild(Copyable, Equatable, Movable, Writable):
    """One child of a directory: a file, a directory (by its record's digest)
    or a symbolic link. Made by `file`, `dir` or `symlink`; the fields a kind
    does not carry are zero (`mode`, `size`), the zero digest, or empty
    (`target`)."""

    var kind: ChildKind
    var name: String
    var mode: UInt16
    """A file's permission bits, 0 to 07777."""
    var size: UInt64
    """A file's length in bytes."""
    var digest: TreeDigest
    """A file's SHA-256, or a directory's record digest."""
    var target: String
    """A symbolic link's target, as the client wrote it."""

    def __init__(
        out self,
        kind: ChildKind,
        var name: String,
        mode: UInt16,
        size: UInt64,
        digest: TreeDigest,
        var target: String,
    ):
        self.kind = kind
        self.name = name^
        self.mode = mode
        self.size = size
        self.digest = digest
        self.target = target^

    @staticmethod
    def file(
        var name: String, mode: UInt16, size: UInt64, sha256: TreeDigest
    ) raises TstrError -> FolderChild:
        """A file of `size` bytes whose contents hash to `sha256`. A mode with
        a bit above 07777 is refused `MODE_TOO_LARGE`; the name is checked when
        the child joins a `FolderRecord`."""
        _check_mode(mode)
        return FolderChild(ChildKind.FILE, name^, mode, size, sha256, String())

    @staticmethod
    def dir(var name: String, digest: TreeDigest) -> FolderChild:
        """A directory whose own record has the digest `digest`."""
        return FolderChild(ChildKind.DIR, name^, 0, 0, digest, String())

    @staticmethod
    def symlink(var name: String, var target: String) -> FolderChild:
        """A symbolic link to `target`."""
        return FolderChild(
            ChildKind.SYMLINK, name^, 0, 0, TreeDigest(), target^
        )

    def __eq__(self, other: Self) -> Bool:
        return (
            self.kind == other.kind
            and self.name == other.name
            and self.mode == other.mode
            and self.size == other.size
            and self.digest == other.digest
            and self.target == other.target
        )

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.kind, " ", self.name)


struct FolderRecord(Copyable, Equatable, Movable, Writable):
    """The record of one directory: its mode and its children, strictly sorted
    by name. Every value of this type is the one valid encoding of its
    directory: the constructor and `decode` refuse anything else, so `encode`
    cannot fail. It writes its digest."""

    var _mode: UInt16
    var _children: List[FolderChild]

    def __init__(
        out self, mode: UInt16, var children: List[FolderChild]
    ) raises TstrError:
        """A record of the directory with `mode` and `children`. Refused:
        a mode bit above 07777 (`MODE_TOO_LARGE`), more than `MAX_DIR_ENTRIES`
        children (`DIRECTORY_TOO_LARGE`), a child's mode bit above 07777, a
        name that is empty, `.`, `..` or holds a `/` or a NUL
        (`UNSUPPORTED_NAME`), and children that are not strictly sorted by
        name, bytewise, a duplicate name included (`UNSORTED`), and a kind
        other than file, dir and symlink (`UNKNOWN_KIND`). Each child is kept
        as its kind's constructor makes it, so a field its kind does not
        carry (a dir's mode, a file's target) is dropped. The caller sorts:
        the record does not reorder what it is given."""
        _check_mode(mode)
        _check_count(UInt64(len(children)))
        var canonical = List[FolderChild](capacity=len(children))
        for i in range(len(children)):
            canonical.append(_canonical(children[i]))
        _check_names(canonical)
        self._mode = mode
        self._children = canonical^

    def mode(self) -> UInt16:
        """The directory's own mode, 0 to 07777."""
        return self._mode

    def child_count(self) -> Int:
        """How many children the directory has."""
        return len(self._children)

    def children(self) -> List[FolderChild]:
        """A copy of the children, in record order (sorted by name)."""
        return self._children.copy()

    def encode(self) -> List[UInt8]:
        """The canonical bytes of the record: what is stored as
        `trees/<digest>` and what the digest is of."""
        var out = List[UInt8](capacity=16 + 48 * len(self._children))
        var magic = TSTR_MAGIC.as_bytes()
        for i in range(len(magic)):
            out.append(magic[i])
        out.append(TSTR_VERSION)
        _put_u16(out, self._mode)
        _put_uvarint(out, UInt64(len(self._children)))
        for i in range(len(self._children)):
            ref child = self._children[i]
            out.append(child.kind.byte())
            _put_text(out, child.name)
            if child.kind == ChildKind.FILE:
                _put_u16(out, child.mode)
                _put_uvarint(out, child.size)
                _put_digest(out, child.digest)
            elif child.kind == ChildKind.DIR:
                _put_digest(out, child.digest)
            else:
                _put_text(out, child.target)
        return out^

    def digest(self) -> TreeDigest:
        """The digest of the record: the SHA-256 of `encode()`. The root
        record's digest is the tree's."""
        var bytes = self.encode()
        return TreeDigest.of(Span(bytes))

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises TstrError -> FolderRecord:
        """Reads one record, refusing whatever is not the canonical form of
        one (the module header lists the order). Since only the canonical form
        is read, the digest of the result equals `TreeDigest.of(bytes)`."""
        var pos = 0
        var magic = TSTR_MAGIC.as_bytes()
        _need(bytes, pos, len(magic))
        for i in range(len(magic)):
            if bytes[i] != magic[i]:
                raise TstrError(
                    TstrRefusal.BAD_MAGIC, "not a tree record: bad magic"
                )
        pos = len(magic)
        _need(bytes, pos, 1)
        var version = bytes[pos]
        pos += 1
        if version != TSTR_VERSION:
            raise TstrError(
                TstrRefusal.UNSUPPORTED_VERSION,
                "unsupported tree version " + String(Int(version)),
            )
        var mode = _read_mode(bytes, pos)
        var count = _read_uvarint(bytes, pos)
        _check_count(count)
        # Every child takes at least 3 bytes, so the bytes left bound how many
        # can be read: a short record claiming many children reserves little.
        var children = List[FolderChild](
            capacity=min(Int(count), (len(bytes) - pos) // 3)
        )
        for _ in range(Int(count)):
            children.append(_read_child(bytes, pos))
        if pos != len(bytes):
            raise TstrError(
                TstrRefusal.TRAILING_BYTES, "tree record has trailing bytes"
            )
        _check_names(children)
        var record = FolderRecord(mode, List[FolderChild]())
        record._children = children^
        return record^

    def __eq__(self, other: Self) -> Bool:
        if self._mode != other._mode:
            return False
        if len(self._children) != len(other._children):
            return False
        for i in range(len(self._children)):
            if self._children[i] != other._children[i]:
                return False
        return True

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.digest())


# --- checks ------------------------------------------------------------------


def _canonical(child: FolderChild) raises TstrError -> FolderChild:
    """`child` as its kind's constructor makes it; a kind other than file, dir
    and symlink is refused."""
    if child.kind == ChildKind.FILE:
        return FolderChild.file(child.name, child.mode, child.size, child.digest)
    if child.kind == ChildKind.DIR:
        return FolderChild.dir(child.name, child.digest)
    if child.kind == ChildKind.SYMLINK:
        return FolderChild.symlink(child.name, child.target)
    raise TstrError(
        TstrRefusal.UNKNOWN_KIND,
        "unsupported entry kind " + String(Int(child.kind.byte())),
    )


def _check_mode(mode: UInt16) raises TstrError:
    """Refuses a mode with a bit above 07777."""
    if mode > MODE_MAX:
        raise TstrError(
            TstrRefusal.MODE_TOO_LARGE,
            "bad mode " + _octal(mode) + ": bits above 07777",
        )


def _check_count(count: UInt64) raises TstrError:
    """Refuses a directory of more than `MAX_DIR_ENTRIES` children."""
    if count > UInt64(MAX_DIR_ENTRIES):
        raise TstrError(
            TstrRefusal.DIRECTORY_TOO_LARGE,
            "directory too large: "
            + String(count)
            + " children, at most "
            + String(MAX_DIR_ENTRIES),
        )


def _check_names(children: List[FolderChild]) raises TstrError:
    """Refuses a name that is not one path component, then any name that
    does not sort strictly after the one ahead of it."""
    for i in range(len(children)):
        if not _is_valid_name(children[i].name):
            raise TstrError(
                TstrRefusal.UNSUPPORTED_NAME,
                "unsupported entry name in " + _quoted(children[i].name),
            )
    for i in range(1, len(children)):
        if not _sorts_before(children[i - 1].name, children[i].name):
            raise TstrError(
                TstrRefusal.UNSORTED,
                "children not strictly sorted by name: "
                + _quoted(children[i].name)
                + " follows "
                + _quoted(children[i - 1].name),
            )


def _is_valid_name(name: String) -> Bool:
    """A name is one path component: not empty, `.` or `..`, and with no `/`
    and no NUL."""
    if name == "" or name == "." or name == "..":
        return False
    var b = name.as_bytes()
    for i in range(len(b)):
        if b[i] == 47 or b[i] == 0:
            return False
    return True


def _sorts_before(a: String, b: String) -> Bool:
    """True when `a` sorts strictly before `b`, bytewise (a prefix first)."""
    var x = a.as_bytes()
    var y = b.as_bytes()
    var n = min(len(x), len(y))
    for i in range(n):
        if x[i] != y[i]:
            return x[i] < y[i]
    return len(x) < len(y)


def _quoted(text: String) -> String:
    """`text` in double quotes, as tierstore's messages write a name: a quote,
    a backslash, NUL, tab, newline and carriage return as `\\"`, `\\\\`,
    `\\0`, `\\t`, `\\n`, `\\r`, and any other ASCII control character as
    `\\u{hex}`."""
    var out = String('"')
    var b = text.as_bytes()
    var start = 0
    for i in range(len(b)):
        var c = Int(b[i])
        var escape = String()
        if c == 34:
            escape = '\\"'
        elif c == 92:
            escape = "\\\\"
        elif c == 0:
            escape = "\\0"
        elif c == 9:
            escape = "\\t"
        elif c == 10:
            escape = "\\n"
        elif c == 13:
            escape = "\\r"
        elif c < 32 or c == 127:
            escape = "\\u{" + _lower_hex(c) + "}"
        else:
            continue
        out += String(StringSlice(unsafe_from_utf8=b[start:i]))
        out += escape
        start = i + 1
    out += String(StringSlice(unsafe_from_utf8=b[start : len(b)]))
    out += '"'
    return out^


def _lower_hex(value: Int) -> String:
    """`value` (0 to 255) in lowercase hex digits, with no leading zero."""
    var out = String()
    if value >= 16:
        out += _hex_digit(value // 16)
    out += _hex_digit(value % 16)
    return out^


def _hex_digit(value: Int) -> String:
    return chr(48 + value) if value < 10 else chr(87 + value)


def _octal(value: UInt16) -> String:
    """`value` in octal digits, with no prefix."""
    var v = Int(value)
    var digits = String()
    while True:
        digits = String(v % 8) + digits.copy()
        v //= 8
        if v == 0:
            break
    return digits


# --- writing -----------------------------------------------------------------


def _put_u16(mut out: List[UInt8], value: UInt16):
    out.append(UInt8(value >> 8))
    out.append(UInt8(value & 0xFF))


def _put_uvarint(mut out: List[UInt8], value: UInt64):
    var v = value
    while v >= 0x80:
        out.append(UInt8(v & 0x7F) | 0x80)
        v >>= 7
    out.append(UInt8(v))


def _put_text(mut out: List[UInt8], text: String):
    var b = text.as_bytes()
    _put_uvarint(out, UInt64(len(b)))
    for i in range(len(b)):
        out.append(b[i])


def _put_digest(mut out: List[UInt8], digest: TreeDigest):
    for i in range(DIGEST_BYTES):
        out.append(digest.byte(i))


# --- reading -----------------------------------------------------------------


def _need(bytes: Span[UInt8, _], pos: Int, count: Int) raises TstrError:
    """Refuses a record that ends before `count` more bytes at `pos`."""
    if count > len(bytes) - pos:
        raise TstrError(TstrRefusal.TRUNCATED, "tree record is truncated")


def _read_u16(bytes: Span[UInt8, _], mut pos: Int) raises TstrError -> UInt16:
    _need(bytes, pos, 2)
    var value = (UInt16(bytes[pos]) << 8) | UInt16(bytes[pos + 1])
    pos += 2
    return value


def _read_mode(bytes: Span[UInt8, _], mut pos: Int) raises TstrError -> UInt16:
    var mode = _read_u16(bytes, pos)
    _check_mode(mode)
    return mode


def _read_uvarint(
    bytes: Span[UInt8, _], mut pos: Int
) raises TstrError -> UInt64:
    """A varint of at most 64 bits in its shortest form."""
    var value = UInt64(0)
    var shift = 0
    while True:
        _need(bytes, pos, 1)
        var byte = bytes[pos]
        pos += 1
        if shift == 63 and byte > 1:
            raise TstrError(
                TstrRefusal.VARINT_OVERFLOW,
                "tree record has a varint over 64 bits",
            )
        value |= UInt64(byte & 0x7F) << UInt64(shift)
        if byte & 0x80 == 0:
            if byte == 0 and shift > 0:
                raise TstrError(
                    TstrRefusal.NON_MINIMAL_VARINT,
                    "tree record has a varint that is not in its shortest"
                    + " form",
                )
            return value
        shift += 7


def _read_text(bytes: Span[UInt8, _], mut pos: Int) raises TstrError -> String:
    """A uvarint length and that many bytes of UTF-8."""
    var count = _read_uvarint(bytes, pos)
    if count > UInt64(len(bytes) - pos):
        raise TstrError(TstrRefusal.TRUNCATED, "tree record is truncated")
    var end = pos + Int(count)
    if not _is_utf8(bytes, pos, end):
        raise TstrError(
            TstrRefusal.NOT_UTF8, "tree record has text that is not UTF-8"
        )
    var text = String(StringSlice(unsafe_from_utf8=bytes[pos:end]))
    pos = end
    return text^


def _is_utf8(bytes: Span[UInt8, _], start: Int, end: Int) -> Bool:
    """True when `bytes[start:end]` is UTF-8 as RFC 3629 defines it (and
    Rust's `String::from_utf8` reads it): no overlong form, no surrogate
    (U+D800 to U+DFFF), nothing above U+10FFFF, no cut sequence."""
    var i = start
    while i < end:
        var b0 = Int(bytes[i])
        if b0 < 0x80:
            i += 1
            continue
        var need: Int
        var lo = 0x80
        var hi = 0xBF
        if b0 >= 0xC2 and b0 <= 0xDF:
            need = 1
        elif b0 >= 0xE0 and b0 <= 0xEF:
            need = 2
            if b0 == 0xE0:
                lo = 0xA0
            elif b0 == 0xED:
                hi = 0x9F
        elif b0 >= 0xF0 and b0 <= 0xF4:
            need = 3
            if b0 == 0xF0:
                lo = 0x90
            elif b0 == 0xF4:
                hi = 0x8F
        else:
            return False
        if need > end - i - 1:
            return False
        var b1 = Int(bytes[i + 1])
        if b1 < lo or b1 > hi:
            return False
        for k in range(2, need + 1):
            var b = Int(bytes[i + k])
            if b < 0x80 or b > 0xBF:
                return False
        i += need + 1
    return True


def _read_digest(
    bytes: Span[UInt8, _], mut pos: Int
) raises TstrError -> TreeDigest:
    _need(bytes, pos, DIGEST_BYTES)
    var digest = TreeDigest._from_span(bytes, pos)
    pos += DIGEST_BYTES
    return digest


def _read_child(
    bytes: Span[UInt8, _], mut pos: Int
) raises TstrError -> FolderChild:
    _need(bytes, pos, 1)
    var kind = bytes[pos]
    pos += 1
    var name = _read_text(bytes, pos)
    if kind == ChildKind.FILE.byte():
        var mode = _read_mode(bytes, pos)
        var size = _read_uvarint(bytes, pos)
        var sha256 = _read_digest(bytes, pos)
        return FolderChild(ChildKind.FILE, name^, mode, size, sha256, String())
    if kind == ChildKind.DIR.byte():
        var digest = _read_digest(bytes, pos)
        return FolderChild.dir(name^, digest)
    if kind == ChildKind.SYMLINK.byte():
        var target = _read_text(bytes, pos)
        return FolderChild.symlink(name^, target^)
    raise TstrError(
        TstrRefusal.UNKNOWN_KIND, "unsupported entry kind " + String(Int(kind))
    )
