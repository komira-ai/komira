# =============================================================================
# toml/write.mojo — `write_toml`: a table to the text of a TOML document.
# =============================================================================
#
# Writes strings, integers, booleans, arrays of strings and tables as the
# text Rust's `toml` crate writes for them (`Display` of a `toml::Table`;
# `toml` 1.1.8 with `toml_writer` 1.1.3, without `preserve_order`), byte for
# byte:
#
#   * each table's keys are written in byte order of their UTF-8 text (the
#     crate's table is a sorted map), whatever order they were set in;
#   * a table's strings, integers, booleans and arrays come first, one
#     `key = value` line each; then each table under it, in key order and
#     depth first, as a `[a.b]` header and its own lines. Tables are
#     separated by one empty line. A table that holds only tables writes no
#     header of its own (its children's headers name it); an empty table
#     writes its header; an empty document writes nothing;
#   * a key is written bare when it is made of `A-Z a-z 0-9 - _`, else as
#     `"..."` when nothing but tabs needs escaping (a tab is written `\t`),
#     else as `'...'` when that needs no escape, else as an escaped basic
#     string;
#   * a string is written in the first of these forms that fits it: a basic
#     string with nothing to escape but tabs, a literal string, a multi-line
#     basic string, a multi-line literal string; else an escaped basic
#     string, or an escaped multi-line one when it holds a line feed. A multi-line string
#     that holds a line feed starts on the line after its opening quotes;
#   * an array of strings is written on one line: `["a", "b"]`.
#
# Everything else the reader produces (floats, dates and times, arrays of
# other kinds, arrays of tables) is refused `WRONG_KIND`, with the place of
# the value. Tables and arrays nest at most `MAX_NESTING` deep, the bound the
# reader holds (`NESTING_TOO_DEEP`), so every text written reads back; the
# writer recurses once per table level, within that bound.
# =============================================================================

from toml.error import TomlError, TomlRefusal, _hex_digit, _quoted
from toml.parse import MAX_NESTING
from toml.value import TomlKind, TomlValue


def write_toml(document: TomlValue) raises TomlError -> String:
    """The text of the TOML document `document`, a table. Raises a
    `TomlError` (with no line and column): `WRONG_KIND` for a document that is
    not a table and for a value of a kind the writer does not write (floats,
    dates and times, arrays of anything but strings), `NESTING_TOO_DEEP` past
    `MAX_NESTING`."""
    if document.kind() != TomlKind.TABLE:
        raise TomlError(
            TomlRefusal.WRONG_KIND,
            0,
            0,
            String("expected table, found ", document.kind()),
        )
    var out = List[UInt8]()
    _write_table(document, String(), String(), 0, out)
    return String(unsafe_from_utf8=Span(out))


def _write_table(
    table: TomlValue,
    header: String,
    place: String,
    depth: Int,
    mut out: List[UInt8],
) raises TomlError:
    """Writes `table`, at `depth` (the document is 0) under the dotted
    `header`, then the tables under it. `place` names it in a refusal."""
    var order = _key_order(table._keys)
    var body = List[UInt8]()
    var tables = List[Int]()
    for n in range(len(order)):
        var i = order[n]
        ref value = table._items[i]
        var kind = value.kind()
        if kind == TomlKind.TABLE:
            tables.append(i)
            continue
        var at = _place(place, table._keys[i])
        _append_key(body, table._keys[i])
        _append(body, " = ")
        if kind == TomlKind.STRING:
            _append_string(body, value._text)
        elif kind == TomlKind.INTEGER:
            _append(body, String(value._int))
        elif kind == TomlKind.BOOLEAN:
            _append(body, String("true") if value._bool else String("false"))
        elif kind == TomlKind.ARRAY:
            _check_depth(depth + 1)
            body.append(0x5B)
            for j in range(len(value._items)):
                ref element = value._items[j]
                if element.kind() != TomlKind.STRING:
                    raise _not_written(
                        element.kind(), String(at, "[", j, "]")
                    )
                if j > 0:
                    _append(body, ", ")
                _append_string(body, element._text)
            body.append(0x5D)
        else:
            raise _not_written(kind, at)
        body.append(0x0A)
    # The crate writes the document's own lines only when there are some, and
    # a table's header when it has lines or has no table under it.
    var shown = len(body) > 0 or (depth > 0 and len(tables) == 0)
    if shown:
        if len(out) > 0:
            out.append(0x0A)
        if depth > 0:
            out.append(0x5B)
            _append(out, header)
            _append(out, "]\n")
        out.extend(Span(body))
    for n in range(len(tables)):
        var i = tables[n]
        _check_depth(depth + 1)
        var key = List[UInt8]()
        _append_key(key, table._keys[i])
        var key_text = String(unsafe_from_utf8=Span(key))
        _write_table(
            table._items[i],
            key_text if depth == 0 else String(header, ".", key_text),
            _place(place, table._keys[i]),
            depth + 1,
            out,
        )


def _key_order(keys: List[String]) -> List[Int]:
    """The indices of `keys` in byte order of their text (an insertion sort:
    the tables written are a program's configuration, a few keys each)."""
    var order = List[Int](capacity=len(keys))
    for i in range(len(keys)):
        order.append(i)
        var j = i
        while j > 0 and _less(keys[i], keys[order[j - 1]]):
            order[j] = order[j - 1]
            j -= 1
        order[j] = i
    return order^


def _less(a: String, b: String) -> Bool:
    """True when `a` sorts before `b`, byte by byte (Rust's order of `str`)."""
    var x = a.as_bytes()
    var y = b.as_bytes()
    var n = min(len(x), len(y))
    for k in range(n):
        if x[k] != y[k]:
            return x[k] < y[k]
    return len(x) < len(y)


def _append_key(mut out: List[UInt8], key: String):
    """`key` as the crate writes a key: bare, `"..."`, `'...'`, or escaped."""
    var bytes = key.as_bytes()
    var bare = len(bytes) > 0
    var single = False
    var double = False
    var backslash = False
    var control = False
    for c in bytes:
        if not _is_bare(c):
            bare = False
        if c == 0x27:
            single = True
        elif c == 0x22:
            double = True
        elif c == 0x5C:
            backslash = True
        elif _is_control(c) or c == 0x0A:
            control = True
    if bare:
        out.extend(Span(bytes))
    elif not control and not backslash and not double:
        _append_quoted(out, bytes, False)
    elif not control and not single:
        out.append(0x27)
        out.extend(Span(bytes))
        out.append(0x27)
    else:
        _append_quoted(out, bytes, False)


def _append_string(mut out: List[UInt8], text: String):
    """`text` as the crate writes a string value (see the header)."""
    var bytes = text.as_bytes()
    var singles = 0
    var doubles = 0
    var most_singles = 0
    var most_doubles = 0
    var control = False
    var backslash = False
    var newline = False
    for c in bytes:
        singles = singles + 1 if c == 0x27 else 0
        doubles = doubles + 1 if c == 0x22 else 0
        most_singles = max(most_singles, singles)
        most_doubles = max(most_doubles, doubles)
        if c == 0x5C:
            backslash = True
        elif c == 0x0A:
            newline = True
        elif _is_control(c):
            control = True
    if not control and not backslash and most_doubles == 0 and not newline:
        _append_quoted(out, bytes, False)
    elif not control and most_singles == 0 and not newline:
        out.append(0x27)
        out.extend(Span(bytes))
        out.append(0x27)
    elif not control and not backslash and most_doubles <= 2:
        _append_multi_line_basic(out, bytes, newline)
    elif not control and most_singles <= 2:
        _append(out, "'''")
        if newline:
            out.append(0x0A)
        out.extend(Span(bytes))
        _append(out, "'''")
    elif newline:
        _append_multi_line_basic(out, bytes, newline)
    else:
        _append_quoted(out, bytes, False)


def _append_multi_line_basic(
    mut out: List[UInt8], bytes: Span[UInt8, _], newline: Bool
):
    _append(out, '"""')
    if newline:
        out.append(0x0A)
    _append_escaped(out, bytes, True)
    _append(out, '"""')


def _append_quoted(
    mut out: List[UInt8], bytes: Span[UInt8, _], multi_line: Bool
):
    out.append(0x22)
    _append_escaped(out, bytes, multi_line)
    out.append(0x22)


def _append_escaped(
    mut out: List[UInt8], bytes: Span[UInt8, _], multi_line: Bool
):
    """The body of a basic string: `"`, `\\` and control characters escaped
    (a tab too), as the crate escapes them. A multi-line body keeps its line
    feeds and escapes only the third `"` of a run."""
    var quotes = 0
    var most = 2 if multi_line else 0
    for c in bytes:
        if c == 0x22:
            quotes += 1
            if quotes > most:
                _append(out, '\\"')
                quotes = 0
            else:
                out.append(c)
            continue
        quotes = 0
        if c == 0x08:
            _append(out, "\\b")
        elif c == 0x09:
            _append(out, "\\t")
        elif c == 0x0A:
            if multi_line:
                out.append(c)
            else:
                _append(out, "\\n")
        elif c == 0x0C:
            _append(out, "\\f")
        elif c == 0x0D:
            _append(out, "\\r")
        elif c == 0x5C:
            _append(out, "\\\\")
        elif c <= 0x1F or c == 0x7F:
            _append(out, "\\u00")
            out.append(_hex_digit(c >> 4))
            out.append(_hex_digit(c & 0x0F))
        else:
            out.append(c)


def _is_bare(c: UInt8) -> Bool:
    return (
        (c >= 0x41 and c <= 0x5A)
        or (c >= 0x61 and c <= 0x7A)
        or (c >= 0x30 and c <= 0x39)
        or c == 0x2D
        or c == 0x5F
    )


def _is_control(c: UInt8) -> Bool:
    """A control character that only an escape can write in a string value:
    all of them but tab and line feed (a key escapes a line feed too)."""
    return (c <= 0x1F and c != 0x09 and c != 0x0A) or c == 0x7F


def _append(mut out: List[UInt8], text: String):
    out.extend(Span(text.as_bytes()))


def _place(place: String, key: String) -> String:
    """`key` of the table at `place`, as a refusal names it: `"a"."b"`."""
    if place.byte_length() == 0:
        return _quoted(key)
    return String(place, ".", _quoted(key))


def _check_depth(depth: Int) raises TomlError:
    if depth > MAX_NESTING:
        raise TomlError(
            TomlRefusal.NESTING_TOO_DEEP,
            0,
            0,
            String(
                "tables and arrays nest deeper than ", MAX_NESTING, " levels"
            ),
        )


def _not_written(kind: TomlKind, place: String) -> TomlError:
    return TomlError(
        TomlRefusal.WRONG_KIND,
        0,
        0,
        String(
            "cannot write the ",
            kind,
            " at ",
            place,
            ": the writer writes strings, integers, booleans, arrays of",
            " strings and tables",
        ),
    )
