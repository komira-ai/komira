# =============================================================================
# app_record/nfc.mojo -- whether a text is in Unicode Normalization Form C.
# =============================================================================
#
# The record's text members must be NFC, so two equal-looking texts are equal
# code point for code point, which record equality rests on.
# `NfcCheck.is_nfc(s)` is exactly `NFC(s) == s` (UAX #15): the canonical
# decomposition of every code point (the Hangul syllables by arithmetic), the
# canonical ordering of each run of non-starters by combining class, then the
# canonical composition of the primary composites. The data is Unicode 15.1.0's (nfc_data.mojo).
#
# A text whose code points are all below U+0300 is NFC without the tables: no
# code point there has a decomposition that differs from itself under NFC or
# combines with what precedes it. An `NfcCheck` builds the tables on the
# first other text and keeps them, so one record's texts build them once.
# =============================================================================

from app_record.nfc_data import _COMBINING_CLASSES, _DECOMPOSITIONS
from app_record.text import code_points

comptime _S_BASE: Int = 0xAC00
comptime _L_BASE: Int = 0x1100
comptime _V_BASE: Int = 0x1161
comptime _T_BASE: Int = 0x11A7
comptime _L_COUNT: Int = 19
comptime _V_COUNT: Int = 21
comptime _T_COUNT: Int = 28
comptime _N_COUNT: Int = _V_COUNT * _T_COUNT
comptime _S_COUNT: Int = _L_COUNT * _N_COUNT
# The shift that packs two code points (each below 2^21) into one key.
comptime _PAIR_SHIFT: Int = 21
# The first code point that can be anything but NFC_Quick_Check=Yes with
# combining class 0 (U+0300 COMBINING GRAVE ACCENT).
comptime _FIRST_NON_TRIVIAL: Int = 0x300


struct _NfcTables(Copyable, Movable):
    # code point -> (first << 21) | second, second 0 for a singleton.
    var decomposition: Dict[Int, Int]
    # (first << 21) | second -> the primary composite.
    var composition: Dict[Int, Int]
    # code point -> its non-zero canonical combining class.
    var combining_class: Dict[Int, Int]

    def __init__(out self):
        self.decomposition = Dict[Int, Int]()
        self.composition = Dict[Int, Int]()
        self.combining_class = Dict[Int, Int]()
        self._load_decompositions()
        self._load_combining_classes()

    def _load_decompositions(mut self):
        # Entries `CP=A` or `CP=A.B`, hex, `*` after a primary composite,
        # separated by spaces.
        var b = _DECOMPOSITIONS.as_bytes()
        var i = 0
        var n = len(b)
        while i < n:
            if b[i] == UInt8(ord(" ")):
                i += 1
                continue
            var cp = 0
            while b[i] != UInt8(ord("=")):
                cp = cp * 16 + _hex_value(b[i])
                i += 1
            i += 1
            var first = 0
            while i < n and _is_hex(b[i]):
                first = first * 16 + _hex_value(b[i])
                i += 1
            var second = 0
            if i < n and b[i] == UInt8(ord(".")):
                i += 1
                while i < n and _is_hex(b[i]):
                    second = second * 16 + _hex_value(b[i])
                    i += 1
            var key = (first << _PAIR_SHIFT) | second
            self.decomposition[cp] = key
            if i < n and b[i] == UInt8(ord("*")):
                self.composition[key] = cp
                i += 1

    def _load_combining_classes(mut self):
        # Entries `CP:C` or `FIRST-LAST:C`, hex code points, decimal class.
        var b = _COMBINING_CLASSES.as_bytes()
        var i = 0
        var n = len(b)
        while i < n:
            if b[i] == UInt8(ord(" ")):
                i += 1
                continue
            var first = 0
            while _is_hex(b[i]):
                first = first * 16 + _hex_value(b[i])
                i += 1
            var last = first
            if b[i] == UInt8(ord("-")):
                i += 1
                last = 0
                while _is_hex(b[i]):
                    last = last * 16 + _hex_value(b[i])
                    i += 1
            i += 1  # the `:`
            var cls = 0
            while i < n and b[i] >= UInt8(ord("0")) and b[i] <= UInt8(ord("9")):
                cls = cls * 10 + Int(b[i] - UInt8(ord("0")))
                i += 1
            for cp in range(first, last + 1):
                self.combining_class[cp] = cls

    def ccc(self, cp: Int) -> Int:
        var v = self.combining_class.get(cp)
        if v:
            return v.value()
        return 0

    def decompose_into(self, cp: Int, mut out: List[Int]):
        if cp >= _S_BASE and cp < _S_BASE + _S_COUNT:
            var s = cp - _S_BASE
            out.append(_L_BASE + s // _N_COUNT)
            out.append(_V_BASE + (s % _N_COUNT) // _T_COUNT)
            var t = s % _T_COUNT
            if t != 0:
                out.append(_T_BASE + t)
            return
        var d = self.decomposition.get(cp)
        if not d:
            out.append(cp)
            return
        var key = d.value()
        self.decompose_into(key >> _PAIR_SHIFT, out)
        var second = key & ((1 << _PAIR_SHIFT) - 1)
        if second != 0:
            self.decompose_into(second, out)

    def compose_pair(self, first: Int, second: Int) -> Int:
        """The primary composite of `first` and `second`, or -1."""
        if first >= _L_BASE and first < _L_BASE + _L_COUNT:
            if second >= _V_BASE and second < _V_BASE + _V_COUNT:
                return _S_BASE + ((first - _L_BASE) * _V_COUNT + (second - _V_BASE)) * _T_COUNT
            return -1
        if first >= _S_BASE and first < _S_BASE + _S_COUNT and (first - _S_BASE) % _T_COUNT == 0:
            if second > _T_BASE and second < _T_BASE + _T_COUNT:
                return first + (second - _T_BASE)
            return -1
        var c = self.composition.get((first << _PAIR_SHIFT) | second)
        if c:
            return c.value()
        return -1


def _is_hex(c: UInt8) -> Bool:
    return (c >= UInt8(ord("0")) and c <= UInt8(ord("9"))) or (
        c >= UInt8(ord("A")) and c <= UInt8(ord("F"))
    )


def _hex_value(c: UInt8) -> Int:
    if c <= UInt8(ord("9")):
        return Int(c - UInt8(ord("0")))
    return Int(c - UInt8(ord("A"))) + 10


def _nfc(tables: _NfcTables, cps: List[Int]) -> List[Int]:
    # Canonical decomposition.
    var d = List[Int]()
    for i in range(len(cps)):
        tables.decompose_into(cps[i], d)
    # Canonical ordering: a stable insertion sort of each run of non-starters
    # by combining class.
    for i in range(1, len(d)):
        var c = tables.ccc(d[i])
        if c == 0:
            continue
        var j = i
        while j > 0:
            var prev = tables.ccc(d[j - 1])
            if prev <= c:
                break
            var tmp = d[j - 1]
            d[j - 1] = d[j]
            d[j] = tmp
            j -= 1
    # Canonical composition, as in the sample code of UAX #15, section 1.3.
    # `d` is not empty: `cps` holds a code point at or above U+0300.
    var starter_pos = 0
    var starter = d[0]
    var last_class = tables.ccc(starter)
    if last_class != 0:
        # No starter yet: nothing may compose with the first code point.
        last_class = 256
    var out_len = 1
    for i in range(1, len(d)):
        var ch = d[i]
        var ch_class = tables.ccc(ch)
        var composite = tables.compose_pair(starter, ch)
        if composite >= 0 and (last_class < ch_class or last_class == 0):
            d[starter_pos] = composite
            starter = composite
            continue
        if ch_class == 0:
            starter_pos = out_len
            starter = ch
        last_class = ch_class
        d[out_len] = ch
        out_len += 1
    var out = List[Int]()
    for i in range(out_len):
        out.append(d[i])
    return out^


struct NfcCheck(Movable):
    """Whether texts are in Normalization Form C. The Unicode tables are built
    on the first text that needs them and kept for the next ones."""

    var _tables: Optional[_NfcTables]

    def __init__(out self):
        self._tables = Optional[_NfcTables]()

    def is_nfc(mut self, s: String) -> Bool:
        """True when `s` is in Normalization Form C: `NFC(s) == s`."""
        var cps = code_points(s)
        var trivial = True
        for i in range(len(cps)):
            if cps[i] >= _FIRST_NON_TRIVIAL:
                trivial = False
                break
        if trivial:
            return True
        if not self._tables:
            self._tables = Optional[_NfcTables](_NfcTables())
        var normal = _nfc(self._tables.value(), cps)
        if len(normal) != len(cps):
            return False
        for i in range(len(cps)):
            if normal[i] != cps[i]:
                return False
        return True
