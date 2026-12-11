# =============================================================================
# encoding/form_urlencoded.mojo -- `application/x-www-form-urlencoded`, by
# the WHATWG URL Standard (section 5, "application/x-www-form-urlencoded").
# =============================================================================
#
# `form_urlencoded_encode(pairs)` is the URL Standard's serializer: the pairs
# in order as `name=value`, joined by `&`. Each byte of the UTF-8 of a name or
# a value is kept when it is an ASCII letter or digit or one of `*-._`, a
# space is `+`, and every other byte is `%XX` in upper-case hex (so `+` is
# `%2B` and `~` is `%7E`). The output is ASCII.
#
# `form_urlencoded_decode(input)` is the URL Standard's parser, and decodes
# what the Rust `form_urlencoded` crate decodes, byte for byte. It never
# fails:
#   * the input is split at every `&`, and an empty piece is skipped;
#   * a piece is split at its first `=` (the name before, the value after; a
#     piece with no `=` has an empty value);
#   * in a name and a value, `+` is a space, then `%` and two hex digits
#     (either case) are the byte they spell; a `%` that two hex digits do not
#     follow is kept as it is, and so are the bytes after it;
#   * the bytes are then read as UTF-8, and each ill-formed subsequence of
#     the longest length a well-formed sequence could start with is one
#     U+FFFD (the Unicode Standard's "maximal subpart" practice, which the
#     URL Standard's UTF-8 decode and Rust's `String::from_utf8_lossy`
#     follow).
# A repeated name is kept: the pairs come back in input order. There is no
# length limit: a caller that needs one sets it on its input.
#
# Unlike the rest of this package, nothing here is strict or constant time:
# the parser is lenient by the standard's design, and both functions branch
# on the data.
#
# ENCAPSULATION: `String` and `Span[UInt8]` in, `String` and `List[FormPair]`
# out. No pointer crosses this file's API.
# =============================================================================

comptime _AMPERSAND = UInt8(0x26)
comptime _EQUALS = UInt8(0x3D)
comptime _PERCENT = UInt8(0x25)
comptime _PLUS = UInt8(0x2B)
comptime _SPACE = UInt8(0x20)


@fieldwise_init
struct FormPair(Copyable, Equatable, Movable):
    """One name and its value, as text (see the module header)."""

    var name: String
    var value: String

    def __eq__(self, other: Self) -> Bool:
        return self.name == other.name and self.value == other.value


# --- The serializer ------------------------------------------------------------


def _kept(c: UInt8) -> Bool:
    """Whether the serializer writes `c` as it is."""
    return (
        (c >= 0x30 and c <= 0x39)  # 0-9
        or (c >= 0x41 and c <= 0x5A)  # A-Z
        or (c >= 0x61 and c <= 0x7A)  # a-z
        or c == 0x2A  # *
        or c == 0x2D  # -
        or c == 0x2E  # .
        or c == 0x5F  # _
    )


def _hex_upper(n: UInt8) -> UInt8:
    if n < 10:
        return 0x30 + n
    return 0x41 + n - 10


def _serialize_into(mut out: List[UInt8], data: Span[UInt8, _]):
    for i in range(len(data)):
        var c = data[i]
        if _kept(c):
            out.append(c)
        elif c == _SPACE:
            out.append(_PLUS)
        else:
            out.append(_PERCENT)
            out.append(_hex_upper(c >> 4))
            out.append(_hex_upper(c & 0x0F))


def form_urlencoded_encode(pairs: List[FormPair]) -> String:
    """`pairs` as an `application/x-www-form-urlencoded` string (see the
    module header): `name=value` for each pair, joined by `&`."""
    var out = List[UInt8]()
    for i in range(len(pairs)):
        if i > 0:
            out.append(_AMPERSAND)
        _serialize_into(out, pairs[i].name.as_bytes())
        out.append(_EQUALS)
        _serialize_into(out, pairs[i].value.as_bytes())
    return String(unsafe_from_utf8=Span(out))


# --- The parser ----------------------------------------------------------------


def _hex_value(c: UInt8) -> Int:
    """The value of the hex digit `c` (either case), or -1."""
    if c >= 0x30 and c <= 0x39:
        return Int(c) - 0x30
    if c >= 0x41 and c <= 0x46:
        return Int(c) - 0x41 + 10
    if c >= 0x61 and c <= 0x66:
        return Int(c) - 0x61 + 10
    return -1


def _percent_decode(data: Span[UInt8, _], start: Int, end: Int) -> List[UInt8]:
    """`data[start:end]` with `+` as a space and each `%` followed by two hex
    digits as the byte they spell. A `+` is never a hex digit, so turning it
    into a space here gives what turning every `+` into a space first gives."""
    var out = List[UInt8](capacity=end - start)
    var i = start
    while i < end:
        var c = data[i]
        if c == _PLUS:
            out.append(_SPACE)
            i += 1
            continue
        if c == _PERCENT and i + 2 < end:
            var hi = _hex_value(data[i + 1])
            var lo = _hex_value(data[i + 2])
            if hi >= 0 and lo >= 0:
                out.append(UInt8(hi * 16 + lo))
                i += 3
                continue
        out.append(c)
        i += 1
    return out^


def _append_replacement(mut out: List[UInt8]):
    """U+FFFD, the replacement character, in UTF-8."""
    out.append(0xEF)
    out.append(0xBF)
    out.append(0xBD)


def _utf8_lossy(data: List[UInt8]) -> String:
    """`data` as text: each well-formed UTF-8 sequence kept, and each maximal
    ill-formed subsequence one U+FFFD (see the module header)."""
    var out = List[UInt8](capacity=len(data))
    var n = len(data)
    var i = 0
    while i < n:
        var c = data[i]
        if c < 0x80:
            out.append(c)
            i += 1
            continue
        # The number of continuation bytes the lead byte `c` needs, and the
        # range the first of them must be in (the Unicode Standard, table
        # 3-7): the others are always 0x80 to 0xBF.
        var need = 0
        var lo = UInt8(0x80)
        var hi = UInt8(0xBF)
        if c >= 0xC2 and c <= 0xDF:
            need = 1
        elif c == 0xE0:
            need = 2
            lo = 0xA0
        elif c == 0xED:
            need = 2
            hi = 0x9F
        elif c >= 0xE1 and c <= 0xEF:
            need = 2
        elif c == 0xF0:
            need = 3
            lo = 0x90
        elif c == 0xF4:
            need = 3
            hi = 0x8F
        elif c >= 0xF1 and c <= 0xF3:
            need = 3
        else:
            # 0x80 to 0xC1 and 0xF5 to 0xFF start no sequence.
            _append_replacement(out)
            i += 1
            continue
        var taken = 1
        while taken <= need and i + taken < n:
            var d = data[i + taken]
            if d < lo or d > hi:
                break
            lo = 0x80
            hi = 0xBF
            taken += 1
        if taken == need + 1:
            for k in range(taken):
                out.append(data[i + k])
        else:
            _append_replacement(out)
        i += taken
    return String(unsafe_from_utf8=Span(out))


def _decode_part(data: Span[UInt8, _], start: Int, end: Int) -> String:
    return _utf8_lossy(_percent_decode(data, start, end))


def form_urlencoded_decode(data: Span[UInt8, _]) -> List[FormPair]:
    """The pairs of the `application/x-www-form-urlencoded` bytes `data`, in
    order (see the module header). Never fails."""
    var pairs = List[FormPair]()
    var n = len(data)
    var start = 0
    while start < n:
        var end = start
        while end < n and data[end] != _AMPERSAND:
            end += 1
        if end > start:
            var eq = start
            while eq < end and data[eq] != _EQUALS:
                eq += 1
            var value_start = eq + 1 if eq < end else end
            pairs.append(
                FormPair(
                    _decode_part(data, start, eq),
                    _decode_part(data, value_start, end),
                )
            )
        start = end + 1
    return pairs^


def form_urlencoded_decode(s: String) -> List[FormPair]:
    """`form_urlencoded_decode` over the bytes of `s`."""
    return form_urlencoded_decode(s.as_bytes())
