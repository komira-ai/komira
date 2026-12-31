# =============================================================================
# tstree_codec/util.mojo — what every format of the package reads and writes
# with: little-endian numbers, UTF-8 and name checks, bytewise order, and the
# text of a refusal.
# =============================================================================

from tstr_codec import TreeDigest


comptime _EMPTY_SHA256: List[UInt8] = [
    0xE3, 0xB0, 0xC4, 0x42, 0x98, 0xFC, 0x1C, 0x14,
    0x9A, 0xFB, 0xF4, 0xC8, 0x99, 0x6F, 0xB9, 0x24,
    0x27, 0xAE, 0x41, 0xE4, 0x64, 0x9B, 0x93, 0x4C,
    0xA4, 0x95, 0x99, 0x1B, 0x78, 0x52, 0xB8, 0x55,
]  # fmt: skip
"""The SHA-256 of no bytes: the contents of every file of size 0."""


def _empty_sha256() -> TreeDigest:
    """The SHA-256 of no bytes."""
    var bytes = materialize[_EMPTY_SHA256]()
    return TreeDigest.from_bytes(Span(bytes)).value()


def _is_empty_sha256(bytes: Span[UInt8, _], at: Int) -> Bool:
    """Whether the 32 bytes at `at` of `bytes`, which the caller has bounded,
    are the SHA-256 of no bytes."""
    var empty = materialize[_EMPTY_SHA256]()
    for i in range(32):
        if bytes[at + i] != empty[i]:
            return False
    return True


def _digest_at(bytes: Span[UInt8, _], at: Int) -> TreeDigest:
    """The digest of the 32 bytes at `at` of `bytes`, which the caller has
    bounded."""
    return TreeDigest.from_bytes(bytes[at : at + 32]).value()


# --- little-endian numbers ---------------------------------------------------


def _le_u16(bytes: Span[UInt8, _], at: Int) -> UInt16:
    """The little-endian `u16` at `at`, which the caller has bounded."""
    return UInt16(bytes[at]) | (UInt16(bytes[at + 1]) << 8)


def _le_u32(bytes: Span[UInt8, _], at: Int) -> UInt32:
    """The little-endian `u32` at `at`, which the caller has bounded."""
    var out = UInt32(0)
    for i in range(4):
        out |= UInt32(bytes[at + i]) << UInt32(8 * i)
    return out


def _le_u64(bytes: Span[UInt8, _], at: Int) -> UInt64:
    """The little-endian `u64` at `at`, which the caller has bounded."""
    var out = UInt64(0)
    for i in range(8):
        out |= UInt64(bytes[at + i]) << UInt64(8 * i)
    return out


def _put_u16(mut out: List[UInt8], value: UInt16):
    out.append(UInt8(value & 0xFF))
    out.append(UInt8(value >> 8))


def _put_u32(mut out: List[UInt8], value: UInt32):
    for i in range(4):
        out.append(UInt8((value >> UInt32(8 * i)) & 0xFF))


def _put_u64(mut out: List[UInt8], value: UInt64):
    for i in range(8):
        out.append(UInt8((value >> UInt64(8 * i)) & 0xFF))


def _set_u32(mut out: List[UInt8], at: Int, value: UInt32):
    for i in range(4):
        out[at + i] = UInt8((value >> UInt32(8 * i)) & 0xFF)


def _set_u64(mut out: List[UInt8], at: Int, value: UInt64):
    for i in range(8):
        out[at + i] = UInt8((value >> UInt64(8 * i)) & 0xFF)


def _align8(at: Int) -> Int:
    """`at` rounded up to a multiple of 8."""
    return (at + 7) // 8 * 8


def _add_fits(a: UInt64, b: UInt64) -> Bool:
    """Whether `a + b` fits in 64 bits."""
    return a <= UInt64.MAX - b


# --- text --------------------------------------------------------------------


def _text(bytes: Span[UInt8, _]) -> String:
    """`bytes`, which the caller has checked to be UTF-8, as text."""
    return String(StringSlice(unsafe_from_utf8=bytes))


def _is_utf8(bytes: Span[UInt8, _]) -> Bool:
    """Whether `bytes` are UTF-8 as RFC 3629 defines it (and Rust's
    `str::from_utf8` reads it): no overlong form, no surrogate (U+D800 to
    U+DFFF), nothing above U+10FFFF, no cut sequence."""
    var i = 0
    var end = len(bytes)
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


def _is_valid_name(name: Span[UInt8, _]) -> Bool:
    """Whether `name` may name an entry: not empty, not `.` or `..`, and no
    `/` and no NUL. (Its UTF-8 is the caller's to check.) A name beginning
    `.wh.` is a name like any other."""
    var n = len(name)
    if n == 0:
        return False
    if name[0] == 46 and (n == 1 or (n == 2 and name[1] == 46)):
        return False
    for i in range(n):
        if name[i] == 47 or name[i] == 0:
            return False
    return True


def _compare(a: Span[UInt8, _], b: Span[UInt8, _]) -> Int:
    """-1, 0 or 1 as `a` sorts before, as or after `b`, bytewise (a prefix
    first)."""
    var n = min(len(a), len(b))
    for i in range(n):
        if a[i] != b[i]:
            return -1 if a[i] < b[i] else 1
    if len(a) == len(b):
        return 0
    return -1 if len(a) < len(b) else 1


def _quoted(text: String) -> String:
    """`text` in double quotes, as tierstore's messages write a name (Rust's
    `{:?}`): a quote, a backslash, NUL, tab, newline and carriage return as
    `\\"`, `\\\\`, `\\0`, `\\t`, `\\n`, `\\r`, and any other ASCII control
    character as `\\u{hex}`."""
    var out = String('"')
    var b = text.as_bytes()
    var start = 0
    for i in range(len(b)):
        var c = Int(b[i])
        var escape: String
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
            escape = "\\u{" + _hex(UInt64(c)) + "}"
        else:
            continue
        out += String(StringSlice(unsafe_from_utf8=b[start:i]))
        out += escape
        start = i + 1
    out += String(StringSlice(unsafe_from_utf8=b[start : len(b)]))
    out += '"'
    return out^


def _hex(value: UInt64) -> String:
    """`value` in lowercase hex digits, with no leading zero (Rust's
    `{:x}`)."""
    var digits = String()
    var v = value
    while True:
        var d = Int(v % 16)
        digits = String(chr(48 + d) if d < 10 else chr(87 + d)) + digits.copy()
        v //= 16
        if v == 0:
            break
    return digits^


def _hex8(value: UInt32) -> String:
    """`value` as exactly 8 lowercase hex digits (Rust's `{:08x}`)."""
    var digits = _hex(UInt64(value))
    while digits.byte_length() < 8:
        digits = "0" + digits.copy()
    return digits^


# --- order -------------------------------------------------------------------


trait _Ordered(Copyable, Movable):
    """A value a stable sort orders."""

    def _before(self, other: Self) -> Bool:
        """Whether `self` sorts strictly before `other`."""
        ...


@fieldwise_init
struct _Bytes(_Ordered):
    """A text ordered bytewise, a prefix first: the order of tierstore's
    paths, names and keys (Rust's `str` order)."""

    var text: String

    def _before(self, other: Self) -> Bool:
        return _compare(self.text.as_bytes(), other.text.as_bytes()) < 0


def _stable_order[T: _Ordered](items: List[T]) -> List[Int]:
    """The positions of `items` in sorted order, items that sort the same in
    their order in `items`: a merge sort, bottom up."""
    var n = len(items)
    var order = List[Int](capacity=n)
    for i in range(n):
        order.append(i)
    var scratch = order.copy()
    var width = 1
    while width < n:
        var lo = 0
        while lo < n:
            var mid = min(lo + width, n)
            var hi = min(lo + 2 * width, n)
            var a = lo
            var b = mid
            for k in range(lo, hi):
                # Take from the right run only when its head sorts strictly
                # before the left's: what sorts the same keeps its order.
                if a < mid and (b >= hi or not items[order[b]]._before(
                    items[order[a]]
                )):
                    scratch[k] = order[a]
                    a += 1
                else:
                    scratch[k] = order[b]
                    b += 1
            lo = hi
        var merged = scratch^
        scratch = order^
        order = merged^
        width *= 2
    return order^


def _bytewise_order(texts: List[String]) -> List[Int]:
    """The positions of `texts` in bytewise order, stable."""
    var items = List[_Bytes](capacity=len(texts))
    for i in range(len(texts)):
        items.append(_Bytes(texts[i]))
    return _stable_order(items)
