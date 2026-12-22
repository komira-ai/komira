# =============================================================================
# tstree_codec/list_v1.mojo — the tree list, version 1: every file, directory
# and symbolic link of a tree in one JSON Lines object.
# =============================================================================
#
# The format is tierstore's (`crates/tierstore/src/tree_list.rs` and
# `crates/tierstore/docs/tree-manifest.md`, "The tree list", of
# komira-ai/tierstore). Each line ends with `\n`:
#
#   {"format":"tierstore.tree-list","version":1}
#   {"path":"bin/cc","kind":"file","mode":493,"size":10,"key":"out/a1/0",
#    "offset":4096,"sha256":"<64 hex>"}
#   {"path":"include/empty.h","kind":"file","mode":420,"size":0}
#   {"path":"lib","kind":"symlink","target":"bin"}
#   {"path":"tmp","kind":"dir","mode":1023}
#
# The entries are sorted by path, bytewise, each path once. The object is
# named `cas/l/<SHA-256 of its bytes>` and stored create-only. `parse_tree_list`
# judges the size first (no more than `MAX_TREE_LIST_BYTES` is hashed), then
# the digest, then each line in order. Members this reader does not know are
# ignored; a format, a version or a kind it does not know is refused, since a
# reader that left an entry out would make a wrong tree. `TreeList.encode`
# writes the bytes a client stores; `into_entries` gives the entries for
# `tstr_codec.build_tree`, which judges what is below a file, the limits and
# the names a tree may not have.
# =============================================================================

from json import JsonValue, parse_json_bytes
from tstr_codec import BlobSource, NewEntry, NewKind, TreeDigest

from tstree_codec.error import TstreeError, TstreeRefusal
from tstree_codec.util import (
    _bytewise_order,
    _compare,
    _empty_sha256,
    _is_valid_name,
    _quoted,
)


comptime TREE_LIST_PREFIX: StaticString = "cas/l/"
"""The prefix of the key a tree list is stored under in the default folder
`cas/`: `cas/l/<64 hex>`."""
comptime MAX_TREE_LIST_BYTES: Int = 256 * 1024 * 1024
"""The largest tree list, in bytes: the bound of one create request."""
comptime MAX_PATH_BYTES: Int = 4096
"""The longest path of an entry, in bytes."""
comptime MAX_NAME_BYTES: Int = 255
"""The longest name on a path, in bytes."""
comptime MAX_TARGET_BYTES: Int = 4096
"""The longest target of a symbolic link, in bytes."""

comptime _FORMAT: StaticString = "tierstore.tree-list"
comptime _HEADER: StaticString = '{"format":"tierstore.tree-list","version":1}\n'
comptime _MODE_MAX: UInt64 = 0o7777


@fieldwise_init
struct ListKind(Equatable, ImplicitlyCopyable, Writable):
    """What an entry of a tree list is: `FILE`, `DIR` or `SYMLINK`. It
    writes `file`, `dir` or `symlink`."""

    var _value: UInt8

    comptime FILE = ListKind(0)
    """A regular file."""
    comptime DIR = ListKind(1)
    """A directory listed on its own: an empty one, or one whose mode is not
    0755."""
    comptime SYMLINK = ListKind(2)
    """A symbolic link."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("file")
        elif self._value == 1:
            writer.write("dir")
        else:
            writer.write("symlink")


struct ListEntry(Copyable, Equatable, Movable, Writable):
    """One entry of a tree list: its `/`-separated path and what it is. Made
    by `file`, `dir` or `symlink`; a field its kind does not carry is zero,
    none or empty. It writes its kind and path."""

    var path: String
    """The names from the root, joined by `/`."""
    var kind: ListKind
    var mode: UInt16
    """A file's or a directory's permission bits, setuid, setgid and sticky."""
    var size: UInt64
    """A file's length."""
    var source: Optional[BlobSource]
    """Where a file's bytes are: none exactly for a file of size 0."""
    var sha256: Optional[TreeDigest]
    """The SHA-256 of a file's contents: a read list has it for every file of
    size above 0, and may leave it out for one of size 0."""
    var target: String
    """What a symbolic link says, kept as written."""

    def __init__(
        out self,
        var path: String,
        kind: ListKind,
        mode: UInt16,
        size: UInt64,
        source: Optional[BlobSource],
        sha256: Optional[TreeDigest],
        var target: String,
    ):
        self.path = path^
        self.kind = kind
        self.mode = mode
        self.size = size
        self.source = source
        self.sha256 = sha256
        self.target = target^

    @staticmethod
    def file(
        var path: String,
        mode: UInt16,
        size: UInt64,
        source: Optional[BlobSource] = None,
        sha256: Optional[TreeDigest] = None,
    ) raises TstreeError -> ListEntry:
        """A file; a mode with a bit above 07777 is refused `BAD_MODE`."""
        _check_mode(mode)
        return ListEntry(
            path^, ListKind.FILE, mode, size, source, sha256, String()
        )

    @staticmethod
    def dir(var path: String, mode: UInt16) raises TstreeError -> ListEntry:
        """A directory; a mode with a bit above 07777 is refused
        `BAD_MODE`."""
        _check_mode(mode)
        return ListEntry(path^, ListKind.DIR, mode, 0, None, None, String())

    @staticmethod
    def symlink(var path: String, var target: String) -> ListEntry:
        """A symbolic link to `target`."""
        return ListEntry(path^, ListKind.SYMLINK, 0, 0, None, None, target^)

    def __eq__(self, other: Self) -> Bool:
        if self.path != other.path or self.kind != other.kind:
            return False
        if self.mode != other.mode or self.size != other.size:
            return False
        if self.target != other.target:
            return False
        if Bool(self.source) != Bool(other.source):
            return False
        if self.source and not (self.source.value() == other.source.value()):
            return False
        if Bool(self.sha256) != Bool(other.sha256):
            return False
        return not self.sha256 or self.sha256.value() == other.sha256.value()

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.kind, " ", self.path)


struct TreeList(Copyable, Equatable, Movable):
    """A tree list: the entries of one tree. A directory the paths below it
    imply need not be listed."""

    var entries: List[ListEntry]
    """The entries, in the order of the object (sorted by path, when
    read)."""

    def __init__(out self):
        """The list of no entry: the tree of the root alone."""
        self.entries = List[ListEntry]()

    def __init__(out self, var entries: List[ListEntry]):
        self.entries = entries^

    def __eq__(self, other: Self) -> Bool:
        if len(self.entries) != len(other.entries):
            return False
        for i in range(len(self.entries)):
            if not (self.entries[i] == other.entries[i]):
                return False
        return True

    def encode(self) -> List[UInt8]:
        """The bytes a writer stores: the header line, then one line for each
        entry, sorted by path bytewise, each a compact JSON object with its
        members in the order of the reference (`path`, `kind`, then `mode`,
        `size`, `key`, `offset` and `sha256` of a file, `mode` of a
        directory, `target` of a link), a member that is not set left out.
        The same entries in any order are the same bytes and the same key."""
        var paths = List[String](capacity=len(self.entries))
        for i in range(len(self.entries)):
            paths.append(self.entries[i].path)
        var order = _bytewise_order(paths)
        var out = String(_HEADER)
        for i in range(len(order)):
            ref entry = self.entries[order[i]]
            out += '{"path":'
            _push_string(out, entry.path)
            if entry.kind == ListKind.FILE:
                out += ',"kind":"file","mode":' + String(Int(entry.mode))
                out += ',"size":' + String(entry.size)
                if entry.source:
                    out += ',"key":'
                    _push_string(out, entry.source.value().key)
                    out += ',"offset":' + String(entry.source.value().offset)
                if entry.sha256:
                    out += ',"sha256":"' + entry.sha256.value().hex() + '"'
            elif entry.kind == ListKind.DIR:
                out += ',"kind":"dir","mode":' + String(Int(entry.mode))
            else:
                out += ',"kind":"symlink","target":'
                _push_string(out, entry.target)
            out += "}\n"
        var bytes = List[UInt8]()
        bytes.extend(out.as_bytes())
        return bytes^

    def into_entries(self) raises TstreeError -> List[NewEntry]:
        """The entries of the tree, for `tstr_codec.build_tree`, in the order
        of the list, each with its mode. A file of size 0 with no `sha256` is
        given the SHA-256 of no bytes; a larger one with none is refused
        `MISSING_SHA256`."""
        var out = List[NewEntry](capacity=len(self.entries))
        for i in range(len(self.entries)):
            ref entry = self.entries[i]
            if entry.kind == ListKind.FILE:
                var sha256: TreeDigest
                if entry.sha256:
                    sha256 = entry.sha256.value()
                elif entry.size == 0:
                    sha256 = _empty_sha256()
                else:
                    raise _missing_sha256(entry.path)
                out.append(
                    NewEntry(
                        NewKind.FILE,
                        entry.path,
                        Optional[UInt16](entry.mode),
                        sha256,
                        entry.size,
                        entry.source,
                        String(),
                    )
                )
            elif entry.kind == ListKind.DIR:
                out.append(
                    NewEntry(
                        NewKind.DIR,
                        entry.path,
                        Optional[UInt16](entry.mode),
                        TreeDigest(),
                        0,
                        None,
                        String(),
                    )
                )
            else:
                out.append(NewEntry.symlink(entry.path, entry.target))
        return out^


def tree_list_key(bytes: Span[UInt8, _]) -> String:
    """The key a tree list of these bytes is stored under in the default
    folder `cas/`: `cas/l/<SHA-256 of the bytes>`."""
    return String(TREE_LIST_PREFIX) + TreeDigest.of(bytes).hex()


def tree_list_digest(key: String) -> Optional[TreeDigest]:
    """The digest a key `cas/l/<64 lowercase hex>` names; none for any other
    key."""
    if not key.startswith(TREE_LIST_PREFIX):
        return None
    var rest = String(key[byte = TREE_LIST_PREFIX.byte_length() :])
    try:
        return TreeDigest.from_hex(rest)
    except:
        return None


def parse_tree_list(
    bytes: Span[UInt8, _], expected: TreeDigest
) raises TstreeError -> TreeList:
    """Reads the tree list in `bytes`, which must hash to `expected` (the
    digest its key names). The size is judged first, so that no more than
    `MAX_TREE_LIST_BYTES` are ever hashed; then the digest; then each line in
    order, the header first."""
    if len(bytes) > MAX_TREE_LIST_BYTES:
        raise _too_large(len(bytes))
    var actual = TreeDigest.of(bytes)
    if not (actual == expected):
        raise TstreeError(
            TstreeRefusal.DIGEST_MISMATCH,
            -1,
            "tree list digest mismatch: expected "
            + expected.hex()
            + ", the bytes hash to "
            + actual.hex(),
        )
    var n = len(bytes)
    if n == 0 or bytes[n - 1] != 10:
        var lines = 1
        for i in range(n):
            if bytes[i] == 10:
                lines += 1
        raise _at(lines, TstreeRefusal.NO_END, "no newline at the end")
    var list = TreeList()
    var start = 0
    var number = 0
    for i in range(n):
        if bytes[i] != 10:
            continue
        number += 1
        var line = bytes[start:i]
        start = i + 1
        if number == 1:
            _check_header(line)
            continue
        var entry = _entry_of(line, number)
        var count = len(list.entries)
        if count > 0:
            ref previous = list.entries[count - 1].path
            var order = _compare(previous.as_bytes(), entry.path.as_bytes())
            if order == 0:
                raise _at(
                    number,
                    TstreeRefusal.DUPLICATE,
                    "duplicate path " + _quoted(entry.path),
                )
            if order > 0:
                raise _at(
                    number,
                    TstreeRefusal.UNSORTED,
                    "not sorted: "
                    + _quoted(entry.path)
                    + " follows "
                    + _quoted(previous),
                )
        list.entries.append(entry^)
    return list^


# --- the refusals ------------------------------------------------------------


def _at(line: Int, refusal: TstreeRefusal, fault: String) -> TstreeError:
    """A refusal of line `line`, numbered from 1 (the header)."""
    return TstreeError(
        refusal, line, "tree list line " + String(line) + ": " + fault
    )


def _malformed(line: Int, detail: String) -> TstreeError:
    return _at(line, TstreeRefusal.MALFORMED_LINE, "malformed: " + detail)


def _missing(line: Int, what: String, member: String) -> TstreeError:
    return _at(line, TstreeRefusal.MISSING, what + " without " + member)


def _too_large(size: Int) -> TstreeError:
    return TstreeError(
        TstreeRefusal.TOO_LARGE,
        -1,
        "tree list too large: "
        + String(size)
        + " bytes, at most "
        + String(MAX_TREE_LIST_BYTES),
    )


def _missing_sha256(path: String) -> TstreeError:
    return TstreeError(
        TstreeRefusal.MISSING_SHA256,
        -1,
        "file " + _quoted(path) + " has no sha256",
    )


def _check_mode(mode: UInt16) raises TstreeError:
    if UInt64(mode) > _MODE_MAX:
        raise TstreeError(
            TstreeRefusal.BAD_MODE, -1, "bad mode " + String(Int(mode))
        )


# --- reading one line --------------------------------------------------------


struct _Members:
    """The members of one line a reader knows, as found: for each, its
    position among the object's members, or -1."""

    var at: List[Int]

    def __init__(
        out self, value: JsonValue, names: List[String], line: Int
    ) raises TstreeError:
        """Finds each of `names` among the members of `value`, refusing a
        line that is not an object or names one of them twice."""
        if not value.is_object():
            raise _malformed(line, "not a JSON object")
        self.at = List[Int](length=len(names), fill=-1)
        for i in range(len(value.obj_keys)):
            for k in range(len(names)):
                if value.obj_keys[i] != names[k]:
                    continue
                if self.at[k] >= 0:
                    raise _malformed(
                        line, "duplicate field `" + names[k] + "`"
                    )
                self.at[k] = i


def _parse_line(line: Span[UInt8, _], number: Int) raises TstreeError -> JsonValue:
    var copy = List[UInt8](capacity=len(line))
    copy.extend(line)
    try:
        return parse_json_bytes(copy)
    except e:
        raise _malformed(number, String(e))


def _is_set(value: JsonValue, at: Int) -> Bool:
    """Whether member `at` (or -1) is present and not null: null reads as
    absent."""
    return at >= 0 and not value.children[at].is_null()


def _string(
    value: JsonValue, at: Int, name: String, line: Int
) raises TstreeError -> Optional[String]:
    """Member `at` as a string; none when absent or null."""
    if not _is_set(value, at):
        return None
    ref member = value.children[at]
    if not member.is_string():
        raise _malformed(line, "field `" + name + "`: expected a string")
    return member.text


def _u64(
    value: JsonValue, at: Int, name: String, line: Int
) raises TstreeError -> Optional[UInt64]:
    """Member `at` as an integer from 0 to 2^64 - 1; none when absent or
    null."""
    if not _is_set(value, at):
        return None
    ref member = value.children[at]
    if not member.is_integral_number():
        raise _not_u64(line, name)
    try:
        return member.as_uint64()
    except:
        raise _not_u64(line, name)


def _not_u64(line: Int, name: String) -> TstreeError:
    return _malformed(
        line, "field `" + name + "`: expected an integer from 0 to 2^64 - 1"
    )


def _check_header(line: Span[UInt8, _]) raises TstreeError:
    var value = _parse_line(line, 1)
    var names: List[String] = ["format", "version"]
    var members = _Members(value, names, 1)
    var format = _string(value, members.at[0], "format", 1)
    if not format:
        raise _missing(1, "header", "format")
    if format.value() != _FORMAT:
        raise _at(
            1,
            TstreeRefusal.UNKNOWN_FORMAT,
            "unknown format " + _quoted(format.value()),
        )
    var at = members.at[1]
    if not _is_set(value, at):
        raise _missing(1, "header", "version")
    ref version = value.children[at]
    if not version.is_number() or version.text != "1":
        raise _at(1, TstreeRefusal.UNSUPPORTED_VERSION, "unsupported version")


comptime _PATH = 0
comptime _KIND = 1
comptime _MODE = 2
comptime _SIZE = 3
comptime _KEY = 4
comptime _OFFSET = 5
comptime _SHA256 = 6
comptime _TARGET = 7


def _entry_of(line: Span[UInt8, _], n: Int) raises TstreeError -> ListEntry:
    var value = _parse_line(line, n)
    var names: List[String] = [
        "path",
        "kind",
        "mode",
        "size",
        "key",
        "offset",
        "sha256",
        "target",
    ]
    var members = _Members(value, names, n)
    # Every member's type in the order of the line, as the reference reader
    # reads them, before what is missing and before what they mean.
    var path = Optional[String](None)
    var kind = Optional[String](None)
    var mode = Optional[UInt64](None)
    var size = Optional[UInt64](None)
    var key = Optional[String](None)
    var offset = Optional[UInt64](None)
    var sha256 = Optional[String](None)
    var target = Optional[String](None)
    for i in range(len(value.obj_keys)):
        var k = _index_of(members, i)
        if k == _PATH:
            path = _required(value, i, "path", n)
        elif k == _KIND:
            kind = _required(value, i, "kind", n)
        elif k == _MODE:
            mode = _u64(value, i, "mode", n)
        elif k == _SIZE:
            size = _u64(value, i, "size", n)
        elif k == _KEY:
            key = _string(value, i, "key", n)
        elif k == _OFFSET:
            offset = _u64(value, i, "offset", n)
        elif k == _SHA256:
            sha256 = _string(value, i, "sha256", n)
        elif k == _TARGET:
            target = _string(value, i, "target", n)
    if not path:
        raise _malformed(n, "missing field `path`")
    if not kind:
        raise _malformed(n, "missing field `kind`")
    var the_path = path.value()
    _check_path(the_path, n)
    var the_kind = kind.value()
    if the_kind == "file":
        return _file_of(the_path^, mode, size, key, offset, sha256, n)
    if the_kind == "dir":
        return ListEntry(
            the_path^,
            ListKind.DIR,
            _mode_of(mode, "dir", n),
            0,
            None,
            None,
            String(),
        )
    if the_kind == "symlink":
        if not target:
            raise _missing(n, "symlink", "target")
        var text = target.value()
        var bytes = text.as_bytes()
        var bad = len(bytes) == 0 or len(bytes) > MAX_TARGET_BYTES
        for i in range(len(bytes)):
            if bytes[i] == 0:
                bad = True
        if bad:
            raise _at(
                n, TstreeRefusal.BAD_TARGET, "bad target of " + _quoted(the_path)
            )
        return ListEntry.symlink(the_path^, text^)
    raise _at(n, TstreeRefusal.UNKNOWN_KIND, "unknown kind " + _quoted(the_kind))


def _index_of(members: _Members, position: Int) -> Int:
    """Which known member is at `position` among the line's members, or
    -1."""
    for k in range(len(members.at)):
        if members.at[k] == position:
            return k
    return -1


def _required(
    value: JsonValue, at: Int, name: String, line: Int
) raises TstreeError -> Optional[String]:
    """Member `at`, which is present, as a string: null is not one."""
    ref member = value.children[at]
    if not member.is_string():
        raise _malformed(line, "field `" + name + "`: expected a string")
    return member.text


def _check_path(path: String, line: Int) raises TstreeError:
    """A path is 1 to 4096 bytes of names joined by `/`, each 1 to 255 bytes,
    not `.` or `..`, with no NUL."""
    var bytes = path.as_bytes()
    var ok = len(bytes) <= MAX_PATH_BYTES
    var start = 0
    for i in range(len(bytes) + 1):
        if i < len(bytes) and bytes[i] != 47:
            continue
        var name = bytes[start:i]
        if len(name) > MAX_NAME_BYTES or not _is_valid_name(name):
            ok = False
        start = i + 1
    if not ok:
        raise _at(line, TstreeRefusal.BAD_PATH, "bad path " + _quoted(path))


def _mode_of(
    bits: Optional[UInt64], what: String, line: Int
) raises TstreeError -> UInt16:
    if not bits:
        raise _missing(line, what, "mode")
    var value = bits.value()
    if value > _MODE_MAX:
        raise _at(line, TstreeRefusal.BAD_MODE, "bad mode " + String(value))
    return UInt16(value)


def _file_of(
    var path: String,
    mode: Optional[UInt64],
    size: Optional[UInt64],
    key: Optional[String],
    offset: Optional[UInt64],
    sha256: Optional[String],
    line: Int,
) raises TstreeError -> ListEntry:
    var bits = _mode_of(mode, "file", line)
    if not size:
        raise _missing(line, "file", "size")
    var length = size.value()
    var digest = Optional[TreeDigest](None)
    if sha256:
        try:
            digest = TreeDigest.from_hex(sha256.value())
        except:
            raise _at(line, TstreeRefusal.MALFORMED_DIGEST, "malformed digest")
    var source = Optional[BlobSource](None)
    if key and offset and length > 0:
        if offset.value() > UInt64.MAX - length:
            raise _at(line, TstreeRefusal.RANGE_OVERFLOW, "range overflow")
        source = BlobSource(key.value(), offset.value())
    elif key or offset or length > 0:
        raise _at(
            line,
            TstreeRefusal.KEY_AND_OFFSET,
            "a file of size 0 has no key or offset, and a larger one has both",
        )
    # A node-local tree's digest covers each file's contents, and each span is
    # checked against it as it is filled: a file with bytes needs its digest.
    if length > 0 and not digest:
        raise _missing(line, "file", "sha256")
    return ListEntry(
        path^, ListKind.FILE, bits, length, source, digest, String()
    )


# --- writing -----------------------------------------------------------------


def _push_string(mut out: String, text: String):
    """Appends `text` as a JSON string: `"` and `\\` escaped with a backslash,
    every character below U+0020 as `\\u00XX` (lowercase hex), and every other
    character as itself."""
    out += '"'
    var b = text.as_bytes()
    var start = 0
    for i in range(len(b)):
        var c = Int(b[i])
        var escape: String
        if c == 34:
            escape = '\\"'
        elif c == 92:
            escape = "\\\\"
        elif c < 32:
            escape = "\\u00" + String(chr(48 + c // 16))
            var low = c % 16
            escape += String(chr(48 + low) if low < 10 else chr(87 + low))
        else:
            continue
        out += String(StringSlice(unsafe_from_utf8=b[start:i]))
        out += escape
        start = i + 1
    out += String(StringSlice(unsafe_from_utf8=b[start : len(b)]))
    out += '"'
