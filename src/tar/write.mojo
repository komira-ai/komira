# =============================================================================
# tar/write.mojo — writing entries.
# =============================================================================
#
# `write_entry` appends one entry to the bytes of an archive: its header,
# its data, and the zeros that pad the data to a block. `write_end` appends
# the two zero blocks that end an archive. Each checks its entry before it
# writes a byte, so a refused entry leaves the archive as it was.
#
# Two formats:
#
#   * GNU (the default): the magic `ustar ` and the version ` \0`. A path or
#     a link target over 100 bytes is written first as a GNU record, `L`
#     for the path and then `K` for the target: a header named
#     `././@LongLink`, mode 0644, owner 0:0, time 0, whose data is the text
#     and one NUL; the entry's own header holds the text's first 100 bytes.
#     This is what jobscheduler's Rust bundle packer writes.
#   * USTAR: the magic `ustar\0` and the version `00`. A path over 100 bytes
#     is split at its last `/` that leaves at most 155 bytes before it: the
#     part before goes in the `prefix` field, the part after (at most 100
#     bytes) in the name. A path no split fits, and a link target over 100
#     bytes, are refused.
#
# The user and group names and the device numbers are left empty. The
# writer applies no rule to a path or a target beyond what a header can
# hold: it is not empty and holds no NUL byte.
# =============================================================================

from tar.error import TarError, TarErrorKind, _write_error
from tar.header import (
    _BLOCK,
    _CHKSUM_AT,
    _GID_AT,
    _INT_MAX,
    _LINK_AT,
    _MAGIC_AT,
    _MODE_AT,
    _MTIME_AT,
    _NAME_LEN,
    _PREFIX_AT,
    _PREFIX_LEN,
    _SIZE_AT,
    _TYPEFLAG_AT,
    _UID_AT,
    _put_number,
    _put_text,
    _seal,
)
from tar.kind import TarKind

comptime _MAX_MODE = 0o7777
comptime _MAX_OWNER = (1 << 62) - 1
"""The largest owner an 8-byte field holds as base-256: one more sets the
bit a reader takes as the sign."""
comptime _LONG_LINK_NAME = "././@LongLink"


@fieldwise_init
struct TarFormat(Equatable, ImplicitlyCopyable):
    """The header format `write_entry` writes: `GNU` (the default, with GNU
    long-name records) or `USTAR` (POSIX, with the `prefix` field)."""

    var _value: Int

    comptime GNU = TarFormat(0)
    comptime USTAR = TarFormat(1)

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value


struct TarHeader(Copyable, Movable):
    """What `write_entry` writes in an entry's header. The size is the
    length of the data it is given."""

    var path: String
    var kind: TarKind
    var mode: Int
    """The permission, set-id and sticky bits: 0 to 0o7777."""
    var link: String
    """The link target of a symlink or a hard link; empty otherwise."""
    var uid: Int
    var gid: Int
    var mtime: Int
    """Seconds since the epoch."""

    def __init__(
        out self,
        path: String,
        kind: TarKind,
        mode: Int,
        link: String = "",
        uid: Int = 0,
        gid: Int = 0,
        mtime: Int = 0,
    ):
        self.path = path.copy()
        self.kind = kind
        self.mode = mode
        self.link = link.copy()
        self.uid = uid
        self.gid = gid
        self.mtime = mtime


def write_entry(
    mut out: List[UInt8],
    header: TarHeader,
    data: Span[UInt8, _],
    format: TarFormat = TarFormat.GNU,
) raises TarError:
    """Appends the entry `header` with `data` to `out`, in `format`. Raises
    a `TarError` and writes nothing for an empty path, a NUL byte in the
    path or the target, a mode outside 0 to 0o7777, a negative owner or
    time, an owner of 2^62 or more (its base-256 field would read as
    negative), and in `USTAR` a path or a target that does not fit."""
    var path = header.path.as_bytes()
    var link = header.link.as_bytes()
    _check(header)
    var name_at = 0
    var prefix_len = 0
    if format == TarFormat.USTAR:
        if len(link) > _NAME_LEN:
            raise _write_error(
                TarErrorKind.NAME_TOO_LONG,
                String(
                    "the link target of '",
                    header.path,
                    "' is ",
                    len(link),
                    " bytes, over the 100 of a ustar header",
                ),
            )
        if len(path) > _NAME_LEN:
            var cut = _ustar_split(path)
            if cut < 0:
                raise _write_error(
                    TarErrorKind.NAME_TOO_LONG,
                    String("the path '", header.path, "' does not fit a ustar header"),
                )
            name_at = cut + 1
            prefix_len = cut
    else:
        _long_record(out, TarKind.GNU_LONG_NAME, path)
        _long_record(out, TarKind.GNU_LONG_LINK, link)
    var block = _block(header.kind, header.mode, len(data), format)
    _put_text(block, 0, path[name_at : min(len(path), name_at + _NAME_LEN)])
    _put_text(block, _LINK_AT, link[0 : min(len(link), _NAME_LEN)])
    _put_text(block, _PREFIX_AT, path[0:prefix_len])
    _put_number(block, _UID_AT, 8, header.uid)
    _put_number(block, _GID_AT, 8, header.gid)
    _put_number(block, _MTIME_AT, 12, header.mtime)
    _seal(block, 0)
    out.extend(block^)
    out.extend(data)
    _pad(out, len(data))


def write_end(mut out: List[UInt8]):
    """Appends the two zero blocks that end an archive."""
    for _ in range(2 * _BLOCK):
        out.append(0)


def _check(header: TarHeader) raises TarError:
    """Refuses what a header cannot hold."""
    var path = header.path.as_bytes()
    if len(path) == 0:
        raise _write_error(TarErrorKind.INVALID_NAME, "an entry's path is empty")
    if _has_nul(path):
        raise _write_error(
            TarErrorKind.INVALID_NAME,
            String("the path '", header.path, "' holds a NUL byte"),
        )
    if _has_nul(header.link.as_bytes()):
        raise _write_error(
            TarErrorKind.INVALID_NAME,
            String("the link target of '", header.path, "' holds a NUL byte"),
        )
    if header.mode < 0 or header.mode > _MAX_MODE:
        raise _write_error(
            TarErrorKind.BAD_FIELD,
            String(
                "the mode ", header.mode, " of '", header.path, "' is not within 0o7777"
            ),
        )
    _in_range(header.uid, "uid", header.path, _MAX_OWNER)
    _in_range(header.gid, "gid", header.path, _MAX_OWNER)
    _in_range(header.mtime, "mtime", header.path, _INT_MAX)


def _in_range(value: Int, field: String, path: String, top: Int) raises TarError:
    """Refuses a negative `value`, and one over `top`."""
    if value < 0:
        raise _write_error(
            TarErrorKind.BAD_FIELD,
            String("the ", field, " ", value, " of '", path, "' is negative"),
        )
    if value > top:
        raise _write_error(
            TarErrorKind.BAD_FIELD,
            String(
                "the ", field, " ", value, " of '", path, "' is over ", top,
                ", the largest its field holds",
            ),
        )


def _has_nul(text: Span[UInt8, _]) -> Bool:
    for i in range(len(text)):
        if text[i] == 0:
            return True
    return False


def _ustar_split(path: Span[UInt8, _]) -> Int:
    """The index of the `/` a ustar header splits `path` at: the last one
    that leaves at most 155 bytes before it, with at least one byte before
    it and at most 100 after it; -1 when there is none."""
    var i = min(len(path) - 1, _PREFIX_LEN)
    while i > 0 and Int(path[i]) != 47:  # `/`
        i -= 1
    if i <= 0 or len(path) - i - 1 > _NAME_LEN:
        return -1
    return i


def _block(kind: TarKind, mode: Int, size: Int, format: TarFormat) -> List[UInt8]:
    """A header block with its type, mode, size and magic set, every other
    field zero (the owner and time are octal zeros)."""
    var block = List[UInt8](length=_BLOCK, fill=0)
    block[_TYPEFLAG_AT] = UInt8(kind.typeflag)
    _put_number(block, _MODE_AT, 8, mode)
    _put_number(block, _SIZE_AT, 12, size)
    _put_number(block, _UID_AT, 8, 0)
    _put_number(block, _GID_AT, 8, 0)
    _put_number(block, _MTIME_AT, 12, 0)
    # `ustar` and two spaces and a NUL (GNU), or `ustar`, a NUL and `00`.
    var magic: List[UInt8] = [117, 115, 116, 97, 114, 32, 32, 0]
    if format == TarFormat.USTAR:
        magic = [117, 115, 116, 97, 114, 0, 48, 48]
    _put_text(block, _MAGIC_AT, Span(magic))
    return block^


def _long_record(mut out: List[UInt8], kind: TarKind, text: Span[UInt8, _]):
    """The GNU record `kind` holding `text`, when `text` is over 100
    bytes."""
    if len(text) <= _NAME_LEN:
        return
    var block = _block(kind, 0o644, len(text) + 1, TarFormat.GNU)
    var name = String(_LONG_LINK_NAME)
    _put_text(block, 0, name.as_bytes())
    _seal(block, 0)
    out.extend(block^)
    out.extend(text)
    out.append(0)
    _pad(out, len(text) + 1)


def _pad(mut out: List[UInt8], size: Int):
    """The zeros after `size` bytes of data that fill its last block."""
    for _ in range((_BLOCK - size % _BLOCK) % _BLOCK):
        out.append(0)
