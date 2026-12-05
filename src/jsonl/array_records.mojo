# =============================================================================
# array_records -- a JSON file that is one array of objects, as JSON Lines
# =============================================================================
#
# `json_text_is_array` says whether a JSON text is one top-level array: its
# first byte that is not JSON whitespace (after an optional UTF-8 byte order
# mark) is `[`. This is DuckDB's `format = 'auto'` test.
#
# `json_array_to_lines` turns such a text, `[{...}, {...}]`, into the JSON
# Lines the rest of this package reads: each element on its own line, in
# order. The bytes of an element are copied as they are, except that a line
# break between its tokens (a pretty-printed record) becomes a space, so the
# element fits on one line. Line N of the result is element N of the array,
# so a later "jsonl: line N" error names element N.
#
# What is refused, each naming the problem:
#   - a text that is not an array;
#   - an element that is not an object (an array of arrays, or of scalars);
#   - a missing element (`[,` or `{...},]`), or no `,` between two elements;
#   - an array or an element that the file ends inside of;
#   - a raw line break inside a string (JSON requires it escaped);
#   - anything after the closing `]` but whitespace.
# The grammar inside each object is checked by the line reader afterwards
# (`line_check`), as it is for any JSON Lines file.
#
# Pointer discipline: the public API takes `Span[UInt8, _]` and returns an
# owned `List[UInt8]`; no pointer crosses the module boundary.
# =============================================================================

comptime _ERR = "json array: "


@always_inline
def _is_ws(b: UInt8) -> Bool:
    return b == 0x20 or b == 0x09 or b == 0x0A or b == 0x0D


def _skip_bom(bytes: Span[UInt8, _]) -> Int:
    """The offset after a leading UTF-8 byte order mark, or 0."""
    if (
        len(bytes) >= 3
        and bytes[0] == 0xEF
        and bytes[1] == 0xBB
        and bytes[2] == 0xBF
    ):
        return 3
    return 0


def _skip_ws(bytes: Span[UInt8, _], var i: Int) -> Int:
    while i < len(bytes) and _is_ws(bytes[i]):
        i += 1
    return i


def _byte_text(b: UInt8) -> String:
    """`b` for an error message: the character when printable ASCII, the
    hex value otherwise."""
    if b >= 0x21 and b <= 0x7E:
        return String("'") + chr(Int(b)) + "'"
    var hex = String("0123456789ABCDEF")
    var hb = hex.as_bytes()
    var out = String("byte 0x")
    out += chr(Int(hb[Int(b >> 4)]))
    out += chr(Int(hb[Int(b & 0x0F)]))
    return out^


def _value_kind(b: UInt8) -> String:
    """What a JSON value starting with byte `b` is, for an error message."""
    if b == 0x5B:
        return "an array"
    if b == 0x22:
        return "a string"
    if b == 0x74 or b == 0x66:
        return "a boolean"
    if b == 0x6E:
        return "null"
    if b == 0x2D or (b >= 0x30 and b <= 0x39):
        return "a number"
    return String("not a JSON value: it starts with ") + _byte_text(b)


def json_text_is_array(bytes: Span[UInt8, _]) -> Bool:
    """True when the first byte of `bytes` that is not JSON whitespace, after
    an optional UTF-8 byte order mark, is `[`: the text is one JSON array."""
    var i = _skip_ws(bytes, _skip_bom(bytes))
    return i < len(bytes) and bytes[i] == 0x5B


def _copy_object(
    bytes: Span[UInt8, _], start: Int, element: Int, mut out: List[UInt8]
) raises -> Int:
    """Append the object starting at `bytes[start] == '{'` to `out`, a line
    break between its tokens written as a space, and return the offset just
    past its closing `}`. Brackets are matched by depth, outside strings."""
    var depth = 0
    var in_string = False
    var i = start
    var n = len(bytes)
    while i < n:
        var c = bytes[i]
        if in_string:
            if c == 0x5C:
                # An escape: the backslash and the byte it escapes.
                out.append(c)
                i += 1
                if i < n:
                    if bytes[i] == 0x0A or bytes[i] == 0x0D:
                        raise Error(
                            _ERR
                            + "element "
                            + String(element)
                            + " has a raw line break inside a string (JSON"
                            + " requires it escaped as \\n)"
                        )
                    out.append(bytes[i])
                    i += 1
                continue
            if c == 0x0A or c == 0x0D:
                raise Error(
                    _ERR
                    + "element "
                    + String(element)
                    + " has a raw line break inside a string (JSON"
                    + " requires it escaped as \\n)"
                )
            if c == 0x22:
                in_string = False
            out.append(c)
            i += 1
            continue
        if c == 0x22:
            in_string = True
        elif c == 0x7B or c == 0x5B:
            depth += 1
        elif c == 0x7D or c == 0x5D:
            depth -= 1
        if c == 0x0A or c == 0x0D:
            out.append(0x20)
        else:
            out.append(c)
        i += 1
        if depth == 0:
            return i
    raise Error(
        _ERR
        + "element "
        + String(element)
        + " is not closed: the file ends inside it"
    )


def json_array_to_lines(bytes: Span[UInt8, _]) raises -> List[UInt8]:
    """The JSON Lines of the JSON array of objects `bytes`: element N of the
    array as line N, each line ending in `\\n`. An empty array gives no line.
    Raises an error starting `json array: ` that names the problem when the
    text is not an array of objects (see the module header)."""
    var n = len(bytes)
    var i = _skip_ws(bytes, _skip_bom(bytes))
    if i >= n:
        raise Error(_ERR + "the file is empty; a JSON array starts with '['")
    if bytes[i] != 0x5B:
        raise Error(
            _ERR
            + "the file is not one JSON array: it starts with "
            + _byte_text(bytes[i])
        )
    i += 1
    var out = List[UInt8](capacity=n + 1)
    var element = 0
    i = _skip_ws(bytes, i)
    if i < n and bytes[i] == 0x5D:
        i += 1
    else:
        while True:
            element += 1
            i = _skip_ws(bytes, i)
            if i >= n:
                raise Error(
                    _ERR
                    + "the array is not closed: the file ends before element "
                    + String(element)
                )
            var c = bytes[i]
            if c == 0x2C or c == 0x5D:
                raise Error(
                    _ERR
                    + "element "
                    + String(element)
                    + " is missing: found "
                    + _byte_text(c)
                    + " where an object should be"
                )
            if c != 0x7B:
                raise Error(
                    _ERR
                    + "element "
                    + String(element)
                    + " is "
                    + _value_kind(c)
                    + ", not an object; each element of the array must be"
                    + " one JSON object (a record)"
                )
            i = _copy_object(bytes, i, element, out)
            out.append(0x0A)
            i = _skip_ws(bytes, i)
            if i >= n:
                raise Error(
                    _ERR
                    + "the array is not closed: the file ends after element "
                    + String(element)
                    + " with no ']'"
                )
            if bytes[i] == 0x5D:
                i += 1
                break
            if bytes[i] != 0x2C:
                raise Error(
                    _ERR
                    + "expected ',' or ']' after element "
                    + String(element)
                    + ", found "
                    + _byte_text(bytes[i])
                )
            i += 1
    i = _skip_ws(bytes, i)
    if i < n:
        raise Error(
            _ERR
            + "content after the array's closing ']': "
            + _byte_text(bytes[i])
            + "; the file must be one JSON array"
        )
    return out^
