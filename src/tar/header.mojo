# =============================================================================
# tar/header.mojo — the 512-byte header block: where its fields are, how its
# numbers are written and read, and its checksum.
# =============================================================================
#
# The layout is POSIX ustar's, which GNU shares up to the magic:
#
#   name 0..100   mode 100..108   uid 108..116   gid 116..124
#   size 124..136 mtime 136..148  chksum 148..156 typeflag 156
#   linkname 157..257   magic 257..263   version 263..265
#   uname 265..297 gname 297..329 devmajor 329..337 devminor 337..345
#   prefix 345..500 (POSIX ustar only; GNU keeps other fields there)
#
# Numbers are written as the Rust `tar` crate writes them: octal digits,
# right-aligned with leading zeros and a final NUL, while they fit the
# field (8^7 for an 8-byte field, 8^11 for a 12-byte one); from there, as a
# base-256 number: the field's last 8 bytes big-endian, the rest zero, the
# first byte's high bit set. The checksum is written the same way: seven
# octal digits and a NUL, as the crate writes it (POSIX's six digits, a NUL
# and a space read the same).
#
# The reader reads a number as the crate does: base-256 when the first
# byte's high bit is set; otherwise the bytes up to the first NUL, with
# white space at both ends trimmed, as octal digits.
# =============================================================================

from tar.error import TarError, TarErrorKind, _read_error

comptime _BLOCK = 512
comptime _NAME_LEN = 100
comptime _MODE_AT = 100
comptime _UID_AT = 108
comptime _GID_AT = 116
comptime _SIZE_AT = 124
comptime _MTIME_AT = 136
comptime _CHKSUM_AT = 148
comptime _TYPEFLAG_AT = 156
comptime _LINK_AT = 157
comptime _MAGIC_AT = 257
comptime _PREFIX_AT = 345
comptime _PREFIX_LEN = 155
comptime _INT_MAX = 9223372036854775807


def _padded(size: Int) -> Int:
    """`size` rounded up to a whole number of blocks."""
    return (size + _BLOCK - 1) // _BLOCK * _BLOCK


def _put_text(mut block: List[UInt8], at: Int, text: Span[UInt8, _]):
    """Copies `text` to `block` from `at` (the caller has cut it to the
    field)."""
    for i in range(len(text)):
        block[at + i] = text[i]


def _put_number(mut block: List[UInt8], at: Int, width: Int, value: Int):
    """Writes `value` (not negative) into the field of `width` bytes at
    `at`: octal when it fits, base-256 from there."""
    var limit = 1 << (3 * (width - 1))
    if value < limit:
        var v = value
        var i = at + width - 2
        while i >= at:
            block[i] = UInt8(48 + v % 8)
            v //= 8
            i -= 1
        block[at + width - 1] = 0
        return
    for i in range(at, at + width - 8):
        block[i] = 0
    for i in range(8):
        block[at + width - 1 - i] = UInt8((value >> (8 * i)) & 0xFF)
    block[at] = block[at] | 0x80


def _seal(mut block: List[UInt8], at: Int):
    """Writes the checksum of the header at `at`: the sum of its bytes with
    the checksum field taken as spaces, as seven octal digits and a NUL."""
    var sum = 8 * 32
    for i in range(_BLOCK):
        if i < _CHKSUM_AT or i >= _CHKSUM_AT + 8:
            sum += Int(block[at + i])
    _put_number(block, at + _CHKSUM_AT, 8, sum)


def _is_space(c: Int) -> Bool:
    return c == 32 or (c >= 9 and c <= 13)


def _parse_number(archive: Span[UInt8, _], at: Int, width: Int) -> Int:
    """The number in the field of `width` bytes at `at`, or -1 when it is
    none: empty, not octal, negative, or over a 64-bit signed integer."""
    var first = Int(archive[at])
    if first & 0x80 != 0:
        if first & 0x40 != 0:
            return -1
        var value = first & 0x3F
        for i in range(at + 1, at + width):
            if value > (_INT_MAX >> 8):
                return -1
            value = (value << 8) | Int(archive[i])
        return value
    var end = at
    while end < at + width and archive[end] != 0:
        end += 1
    var start = at
    while start < end and _is_space(Int(archive[start])):
        start += 1
    while end > start and _is_space(Int(archive[end - 1])):
        end -= 1
    if start == end:
        return -1
    var value = 0
    for i in range(start, end):
        var c = Int(archive[i])
        if c < 48 or c > 55:
            return -1
        value = value * 8 + c - 48
    return value


def _bad_number(header: Int, field: String) -> TarError:
    return _read_error(
        TarErrorKind.BAD_NUMBER,
        header,
        String("the ", field, " field is not a number"),
    )


def _field_bytes(archive: Span[UInt8, _], at: Int, width: Int) -> List[UInt8]:
    """The bytes of a text field up to its first NUL."""
    var out = List[UInt8]()
    var i = at
    while i < at + width and archive[i] != 0:
        out.append(archive[i])
        i += 1
    return out^
