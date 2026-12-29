# =============================================================================
# unicode_norm/normalize.mojo -- NFKC, Unicode Normalization Form KC.
# =============================================================================
#
# `nfkc(text)` is UAX #15's NFKC of `text` exactly as the Rust crate
# unicode-normalization 0.1.26 computes it (`str::nfkc`), over that crate's
# tables, which are Unicode 18.0.0's:
#
#   1. Decompose each code point fully: ASCII is itself; a Hangul syllable
#      splits into its jamo by arithmetic; any other code point takes its
#      compatibility decomposition where it has one, else its canonical one,
#      else is itself (decomposition_index.mojo, decomposition_chars.mojo).
#   2. Order canonically: each run of code points whose combining class is
#      not 0 (ccc_data.mojo) is sorted by class, stably, so marks of one class
#      keep their order. A code point of class 0 never moves.
#   3. Compose canonically: a starter takes each following code point it
#      composes with (composition_data.mojo, the Hangul L+V and LV+T by
#      arithmetic) unless a code point between them blocks it, one whose class
#      is 0 or not below the candidate's. Code points before the first
#      starter are left as they are.
#
# The tables are fixed-width hexadecimal records in sorted order, searched in
# place by binary search: nothing is built or kept between calls.
#
# The steps are the crate's (normalize.rs, decompose.rs, recompose.rs) in
# batch form; the code point that ends each step's state is handled as the
# crate's iterator handles it, so the output is byte for byte the crate's.
# =============================================================================

from unicode_norm.ccc_data import _CCC
from unicode_norm.composition_data import _COMPOSITION
from unicode_norm.decomposition_chars import _DECOMPOSITION_CHARS
from unicode_norm.decomposition_index import _DECOMPOSITION_INDEX

# Hangul syllables (The Unicode Standard, section 3.12).
comptime _S_BASE = 0xAC00
comptime _L_BASE = 0x1100
comptime _V_BASE = 0x1161
comptime _T_BASE = 0x11A7
comptime _L_COUNT = 19
comptime _V_COUNT = 21
comptime _T_COUNT = 28
comptime _N_COUNT = _V_COUNT * _T_COUNT
comptime _S_COUNT = _L_COUNT * _N_COUNT
comptime _S_LAST = _S_BASE + _S_COUNT - 1
comptime _L_LAST = _L_BASE + _L_COUNT - 1
comptime _V_LAST = _V_BASE + _V_COUNT - 1
comptime _T_FIRST = _T_BASE + 1
comptime _T_LAST = _T_BASE + _T_COUNT - 1

# The last ASCII code point, which decomposes to itself.
comptime _ASCII_LAST = 0x7F

# A code point in a table record: 5 hexadecimal digits, so every code point of
# a table is below this; a pair key is first * _CODE_POINT_LIMIT + second.
comptime _CODE_POINT_DIGITS = 5
comptime _CODE_POINT_LIMIT = 0x100000

# The record widths, in digits (the headers of the data files).
comptime _CCC_CLASS_DIGITS = 2
comptime _CCC_RECORD = _CODE_POINT_DIGITS + _CCC_CLASS_DIGITS
comptime _COMPOSITION_RECORD = 3 * _CODE_POINT_DIGITS
comptime _INDEX_START_DIGITS = 4
comptime _INDEX_LENGTH_DIGITS = 2
comptime _INDEX_RECORD = (
    _CODE_POINT_DIGITS + _INDEX_START_DIGITS + _INDEX_LENGTH_DIGITS
)

# The shift that puts a combining class above a position in a run's sort key:
# a run is shorter than 2^40 code points.
comptime _CLASS_SHIFT = 40
comptime _POSITION_MASK = (1 << _CLASS_SHIFT) - 1


def nfkc(text: StringSlice) -> String:
    """The NFKC form of `text` (Unicode 18.0.0), as UTF-8.

    Two texts that are the same characters typed different ways (composed or
    decomposed accents, a compatibility character or its plain form, combining
    marks in another order) have the same NFKC form, byte for byte.
    """
    var decomposed = List[Int](capacity=text.byte_length())
    for c in text.codepoints():
        _decompose(Int(c.to_u32()), decomposed)
    var classes = List[Int](capacity=len(decomposed))
    for i in range(len(decomposed)):
        classes.append(_combining_class(decomposed[i]))
    _order_canonically(decomposed, classes)
    var composed = _compose_canonically(decomposed, classes)
    var out = List[UInt8](capacity=len(composed) * 4)
    for i in range(len(composed)):
        _append_utf8(out, composed[i])
    return String(unsafe_from_utf8=Span(out))


def _hex(table: StaticString, at: Int, digits: Int) -> Int:
    """The value of the `digits` uppercase hexadecimal digits at `at`."""
    var b = table.as_bytes()
    var v = 0
    for i in range(at, at + digits):
        var d = Int(b[i])
        # '0'..'9' are 48..57, 'A'..'F' are 65..70.
        v = v * 16 + (d - 48 if d <= 57 else d - 55)
    return v


def _search(table: StaticString, record: Int, key_digits: Int, key: Int) -> Int:
    """The index of the record whose first `key_digits` digits read `key`, or
    -1 when no record does; the records are in ascending order of that key.
    """
    var lo = 0
    var hi = table.byte_length() // record
    while lo < hi:
        var mid = (lo + hi) // 2
        var k = _hex(table, mid * record, key_digits)
        if k == key:
            return mid
        if k < key:
            lo = mid + 1
        else:
            hi = mid
    return -1


def _combining_class(cp: Int) -> Int:
    """The canonical combining class of `cp`: 0 unless _CCC has a record."""
    var i = _search(_CCC, _CCC_RECORD, _CODE_POINT_DIGITS, cp)
    if i < 0:
        return 0
    return _hex(_CCC, i * _CCC_RECORD + _CODE_POINT_DIGITS, _CCC_CLASS_DIGITS)


def _decompose(cp: Int, mut out: List[Int]):
    """Append the full compatibility decomposition of `cp` to `out`."""
    if cp <= _ASCII_LAST:
        out.append(cp)
        return
    if cp >= _S_BASE and cp <= _S_LAST:
        var s = cp - _S_BASE
        out.append(_L_BASE + s // _N_COUNT)
        out.append(_V_BASE + (s % _N_COUNT) // _T_COUNT)
        var t = s % _T_COUNT
        if t > 0:
            out.append(_T_BASE + t)
        return
    var i = _search(
        _DECOMPOSITION_INDEX, _INDEX_RECORD, _CODE_POINT_DIGITS, cp
    )
    if i < 0:
        out.append(cp)
        return
    var at = i * _INDEX_RECORD + _CODE_POINT_DIGITS
    var start = _hex(_DECOMPOSITION_INDEX, at, _INDEX_START_DIGITS)
    var count = _hex(
        _DECOMPOSITION_INDEX, at + _INDEX_START_DIGITS, _INDEX_LENGTH_DIGITS
    )
    for j in range(start, start + count):
        out.append(
            _hex(
                _DECOMPOSITION_CHARS,
                j * _CODE_POINT_DIGITS,
                _CODE_POINT_DIGITS,
            )
        )


def _compose(a: Int, b: Int) -> Int:
    """The primary composite of `a` followed by `b`, or -1 when there is none.
    """
    if a >= _L_BASE and a <= _L_LAST and b >= _V_BASE and b <= _V_LAST:
        return _S_BASE + (a - _L_BASE) * _N_COUNT + (b - _V_BASE) * _T_COUNT
    if (
        a >= _S_BASE
        and a <= _S_LAST
        and b >= _T_FIRST
        and b <= _T_LAST
        and (a - _S_BASE) % _T_COUNT == 0
    ):
        return a + (b - _T_BASE)
    # Every code point of the table is below the limit, and a pair key only
    # names one pair when both are.
    if a >= _CODE_POINT_LIMIT or b >= _CODE_POINT_LIMIT:
        return -1
    var i = _search(
        _COMPOSITION,
        _COMPOSITION_RECORD,
        2 * _CODE_POINT_DIGITS,
        a * _CODE_POINT_LIMIT + b,
    )
    if i < 0:
        return -1
    return _hex(
        _COMPOSITION,
        i * _COMPOSITION_RECORD + 2 * _CODE_POINT_DIGITS,
        _CODE_POINT_DIGITS,
    )


def _order_canonically(mut cps: List[Int], mut classes: List[Int]):
    """Sort each run of code points whose class is not 0 by class, stably.

    A run's sort key is its class above its position in the run, so the keys
    are distinct and a plain sort keeps marks of one class in their order.
    """
    var n = len(cps)
    var i = 0
    while i < n:
        if classes[i] == 0:
            i += 1
            continue
        var j = i
        while j < n and classes[j] != 0:
            j += 1
        if j - i > 1:
            var keys = List[Int](capacity=j - i)
            var run = List[Int](capacity=j - i)
            for k in range(i, j):
                keys.append((classes[k] << _CLASS_SHIFT) | (k - i))
                run.append(cps[k])
            sort(keys)
            for k in range(j - i):
                cps[i + k] = run[keys[k] & _POSITION_MASK]
                classes[i + k] = keys[k] >> _CLASS_SHIFT
        i = j


def _compose_canonically(cps: List[Int], classes: List[Int]) -> List[Int]:
    """The canonical composition of `cps`, which are in canonical order.

    The state is the crate's Recompositions: the starter being composed
    (`composee`, -1 before the first), the code points held back since it
    (`held`) and the class of the last of them (`last_class`, -1 when none).
    """
    var out = List[Int](capacity=len(cps))
    var held = List[Int]()
    var composee = -1
    var last_class = -1
    for i in range(len(cps)):
        var ch = cps[i]
        var ch_class = classes[i]
        if composee < 0:
            # Before the first starter, a code point is left as it is.
            if ch_class != 0:
                out.append(ch)
            else:
                composee = ch
            continue
        if last_class < 0:
            # Nothing between the starter and `ch`.
            var r = _compose(composee, ch)
            if r >= 0:
                composee = r
            elif ch_class == 0:
                out.append(composee)
                composee = ch
            else:
                held.append(ch)
                last_class = ch_class
        elif last_class >= ch_class:
            # Blocked: a held code point of this class or above is between.
            if ch_class == 0:
                out.append(composee)
                for k in range(len(held)):
                    out.append(held[k])
                held.clear()
                composee = ch
                last_class = -1
            else:
                held.append(ch)
                last_class = ch_class
        else:
            var r = _compose(composee, ch)
            if r >= 0:
                composee = r
            else:
                held.append(ch)
                last_class = ch_class
    if composee >= 0:
        out.append(composee)
    for k in range(len(held)):
        out.append(held[k])
    return out^


def _append_utf8(mut out: List[UInt8], cp: Int):
    """Append the UTF-8 encoding of the scalar value `cp` to `out`."""
    if cp < 0x80:
        out.append(UInt8(cp))
    elif cp < 0x800:
        out.append(UInt8(0xC0 | (cp >> 6)))
        out.append(UInt8(0x80 | (cp & 0x3F)))
    elif cp < 0x10000:
        out.append(UInt8(0xE0 | (cp >> 12)))
        out.append(UInt8(0x80 | ((cp >> 6) & 0x3F)))
        out.append(UInt8(0x80 | (cp & 0x3F)))
    else:
        out.append(UInt8(0xF0 | (cp >> 18)))
        out.append(UInt8(0x80 | ((cp >> 12) & 0x3F)))
        out.append(UInt8(0x80 | ((cp >> 6) & 0x3F)))
        out.append(UInt8(0x80 | (cp & 0x3F)))
