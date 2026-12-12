# =============================================================================
# komira_corpus_answer/corpus_answer.mojo -- an Arrow answer as the SQL
# conformance corpus writes DuckDB's answers.
# =============================================================================
#
# The corpus (src/tests/conformance/komira_sql_conformance, "The answers")
# holds each answer as DuckDB's CSV writer writes it, a TAB between cells and a
# header line. This module writes an Arrow Table or a list of RecordBatches
# in that form, spelled as the TypeScript runner's render.ts spells it
# (node/tests/conformance/render.ts), and states the line of differences.tsv
# the way that runner's `difference()` (corpus.ts) does, so a whole-corpus
# differential test compares the two byte for byte.
#
# A cell is spelled as DuckDB spells the value: NULL as an empty unquoted
# cell, the empty string as `""`, a cell holding a TAB, LF, CR or `"` quoted
# with `"` doubled; integers as digits; a decimal with exactly its scale's
# digits; a float as its shortest round-trip decimal (`0.1`, `-0.0`, `1e+300`,
# `1.5e-07`), `nan`, `-nan`, `inf` or `-inf`; booleans `true`/`false`; dates
# and timestamps in ISO form with `(BC)` after the date of a year before 1; a
# list as `[a, b]`; a BLOB with every byte outside printable ASCII, and `\`,
# `'` and `"`, as `\xHH`. A float's spelling reads its bits, so a NaN keeps its
# sign.
#
# A column of a type the corpus never answers with (float16, a struct, a map,
# an interval, a duration, a union, a fixed-size type, a view type) is refused
# by name when a row of it holds a value: it is never written as some other
# text.
#
# What differs from render.ts, because a Mojo column is not an apache-arrow
# Data: a timestamp read inside a list has no time zone (a Column keeps none
# below its Field), so it is spelled as a TIMESTAMP; a dictionary decodes
# through its value type (a string dictionary as text, an int32/int64/float32/
# float64 one as the number); the header's case-insensitive test uses
# String.lower().
# =============================================================================

from std.memory import bitcast

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.record_batch import RecordBatch
from arrow.table import Table
from byte_buffer.heap_region import HeapRegion

from ._bignat import BigNat
from ._reads import _need_values, _phys, _span, _text_of, _width


# ---------------------------------------------------------------------------
# Small text helpers
# ---------------------------------------------------------------------------


def _repeat(s: String, n: Int) -> String:
    var out = String()
    for _ in range(n):
        out += s
    return out


def _pad_left(s: String, width: Int, fill: String) -> String:
    """`s` with `fill` in front up to `width` bytes (JS padStart)."""
    return _repeat(fill, width - s.byte_length()) + s


def _pad2(n: Int) -> String:
    return _pad_left(String(n), 2, "0")


def _strip_trailing_zeros(s: String) -> String:
    var n = s.byte_length()
    var raw = s.as_bytes()
    # Callers pass digits that hold a non-zero one.
    while raw[n - 1] == 48:
        n -= 1
    return String(s[byte = 0 : n])


# ---------------------------------------------------------------------------
# Floats
# ---------------------------------------------------------------------------

# The exponents of a float's first digit DuckDB writes positionally; the rest
# take `e`.
comptime _POSITIONAL_MIN: Int = -4
comptime _POSITIONAL_MAX: Int = 15


struct FloatDigits(Copyable, Movable):
    """The significant digits of a finite non-zero float (no sign, no point)
    and the decimal exponent of the first of them."""

    var digits: String
    var exp: Int

    def __init__(out self, var digits: String, exp: Int):
        self.digits = digits^
        self.exp = exp


def _digits_of_text(text: String) -> FloatDigits:
    """The digits and first-digit exponent of a positive float's decimal text
    in any layout (`123.456`, `0.0001`, `1e-05`, `1.5e+16`), as JavaScript's
    `toExponential()` gives them."""
    var digits = List[UInt8]()
    var point = -1
    var exp10 = 0
    var negative_exp = False
    var in_exp = False
    for b in text.as_bytes():
        if in_exp:
            if b == 45:
                negative_exp = True
            elif b != 43:
                exp10 = exp10 * 10 + Int(b) - 48
        elif (b | 32) == 101:
            in_exp = True
        elif b == 46:
            point = len(digits)
        else:
            digits.append(b)
    if point < 0:
        point = len(digits)
    var lead = 0
    while digits[lead] == 48:
        lead += 1
    var first = point - 1 - lead + (-exp10 if negative_exp else exp10)
    var kept = List[UInt8]()
    for i in range(lead, len(digits)):
        kept.append(digits[i])
    return FloatDigits(_strip_trailing_zeros(_text_of(kept)), first)


def corpus_double_digits(abs_value: Float64) -> FloatDigits:
    """A finite positive DOUBLE's shortest round-trip digits, which is DuckDB's
    spelling and JavaScript's `toExponential()`."""
    return _digits_of_text(String(abs_value))


def _carry_one(mut digits: List[UInt8]) -> Bool:
    """Add one to the decimal digits; True when a digit was added in front."""
    var i = len(digits) - 1
    while i >= 0:
        if digits[i] == 57:
            digits[i] = 48
            i -= 1
        else:
            digits[i] += 1
            return False
    digits.insert(0, 49)
    return True


def corpus_float32_digits(bits: UInt32) -> FloatDigits:
    """A finite non-zero FLOAT's digits as DuckDB writes them: the shortest
    that read back as the float, found as DuckDB's formatter finds them, which
    gives up and writes the float widened to a DOUBLE where its answer is not
    sure. The digits of the exact value are taken one at a time; at each count
    the value cut there and the next decimal up are the candidates, and one is
    taken when it lies strictly inside the interval of reals that round to the
    float, the closer one when both do. A candidate on an end of the interval,
    or two equally close, is where the search gives up: 1378041.75 (a tie of
    1378041.7 and 1378041.8) and 155616608.0 (155616600 is an end) are written
    from the DOUBLE. The sign bit is ignored. All arithmetic is exact (BigNat).
    """
    var biased = Int((bits >> 23) & 0xFF)
    var fraction = UInt64(bits & 0x7FFFFF)
    var m = fraction if biased == 0 else (fraction | 0x800000)
    var e = (1 if biased == 0 else biased) - 150
    # The gap to the float below is half the gap above at a power of two, but
    # the least normal one.
    var narrow_below = fraction == 0 and biased > 1
    var wide = corpus_double_digits(
        Float64(bitcast[DType.float32](bits & 0x7FFFFFFF))
    )
    # The exponent of the first significant digit: the DOUBLE's spelling of a
    # FLOAT has it, since no FLOAT but a power of ten itself is near enough
    # one for that spelling to round across it.
    var q0 = wide.exp
    # In units of 2^(e-2): the value is 4m, the gap above 2, the gap below 1
    # or 2. Dividing by 10^q0 (the step of the first digit) puts the powers of
    # two and of ten on whichever side keeps them whole numbers: `rest` is the
    # value over `step`, `above` and `below` over `step` likewise, and every
    # later digit multiplies the three by ten.
    var rest = BigNat.from_u64(4 * m)
    var above = BigNat.from_u64(2)
    var below = BigNat.from_u64(UInt64(1) if narrow_below else UInt64(2))
    var step = BigNat.from_u64(1)
    var shift = e - 2
    rest.shl(shift)
    above.shl(shift)
    below.shl(shift)
    step.shl(-shift)
    step.mul_pow5(max(q0, 0))
    step.shl(max(q0, 0))
    rest.mul_pow5(max(-q0, 0))
    rest.shl(max(-q0, 0))
    above.mul_pow5(max(-q0, 0))
    above.shl(max(-q0, 0))
    below.mul_pow5(max(-q0, 0))
    below.shl(max(-q0, 0))
    var head = List[UInt8]()
    var first = True
    while True:
        if not first:
            rest.mul_small(10)
            above.mul_small(10)
            below.mul_small(10)
        first = False
        var digit: UInt8 = 48
        while rest.cmp(step) >= 0:
            rest.sub(step)
            digit += 1
        head.append(digit)
        # `rest` is now the distance of the cut value above the float's value
        # (dLow); dHigh is how far the next decimal up lies above it.
        var d_high = step.copy()
        d_high.sub(rest)
        if not rest.is_zero() and (
            rest.cmp(below) == 0 or d_high.cmp(above) == 0
        ):
            # A candidate on an end of the interval: the search gives up.
            return wide^
        var low = rest.cmp(below) < 0
        var high = d_high.cmp(above) < 0
        # The cut value is taken when it is the only candidate inside the
        # interval or the nearer of two; the next decimal up in the other
        # cases.
        var closer = 1
        if low:
            closer = -1
            if high:
                closer = rest.cmp(d_high)
        if closer < 0:
            return FloatDigits(_text_of(head), q0)
        if closer == 0:
            # Two candidates equally close: the search gives up.
            return wide^
        if low or high:
            # A carry (9.99 up to 10.0) adds a digit in front.
            var wider = _carry_one(head)
            return FloatDigits(_text_of(head), q0 + (1 if wider else 0))


def corpus_float_layout(digits: String, exp: Int) -> String:
    """The shortest round-trip spelling of a finite non-zero float, laid out as
    DuckDB lays it out: positional when the exponent of its first digit is
    from -4 to 15, with `.0` after a whole number; else one digit, the rest
    after a point, and `e` with a sign and at least two digits."""
    var trimmed = _strip_trailing_zeros(digits)
    var n = trimmed.byte_length()
    if exp < _POSITIONAL_MIN or exp > _POSITIONAL_MAX:
        var rest = String(trimmed[byte = 1 : n])
        var out = String(trimmed[byte = 0 : 1])
        if rest.byte_length() > 0:
            out += "." + rest
        var sign = "-" if exp < 0 else "+"
        var mag = exp if exp >= 0 else -exp
        return out + "e" + sign + _pad2(mag)
    if exp < 0:
        return "0." + _repeat("0", -exp - 1) + trimmed
    if n <= exp + 1:
        return trimmed + _repeat("0", exp + 1 - n) + ".0"
    return String(trimmed[byte = 0 : exp + 1]) + "." + String(trimmed[byte = exp + 1 : n])


def corpus_float_text(bits: UInt64, single: Bool) -> String:
    """A float's spelling from its bits (the low 32 of them when `single`): a
    NaN, an infinity and a zero keep the sign their bits hold."""
    var abs_mask: UInt64 = 0x7FFFFFFF if single else 0x7FFFFFFFFFFFFFFF
    var inf_bits: UInt64 = 0x7F800000 if single else 0x7FF0000000000000
    var abs_bits = bits & abs_mask
    var sign = String("")
    if (bits >> UInt64(31 if single else 63)) & 1 == 1:
        sign = String("-")
    if abs_bits > inf_bits:
        return sign + "nan"
    if abs_bits == inf_bits:
        return sign + "inf"
    if abs_bits == 0:
        return sign + "0.0"
    if single:
        var s = corpus_float32_digits(UInt32(abs_bits))
        return sign + corpus_float_layout(s.digits, s.exp)
    var d = corpus_double_digits(bitcast[DType.float64](abs_bits))
    return sign + corpus_float_layout(d.digits, d.exp)


# ---------------------------------------------------------------------------
# Decimals, dates and times
# ---------------------------------------------------------------------------


def corpus_decimal_text(negative: Bool, magnitude: String, scale: Int) -> String:
    """The integer whose decimal digits are `magnitude` (sign in `negative`)
    written with `scale` digits after the point; a scale below 1 writes
    `-scale` zeros after the digits."""
    var sign = String("-") if negative else String("")
    if scale <= 0:
        return sign + magnitude + _repeat("0", -scale)
    var padded = _pad_left(magnitude, scale + 1, "0")
    var point = padded.byte_length() - scale
    return sign + String(padded[byte = 0 : point]) + "." + String(
        padded[byte = point : padded.byte_length()]
    )


def _civil(days: Int) -> Tuple[Int, Int, Int]:
    """The proleptic Gregorian (year, month, day) of a count of days since
    1970-01-01 (Howard Hinnant's days_from_civil inverse)."""
    var z = days + 719468
    var era = z // 146097
    var doe = z - era * 146097
    var yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
    var doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
    var mp = (5 * doy + 2) // 153
    var day = doy - (153 * mp + 2) // 5 + 1
    var month = mp + 3 if mp < 10 else mp - 9
    var year = yoe + era * 400 + (1 if month <= 2 else 0)
    return (year, month, day)


def corpus_date_text(days: Int) -> String:
    """A count of days since the epoch as DuckDB writes a DATE: `YYYY-MM-DD`,
    with ` (BC)` and the year counted back for a year before 1."""
    var c = _civil(days)
    var bc = c[0] <= 0
    var y = 1 - c[0] if bc else c[0]
    var text = _pad_left(String(y), 4, "0") + "-" + _pad2(c[1]) + "-" + _pad2(c[2])
    if bc:
        return text + " (BC)"
    return text


def _clock_text(ticks: Int, per_second: Int) -> String:
    """A time of day in ticks as `HH:MM:SS`, with its fraction's trailing zeros
    dropped."""
    var seconds = ticks // per_second
    var fraction = ticks % per_second
    var hms = (
        _pad2(seconds // 3600) + ":" + _pad2((seconds // 60) % 60) + ":"
        + _pad2(seconds % 60)
    )
    if fraction == 0:
        return hms
    var width = String(per_second).byte_length() - 1
    return hms + "." + _strip_trailing_zeros(_pad_left(String(fraction), width, "0"))


def corpus_timestamp_text(ticks: Int, per_second: Int, zoned: Bool) -> String:
    """A count of ticks since the epoch (`per_second` of them in a second: 1,
    1000, 1000000 or 1000000000) as DuckDB writes a TIMESTAMP, `+00` after it
    for a TIMESTAMPTZ (`zoned`)."""
    var per_day = per_second * 86400
    var days = ticks // per_day
    var clock = _clock_text(ticks - days * per_day, per_second)
    return corpus_date_text(days) + " " + clock + ("+00" if zoned else "")


def corpus_time_text(ticks: Int, per_second: Int) -> String:
    """A time of day in ticks as DuckDB writes a TIME."""
    return _clock_text(ticks, per_second)


# ---------------------------------------------------------------------------
# Text cells
# ---------------------------------------------------------------------------


def corpus_blob_text(bytes: List[UInt8]) -> String:
    """A BLOB's bytes as DuckDB writes them: printable ASCII but `\\`, `'` and
    `"` as is, the rest `\\xHH` (upper-case hex)."""
    var digits = "0123456789ABCDEF".as_bytes()
    var out = List[UInt8]()
    for b in bytes:
        if b >= 0x20 and b <= 0x7E and b != 0x5C and b != 0x27 and b != 0x22:
            out.append(b)
        else:
            out.append(0x5C)
            out.append(120)
            out.append(digits[Int(b >> 4)])
            out.append(digits[Int(b & 0xF)])
    return _text_of(out)


def _js_space_codepoints() -> List[Int]:
    """What JavaScript's `\\s` matches."""
    var cps: List[Int] = [
        0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680, 0x2000, 0x2001,
        0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009,
        0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF,
    ]
    return cps^


def _starts_or_ends_with_space(text: String) -> Bool:
    for cp in _js_space_codepoints():
        var space = chr(cp)
        if text.startswith(space) or text.endswith(space):
            return True
    return False


def _has_list_delimiter(text: String) -> Bool:
    # `[`, `]`, `,`, `{`, `}`, `:`, `'` and `"`.
    for b in text.as_bytes():
        if (
            b == 91 or b == 93 or b == 44 or b == 123 or b == 125 or b == 58
            or b == 39 or b == 34
        ):
            return True
    return False


def corpus_list_element(cell: Optional[String], is_text: Bool) -> String:
    """An element of a list as DuckDB writes it inside `[...]`: NULL as `NULL`;
    a string (`is_text`) quoted with `'` (a `'` or `\\` in it escaped with `\\`)
    when it is empty, starts or ends with whitespace, spells NULL in any case,
    or holds a character that delimits a list, a struct or a map (`[],{}:'"`;
    a `\\` alone quotes nothing); any other value as its cell text."""
    if not cell:
        return String("NULL")
    var text = String(cell.value())
    if is_text and (
        text.byte_length() == 0
        or _starts_or_ends_with_space(text)
        or text.lower() == "null"
        or _has_list_delimiter(text)
    ):
        var out = List[UInt8]()
        out.append(39)
        for b in text.as_bytes():
            if b == 39 or b == 92:
                out.append(92)
            out.append(b)
        out.append(39)
        return _text_of(out)
    return text


def corpus_csv_cell(cell: Optional[String]) -> String:
    """A cell as the CSV writer puts it in the file: NULL empty, `""` for the
    empty string, quoted (its `"` doubled) when it holds a TAB, LF, CR or `"`."""
    if not cell:
        return String("")
    var text = String(cell.value())
    var quote = text.byte_length() == 0
    for b in text.as_bytes():
        if b == 9 or b == 10 or b == 13 or b == 34:
            quote = True
    if not quote:
        return text
    return '"' + text.replace('"', '""') + '"'


def corpus_header_names(names: List[String]) -> List[String]:
    """The column names as COPY writes them: a name the answer already holds,
    compared without case, gets `_<n>` with the first n that makes it new."""
    var seen = Dict[String, Bool]()
    var counts = Dict[String, Int]()
    var out = List[String]()
    for name in names:
        var low = name.lower()
        var written = String(name)
        if low in seen:
            var n = counts.get(low, 0)
            while True:
                n += 1
                written = name + "_" + String(n)
                if written.lower() not in seen:
                    break
            counts[low] = n
        seen[written.lower()] = True
        out.append(written^)
    return out^


def _compare_bytes(a: String, b: String) -> Int:
    """-1, 0 or 1 comparing the UTF-8 bytes of two strings."""
    var x = a.as_bytes()
    var y = b.as_bytes()
    var n = min(len(x), len(y))
    for i in range(n):
        if x[i] != y[i]:
            return -1 if x[i] < y[i] else 1
    if len(x) == len(y):
        return 0
    return -1 if len(x) < len(y) else 1


def corpus_compare_rows(a: List[Optional[String]], b: List[Optional[String]]) -> Int:
    """Orders two rows (-1, 0 or 1) by each cell in turn, NULL first, text by
    its UTF-8 bytes."""
    for c in range(len(a)):
        if not a[c]:
            if b[c]:
                return -1
        elif not b[c]:
            return 1
        else:
            var d = _compare_bytes(a[c].value(), b[c].value())
            if d != 0:
                return d
    return 0


# ---------------------------------------------------------------------------
# Columns
# ---------------------------------------------------------------------------


def _refuse(name: String, t: ArrowType) raises:
    raise Error(
        'column "' + name + '": no spelling for the Arrow type ' + String(t)
    )


def _int_text(col: Column[HeapRegion], row: Int) -> String:
    """The digits of one valid slot of an integer column."""
    var t = col.arrow_type
    var pos = _phys(col, row) * _width(t)
    var view = col.values_view_native()
    if t == ArrowType.INT8:
        return String(Int(bitcast[DType.int8](view.read_u8_at(pos))))
    if t == ArrowType.UINT8:
        return String(Int(view.read_u8_at(pos)))
    if t == ArrowType.INT16:
        return String(Int(bitcast[DType.int16](view.read_u16_le_at(pos))))
    if t == ArrowType.UINT16:
        return String(Int(view.read_u16_le_at(pos)))
    if t == ArrowType.INT32:
        return String(view.read_i32_le_at(pos))
    if t == ArrowType.UINT32:
        return String(view.read_u32_le_at(pos))
    if t == ArrowType.UINT64:
        return String(view.read_u64_le_at(pos))
    return String(view.read_i64_le_at(pos))


def _per_second(t: ArrowType) -> Int:
    """Ticks per second of a time or timestamp type."""
    if t == ArrowType.TIMESTAMP_S or t == ArrowType.TIME32_S:
        return 1
    if t == ArrowType.TIMESTAMP_MS or t == ArrowType.TIME32_MS:
        return 1000
    if t == ArrowType.TIMESTAMP_NS or t == ArrowType.TIME64_NS:
        return 1000000000
    return 1000000


def _decimal_text_at(col: Column[HeapRegion], pos: Int, nbytes: Int, scale: Int) -> String:
    """The two's complement integer of `nbytes` little-endian bytes at `pos`
    as a decimal with `scale` digits after the point."""
    var view = col.values_view_native()
    var limbs = List[UInt32]()
    for k in range(nbytes // 4):
        limbs.append(view.read_u32_le_at(pos + 4 * k))
    var negative = (limbs[len(limbs) - 1] >> 31) != 0
    if negative:
        var carry: UInt64 = 1
        for k in range(len(limbs)):
            var v = UInt64(~limbs[k]) + carry
            limbs[k] = UInt32(v & 0xFFFFFFFF)
            carry = v >> 32
    var magnitude = BigNat.from_u32_limbs(limbs^).to_decimal()
    return corpus_decimal_text(negative, magnitude, scale)


def _scalar_text(col: Column[HeapRegion], row: Int, zoned: Bool) -> String:
    """The text of one valid slot of a fixed-width column the corpus spells."""
    var t = col.arrow_type
    var pos = _phys(col, row) * _width(t)
    var view = col.values_view_native()
    if t == ArrowType.FLOAT32:
        return corpus_float_text(UInt64(view.read_u32_le_at(pos)), True)
    if t == ArrowType.FLOAT64:
        return corpus_float_text(view.read_u64_le_at(pos), False)
    if t == ArrowType.DATE32:
        return corpus_date_text(Int(view.read_i32_le_at(pos)))
    if t == ArrowType.DATE64:
        return corpus_date_text(Int(view.read_i64_le_at(pos)) // 86400000)
    if t == ArrowType.TIME32_S or t == ArrowType.TIME32_MS:
        return corpus_time_text(Int(view.read_i32_le_at(pos)), _per_second(t))
    if t == ArrowType.TIME64_US or t == ArrowType.TIME64_NS:
        return corpus_time_text(Int(view.read_i64_le_at(pos)), _per_second(t))
    if t.is_timestamp():
        return corpus_timestamp_text(
            Int(view.read_i64_le_at(pos)), _per_second(t), zoned
        )
    if t == ArrowType.DECIMAL128 or t == ArrowType.DECIMAL256:
        return _decimal_text_at(col, pos, _width(t), col.decimal_scale())
    return _int_text(col, row)


def _bytes_of(col: Column[HeapRegion], start: Int, end: Int) -> List[UInt8]:
    var view = col.values_view_native()
    var raw = List[UInt8](capacity=end - start)
    for i in range(start, end):
        raw.append(view.read_u8_at(i))
    return raw^


def _dictionary_text(col: Column[HeapRegion], row: Int) raises -> String:
    var code = col.dict_code_at(row)
    if col.is_string_dict():
        var v = col.string_dict_value_at(code)
        var raw = List[UInt8](capacity=v.len())
        for i in range(v.len()):
            raw.append(v.read_u8_at(i))
        return _text_of(raw)
    var dt = col.dict_value_dtype()
    if dt == DType.int32 or dt == DType.int64:
        return String(col.dict_value_i64(code))
    if dt == DType.float64:
        return corpus_float_text(col._dict_data.value().read_u64_le_at(code * 8), False)
    return corpus_float_text(UInt64(col._dict_data.value().read_u32_le_at(code * 4)), True)


def _column_cells(
    col: Column[HeapRegion], name: String, zoned: Bool
) raises -> List[Optional[String]]:
    """The cell text of every logical row of `col`, NULL as None. `name` is the
    top-level column's, in errors. `zoned` says a timestamp column's Field has
    a time zone."""
    var t = col.arrow_type
    var n = col.length()
    var cells = List[Optional[String]](capacity=n)
    var w = _width(t)
    if w > 0:
        _need_values(col, _phys(col, n) * w, name)
        for r in range(n):
            if col.is_null_at(r):
                cells.append(None)
            else:
                cells.append(_scalar_text(col, r, zoned))
        return cells^
    if t == ArrowType.BOOL:
        _need_values(col, (_phys(col, n) + 7) // 8, name)
        var view = col.values_view_native()
        for r in range(n):
            if col.is_null_at(r):
                cells.append(None)
                continue
            var p = _phys(col, r)
            var bit = (view.read_u8_at(p >> 3) >> UInt8(p & 7)) & 1
            cells.append(String("true") if bit == 1 else String("false"))
        return cells^
    if (
        t == ArrowType.STRING or t == ArrowType.LARGE_STRING
        or t == ArrowType.BINARY or t == ArrowType.LARGE_BINARY
    ):
        var wide = t == ArrowType.LARGE_STRING or t == ArrowType.LARGE_BINARY
        var blob = t == ArrowType.BINARY or t == ArrowType.LARGE_BINARY
        var limit = col.values_view_native().len()
        for r in range(n):
            if col.is_null_at(r):
                cells.append(None)
                continue
            var se = _span(col, r, wide, limit, name)
            var raw = _bytes_of(col, se[0], se[1])
            if blob:
                cells.append(corpus_blob_text(raw))
            else:
                cells.append(_text_of(raw))
        return cells^
    if t == ArrowType.DICTIONARY:
        for r in range(n):
            if col.is_null_at(r):
                cells.append(None)
            else:
                cells.append(_dictionary_text(col, r))
        return cells^
    if t == ArrowType.LIST or t == ArrowType.LARGE_LIST:
        var child_type = col.child_at(0).arrow_type
        var is_text = child_type == ArrowType.STRING or child_type == ArrowType.LARGE_STRING
        var child = _column_cells(col.child_at(0), name, False)
        for r in range(n):
            if col.is_null_at(r):
                cells.append(None)
                continue
            var se = _span(col, r, t == ArrowType.LARGE_LIST, len(child), name)
            var s = String("[")
            for i in range(se[0], se[1]):
                if i > se[0]:
                    s += ", "
                s += corpus_list_element(child[i], is_text)
            cells.append(s + "]")
        return cells^
    # A type the corpus never answers with: refused where a row holds a value.
    for r in range(n):
        if not col.is_null_at(r):
            _refuse(name, t)
        cells.append(None)
    return cells^


# ---------------------------------------------------------------------------
# Answers
# ---------------------------------------------------------------------------


def _batch_rows_into(
    batch: RecordBatch, columns: Int, mut rows: List[List[Optional[String]]]
) raises:
    """The rows of `batch` (those a selection mask keeps) after `rows`."""
    if batch.num_columns() != columns:
        raise Error(
            "answer: a batch has " + String(batch.num_columns())
            + " columns, the header " + String(columns)
        )
    if batch.num_rows() == 0:
        return
    var cols = List[List[Optional[String]]]()
    for c in range(columns):
        var f = batch.schema.field_at(c)
        cols.append(_column_cells(batch.column_at(c), f.name, f.timezone() != ""))
    for r in range(batch.num_rows()):
        if batch.has_selection_mask() and not batch.selection_mask_get(r):
            continue
        var row = List[Optional[String]](capacity=columns)
        for c in range(columns):
            row.append(cols[c][r].copy())
        rows.append(row^)


def _sorted_rows(rows: List[List[Optional[String]]]) -> List[Int]:
    """The indices of `rows` in `corpus_compare_rows` order (a bottom-up merge
    sort; rows that compare equal are the same text)."""
    var src = List[Int](capacity=len(rows))
    for i in range(len(rows)):
        src.append(i)
    var n = len(src)
    var width = 1
    while width < n:
        var dst = List[Int](capacity=n)
        var lo = 0
        while lo < n:
            var mid = min(lo + width, n)
            var hi = min(lo + 2 * width, n)
            var i = lo
            var j = mid
            while i < mid and j < hi:
                if corpus_compare_rows(rows[src[j]], rows[src[i]]) < 0:
                    dst.append(src[j])
                    j += 1
                else:
                    dst.append(src[i])
                    i += 1
            while i < mid:
                dst.append(src[i])
                i += 1
            while j < hi:
                dst.append(src[j])
                j += 1
            lo = hi
        src = dst^
        width *= 2
    return src^


def _lines_of(cells: List[Optional[String]]) -> String:
    var line = String()
    for c in range(len(cells)):
        if c > 0:
            line += "\t"
        line += corpus_csv_cell(cells[c])
    return line + "\n"


def _answer_of(
    names: List[String], rows: List[List[Optional[String]]], rows_order: Bool
) -> String:
    var header = List[Optional[String]]()
    var written = corpus_header_names(names)
    for i in range(len(written)):
        header.append(Optional[String](written[i]))
    var out = _lines_of(header)
    if rows_order:
        for i in _sorted_rows(rows):
            out += _lines_of(rows[i])
    else:
        for i in range(len(rows)):
            out += _lines_of(rows[i])
    return out^


def answer_text(table: Table, rows_order: Bool) raises -> String:
    """`table` as the corpus's TSV text: the header line, then a line per row,
    each ending in LF. `rows_order` sorts the rows as the corpus's runner does
    (`ORDER BY COLUMNS(*)::VARCHAR ASC NULLS FIRST`: by the text of each
    column in turn, compared byte by byte as UTF-8, a NULL before any text)."""
    var names = List[String]()
    for c in range(table.schema().num_columns()):
        names.append(table.schema().field_at(c).name)
    var rows = List[List[Optional[String]]]()
    for i in range(table.num_chunks()):
        _batch_rows_into(table.chunk(i), len(names), rows)
    return _answer_of(names, rows, rows_order)


def answer_text_of_batches(batches: List[RecordBatch], rows_order: Bool) raises -> String:
    """The same text for batches in order; the first batch's schema names the
    columns, and a list of none has no header to write, so it is refused."""
    if len(batches) == 0:
        raise Error("answer: no batch, so no header to write")
    var names = List[String]()
    for c in range(batches[0].schema.num_columns()):
        names.append(batches[0].schema.field_at(c).name)
    var rows = List[List[Optional[String]]]()
    for i in range(len(batches)):
        _batch_rows_into(batches[i], len(names), rows)
    return _answer_of(names, rows, rows_order)


# ---------------------------------------------------------------------------
# The difference line
# ---------------------------------------------------------------------------


def _split_lf(text: String) -> List[String]:
    """JavaScript's `text.split("\\n")`: n LFs make n + 1 pieces."""
    var parts = List[String]()
    var raw = text.as_bytes()
    var start = 0
    for i in range(len(raw)):
        if raw[i] == 10:
            parts.append(String(text[byte = start : i]))
            start = i + 1
    parts.append(String(text[byte = start : len(raw)]))
    return parts^


def _json_string(text: String) -> String:
    """`JSON.stringify(text)` of a well-formed string: `"` and `\\` escaped,
    the controls as `\\b \\f \\r \\t` or `\\u00xx` (lower-case hex), all
    else as is. (A line holds no LF, so there is no `\\n`.)"""
    var digits = "0123456789abcdef".as_bytes()
    var out = List[UInt8]()
    out.append(34)
    for b in text.as_bytes():
        if b == 34 or b == 92:
            out.append(92)
            out.append(b)
        elif b == 8:
            out.append(92)
            out.append(98)
        elif b == 12:
            out.append(92)
            out.append(102)
        elif b == 13:
            out.append(92)
            out.append(114)
        elif b == 9:
            out.append(92)
            out.append(116)
        elif b < 0x20:
            out.append(92)
            out.append(117)
            out.append(48)
            out.append(48)
            out.append(digits[Int(b >> 4)])
            out.append(digits[Int(b & 0xF)])
        else:
            out.append(b)
    out.append(34)
    return _text_of(out)


def _show(lines: List[String], n: Int) -> String:
    if n < len(lines):
        return _json_string(lines[n])
    return String("no line")


def answer_difference(got: String, want: String) -> Optional[String]:
    """How the answer `got` differs from DuckDB's `want`, or None when the
    texts are equal byte for byte. The header line and the rows are compared
    apart, so a column named otherwise does not hide a wrong value: `header:
    got "<line>", want "<line>"` when the headers differ, `line <n>: got
    "<line>", want "<line>"` at the first row line that differs (`no line` past
    the end of one text; the final LF counts), and both, joined by `; `. A line
    is shown as a JSON string, so the text holds no TAB or LF of its own."""
    if got == want:
        return None
    var g = _split_lf(got)
    var w = _split_lf(want)
    var out = String()
    if g[0] != w[0]:
        out += "header: got " + _show(g, 0) + ", want " + _show(w, 0)
    var n = 1
    while n < len(g) and n < len(w) and g[n] == w[n]:
        n += 1
    if n < len(g) or n < len(w):
        if out.byte_length() > 0:
            out += "; "
        out += (
            "line " + String(n + 1) + ": got " + _show(g, n) + ", want "
            + _show(w, n)
        )
    return out^
