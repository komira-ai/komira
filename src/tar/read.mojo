# =============================================================================
# tar/read.mojo — reading the entries of an archive.
# =============================================================================
#
# `TarReader` holds the bytes of an archive and gives its entries one at a
# time: each entry's kind, path, link target, mode, size, and where its data
# is (`data` gives the data itself). It reads POSIX ustar headers (the
# `prefix` field joined to the name) and GNU ones, and applies GNU long-name
# (`L`) and long-link (`K`) records to the entry after them; it gives every
# other header as an entry, PAX records (`x`, `g`) included, which it does
# not apply.
#
# It applies no rule to what an entry is: a `..` or absolute path, a link
# that leaves the tree, a set-id mode, a device, a directory with data are
# given as they are, for the caller to refuse. It refuses only an archive
# whose format is broken (`TarErrorKind`): a header or data cut short, a
# checksum that does not match, a mode or size that is no number, a record
# over the limit, two records of one kind for one entry, or a record with
# no entry after it. The data of every entry is skipped by its size,
# whatever its kind, as the Rust `tar` crate skips it.
#
# The archive ends at its first zero block or at the end of its bytes; the
# reader does not look past the zero block. A long-name record holds at
# most `max_record_bytes` (8192 by default), so a hostile archive cannot
# make the reader copy more than that for one path.
# =============================================================================

from tar.error import TarError, TarErrorKind, _read_error
from tar.header import (
    _BLOCK,
    _CHKSUM_AT,
    _LINK_AT,
    _MAGIC_AT,
    _MODE_AT,
    _NAME_LEN,
    _PREFIX_AT,
    _PREFIX_LEN,
    _SIZE_AT,
    _TYPEFLAG_AT,
    _bad_number,
    _field_bytes,
    _padded,
    _parse_number,
)
from tar.kind import TarKind

comptime MAX_RECORD_BYTES = 8192
"""The default limit on the data of a GNU long-name or long-link record."""


struct TarEntry(Copyable, Movable):
    """One entry of an archive, as its header and records give it."""

    var kind: TarKind
    var path: List[UInt8]
    """The path: a long-name record's text without its final NUL, else the
    header's name (after the `prefix` and a `/` in a POSIX ustar header),
    byte for byte."""
    var link: List[UInt8]
    """The link target: a long-link record's text without its final NUL,
    else the header's link name; empty when the header has none."""
    var mode: Int
    """The mode field as written: permission, set-id and sticky bits."""
    var size: Int
    """The size field: the bytes of data after the header."""
    var data_offset: Int
    """Where the data starts in the archive."""

    def __init__(
        out self,
        kind: TarKind,
        var path: List[UInt8],
        var link: List[UInt8],
        mode: Int,
        size: Int,
        data_offset: Int,
    ):
        self.kind = kind
        self.path = path^
        self.link = link^
        self.mode = mode
        self.size = size
        self.data_offset = data_offset

    def path_text(self) -> String:
        """The path as text; a byte that is not UTF-8 shows as U+FFFD."""
        return String(from_utf8_lossy=self.path)

    def link_text(self) -> String:
        """The link target as text; a byte that is not UTF-8 shows as
        U+FFFD."""
        return String(from_utf8_lossy=self.link)


struct TarReader(Movable):
    """The entries of the archive it holds, in order, through `next`."""

    var _archive: List[UInt8]
    var _pos: Int
    var _max_record_bytes: Int
    var _ended: Bool

    def __init__(
        out self,
        var archive: List[UInt8],
        max_record_bytes: Int = MAX_RECORD_BYTES,
    ):
        """A reader of `archive` that refuses a long-name or long-link
        record of more than `max_record_bytes` bytes."""
        self._archive = archive^
        self._pos = 0
        self._max_record_bytes = max_record_bytes
        self._ended = False

    def next(mut self) raises TarError -> Optional[TarEntry]:
        """The next entry, or none at the end of the archive (and on every
        call after it). Raises a `TarError` for a broken archive, and the
        same error again if called again."""
        if self._ended:
            return None
        var pos = self._pos
        var entry = _scan(Span(self._archive), pos, self._max_record_bytes)
        self._pos = pos
        if not entry:
            self._ended = True
        return entry^

    def data(ref self, entry: TarEntry) -> Span[UInt8, type_of(Span(self._archive)).origin]:
        """The data of `entry`, an entry this reader gave."""
        var end = min(entry.data_offset + entry.size, len(self._archive))
        var start = min(entry.data_offset, end)
        return Span(self._archive)[start:end]


def _scan(
    archive: Span[UInt8, _], mut pos: Int, max_record_bytes: Int
) raises TarError -> Optional[TarEntry]:
    """The entry whose header (or first record) is at `pos`, or none at the
    end; `pos` moves past it."""
    var n = len(archive)
    var long_name = List[UInt8]()
    var long_link = List[UInt8]()
    var has_name = False
    var has_link = False
    var record_at = -1
    while True:
        if pos == n or (n - pos >= _BLOCK and _is_zero_block(archive, pos)):
            if record_at >= 0:
                raise _read_error(
                    TarErrorKind.ORPHAN_RECORD,
                    record_at,
                    "a long-name or long-link record has no entry after it",
                )
            return None
        if n - pos < _BLOCK:
            raise _read_error(
                TarErrorKind.TRUNCATED, pos, "the archive ends inside a header"
            )
        _check_sum(archive, pos)
        var mode = _number(archive, pos + _MODE_AT, 8, pos, "mode")
        var size = _number(archive, pos + _SIZE_AT, 12, pos, "size")
        var data_at = pos + _BLOCK
        if size > n - data_at:
            raise _read_error(
                TarErrorKind.TRUNCATED,
                pos,
                String(
                    "the archive ends inside the ",
                    size,
                    " bytes of data of an entry",
                ),
            )
        var header_at = pos
        pos = min(data_at + _padded(size), n)
        var t = Int(archive[header_at + _TYPEFLAG_AT])
        if t == TarKind.GNU_LONG_NAME.typeflag or t == TarKind.GNU_LONG_LINK.typeflag:
            var is_name = t == TarKind.GNU_LONG_NAME.typeflag
            var what = String("long-link")
            if is_name:
                what = String("long-name")
            if size > max_record_bytes:
                raise _read_error(
                    TarErrorKind.RECORD_TOO_LARGE,
                    header_at,
                    String(
                        "a ",
                        what,
                        " record of ",
                        size,
                        " bytes is over the limit of ",
                        max_record_bytes,
                    ),
                )
            if (is_name and has_name) or (not is_name and has_link):
                raise _read_error(
                    TarErrorKind.DUPLICATE_RECORD,
                    header_at,
                    String("a second ", what, " record for one entry"),
                )
            var text = _record_text(archive, data_at, size)
            if is_name:
                long_name = text^
                has_name = True
            else:
                long_link = text^
                has_link = True
            if record_at < 0:
                record_at = header_at
            continue
        var path = _header_path(archive, header_at)
        if has_name:
            path = long_name^
        var link = _field_bytes(archive, header_at + _LINK_AT, _NAME_LEN)
        if has_link:
            link = long_link^
        return TarEntry(TarKind(t), path^, link^, mode, size, data_at)


def _is_zero_block(archive: Span[UInt8, _], at: Int) -> Bool:
    for i in range(at, at + _BLOCK):
        if archive[i] != 0:
            return False
    return True


def _check_sum(archive: Span[UInt8, _], at: Int) raises TarError:
    """Refuses the header at `at` unless its checksum is the sum of its
    bytes with the checksum field taken as spaces."""
    var sum = 8 * 32
    for i in range(_BLOCK):
        if i < _CHKSUM_AT or i >= _CHKSUM_AT + 8:
            sum += Int(archive[at + i])
    if _parse_number(archive, at + _CHKSUM_AT, 8) != sum:
        raise _read_error(
            TarErrorKind.BAD_CHECKSUM,
            at,
            "the header's checksum does not match its bytes",
        )


def _number(
    archive: Span[UInt8, _], at: Int, width: Int, header: Int, field: String
) raises TarError -> Int:
    """The number in a field of the header at `header`; refused by `field`'s
    name when it is none."""
    var value = _parse_number(archive, at, width)
    if value < 0:
        raise _bad_number(header, field)
    return value


def _record_text(archive: Span[UInt8, _], at: Int, size: Int) -> List[UInt8]:
    """A long-name record's data without its final NUL (one NUL: any other
    stays)."""
    var end = at + size
    if size > 0 and archive[end - 1] == 0:
        end -= 1
    var out = List[UInt8](capacity=end - at)
    for i in range(at, end):
        out.append(archive[i])
    return out^


def _header_path(archive: Span[UInt8, _], at: Int) -> List[UInt8]:
    """The header's name, after its `prefix` and a `/` when the header is
    POSIX ustar (magic `ustar\\0`, version `00`) and the prefix is not
    empty."""
    var name = _field_bytes(archive, at, _NAME_LEN)
    if not _is_posix(archive, at):
        return name^
    var path = _field_bytes(archive, at + _PREFIX_AT, _PREFIX_LEN)
    if len(path) == 0:
        return name^
    path.append(47)  # `/`
    path.extend(name^)
    return path^


def _is_posix(archive: Span[UInt8, _], at: Int) -> Bool:
    """Whether the header at `at` has the POSIX ustar magic and version."""
    var want: List[Int] = [117, 115, 116, 97, 114, 0, 48, 48]  # ustar\0 00
    for i in range(len(want)):
        if Int(archive[at + _MAGIC_AT + i]) != want[i]:
            return False
    return True
