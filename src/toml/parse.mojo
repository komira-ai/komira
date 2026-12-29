# =============================================================================
# toml/parse.mojo — `parse_toml`: a TOML 1.0.0 document to a `TomlValue`.
# =============================================================================
#
# The document is read in one pass into an arena of nodes (`_Doc`), then
# turned into the owned `TomlValue` tree. The arena exists so that the rules
# about defining a key twice can be judged on each table where it stands:
#
#   * a key is defined once per table (`DUPLICATE_KEY`, at the key);
#   * a table header (`[a.b]`) defines its table once. The tables it passes
#     through (`a`) are made if missing and may be defined by a header later;
#   * dotted keys (`a.b = 1`) make their tables as they go. A dotted key may
#     not enter a table that a header defined, nor an array of tables. Once the
#     section that made them ends, those tables count as defined, so a later
#     header or dotted key may not reopen them; a header may still define a
#     table under them (`[fruit.apple.texture]`);
#   * an inline table (`{...}`) and an array written as a value (`[...]`) are
#     complete when they close: nothing may be added to them or under them;
#   * `[[a]]` appends a new table to the array of tables `a`, made if missing;
#     a header under it (`[a.b]`) is in that newest table.
#
# These are the rules of the TOML 1.0.0 specification ("Table", "Inline
# Table", "Array of Tables"), and where the text leaves a case open they are
# the rules of Python's `tomllib`, whose model this follows.
#
# Bounds: tables and arrays nest at most `MAX_NESTING` deep, counting the
# document as depth 0 (`NESTING_TOO_DEEP`). The parser recurses only into an
# array or an inline table, and building, copying and destroying the result
# recurse once per level, so the bound keeps every recursion short. Each key
# is found in its table through one hash index over the whole document, so a
# table with many keys costs no more per key than a small one.
# =============================================================================

from std.collections import Dict

from toml.error import TomlError, TomlRefusal, _quoted
from toml.numbers import _parse_bare
from toml.scan import (
    _Scanner,
    _expect_line_end,
    _first_bad_utf8,
    _parse_string,
    _skip_comment,
    _skip_ws,
    _skip_ws_lines_comments,
    _take_line_end,
)
from toml.value import TomlKind, TomlValue

comptime MAX_NESTING: Int = 128
"""How deep tables and arrays may nest. The document is depth 0, so
`a = [[1]]` reaches depth 2 and `[a.b]` depth 2."""


def parse_toml(text: Span[UInt8, _]) raises TomlError -> TomlValue:
    """The TOML 1.0.0 document `text` as a table. Raises a `TomlError` that
    names the refusal and its line and column for any text that is not a valid
    document: not UTF-8, a syntax error, a key or table defined twice, a bad
    escape, number or date, or nesting past `MAX_NESTING`."""
    var s = _Scanner(text)
    var bad = _first_bad_utf8(s.b)
    if bad >= 0:
        raise s.error(
            TomlRefusal.NOT_UTF8, bad, "the document is not valid UTF-8"
        )
    var doc = _Doc()
    var section = 0
    while True:
        _skip_ws(s)
        if s.at_end():
            break
        var c = s.peek()
        if c == 0x23:  # #
            _skip_comment(s)
        elif _take_line_end(s):
            continue
        elif c == 0x5B:  # [
            doc.end_section()
            if s.peek_at(1) == 0x5B:
                section = _array_table_header(s, doc)
            else:
                section = _table_header(s, doc)
            _expect_line_end(s)
        else:
            _key_value(s, doc, section)
            _expect_line_end(s)
    return doc.build(0)


# =============================================================================
# The arena.
# =============================================================================


struct _Node(Copyable, Movable):
    """A table, an array or a scalar of the document being read."""

    var value: TomlValue
    """A scalar's value; for a table or an array, an empty value of its kind
    (its members are `children`)."""
    var children: List[Int]
    var keys: List[String]
    var depth: Int
    var defined: Bool
    """A table a header defined, or that dotted keys defined in a section that
    has ended: no header may define it again, no dotted key may enter it."""
    var closed: Bool
    """An inline table or a static array, or any node inside one: nothing may
    be added to it."""
    var array_of_tables: Bool

    def __init__(out self, var value: TomlValue, depth: Int):
        self.value = value^
        self.children = List[Int]()
        self.keys = List[String]()
        self.depth = depth
        self.defined = False
        self.closed = False
        self.array_of_tables = False

    def is_table(self) -> Bool:
        return self.value.kind() == TomlKind.TABLE

    def is_array(self) -> Bool:
        return self.value.kind() == TomlKind.ARRAY


struct _Doc(Movable):
    var nodes: List[_Node]
    var index: Dict[String, Int]
    """`"<table id>:<key>"` to the node of that key."""
    var dotted: List[Int]
    """The tables dotted keys entered or made in the section being read."""

    def __init__(out self):
        self.nodes = List[_Node]()
        self.nodes.append(_Node(TomlValue(TomlKind.TABLE), 0))
        self.index = Dict[String, Int]()
        self.dotted = List[Int]()

    def new_node(
        mut self,
        s: _Scanner,
        var value: TomlValue,
        parent: Int,
        at: Int,
    ) raises TomlError -> Int:
        var depth = self.nodes[parent].depth + 1
        var kind = value.kind()
        if depth > MAX_NESTING and (
            kind == TomlKind.TABLE or kind == TomlKind.ARRAY
        ):
            raise s.error(
                TomlRefusal.NESTING_TOO_DEEP,
                at,
                String(
                    "tables and arrays nest deeper than ", MAX_NESTING, " levels"
                ),
            )
        self.nodes.append(_Node(value^, depth))
        return len(self.nodes) - 1

    def child(self, table: Int, key: String) -> Int:
        """The node of `key` in `table`, or -1."""
        var found = self.index.get(String(table, ":", key))
        if found:
            return found.value()
        return -1

    def add(mut self, table: Int, var key: String, node: Int):
        self.index[String(table, ":", key)] = node
        self.nodes[table].keys.append(key^)
        self.nodes[table].children.append(node)

    def new_table(
        mut self, s: _Scanner, table: Int, key: String, at: Int
    ) raises TomlError -> Int:
        """A new empty table under `key` in `table`."""
        var t = self.new_node(s, TomlValue(TomlKind.TABLE), table, at)
        self.add(table, key.copy(), t)
        return t

    def end_section(mut self):
        """The tables dotted keys made or entered are defined from here on."""
        for i in range(len(self.dotted)):
            self.nodes[self.dotted[i]].defined = True
        self.dotted.clear()

    def close(mut self, root: Int):
        """Marks `root` and everything under it complete."""
        var stack = List[Int]()
        stack.append(root)
        while len(stack) > 0:
            var n = stack.pop()
            self.nodes[n].closed = True
            for i in range(len(self.nodes[n].children)):
                stack.append(self.nodes[n].children[i])

    def build(self, n: Int) -> TomlValue:
        ref node = self.nodes[n]
        if not node.is_table() and not node.is_array():
            return node.value.copy()
        var v = TomlValue(node.value.kind())
        for i in range(len(node.children)):
            v._items.append(self.build(node.children[i]))
        if node.is_table():
            v._keys = node.keys.copy()
        return v^


# =============================================================================
# Keys.
# =============================================================================


def _is_bare_key_char(c: Int) -> Bool:
    return (
        (c >= 0x30 and c <= 0x39)
        or (c >= 0x41 and c <= 0x5A)
        or (c >= 0x61 and c <= 0x7A)
        or c == 0x5F
        or c == 0x2D
    )


def _parse_key(mut s: _Scanner) raises TomlError -> List[String]:
    """A key at the position: one or more simple keys joined by dots, with
    spaces or tabs allowed around each dot."""
    var parts = List[String]()
    while True:
        var c = s.peek()
        if c == 0x22 or c == 0x27:  # " '
            if s.peek_at(1) == c and s.peek_at(2) == c:
                raise s.error(
                    TomlRefusal.SYNTAX,
                    s.pos,
                    "a multi-line string cannot be a key",
                )
            parts.append(_parse_string(s))
        else:
            var start = s.pos
            while _is_bare_key_char(s.peek()):
                s.pos += 1
            if s.pos == start:
                raise s.error(TomlRefusal.SYNTAX, s.pos, "expected a key")
            parts.append(s.text(start, s.pos))
        _skip_ws(s)
        if s.peek() != 0x2E:  # .
            return parts^
        s.pos += 1
        _skip_ws(s)


def _dotted_name(parts: List[String], count: Int) -> String:
    """The first `count` parts, each quoted, joined by dots, for a message."""
    var out = String()
    for i in range(count):
        if i > 0:
            out += "."
        out += _quoted(parts[i])
    return out


def _duplicate(
    s: _Scanner, at: Int, parts: List[String], count: Int, why: String
) -> TomlError:
    return s.error(
        TomlRefusal.DUPLICATE_KEY,
        at,
        String(_dotted_name(parts, count), " ", why),
    )


# =============================================================================
# Table headers.
# =============================================================================


def _header_parent(
    s: _Scanner, mut doc: _Doc, parts: List[String], at: Int
) raises TomlError -> Int:
    """The table that holds the last part of a header's key: every part
    before it is entered (the newest table of an array of tables) or made."""
    var node = 0
    for i in range(len(parts) - 1):
        var c = doc.child(node, parts[i])
        if c < 0:
            node = doc.new_table(s, node, parts[i], at)
            continue
        if doc.nodes[c].is_table():
            if doc.nodes[c].closed:
                raise _duplicate(
                    s, at, parts, i + 1, "is an inline table, which is complete"
                )
            node = c
        elif doc.nodes[c].array_of_tables:
            ref arr = doc.nodes[c]
            node = arr.children[len(arr.children) - 1]
        else:
            raise _duplicate(
                s, at, parts, i + 1, "already holds a value that is not a table"
            )
    return node


def _table_header(mut s: _Scanner, mut doc: _Doc) raises TomlError -> Int:
    """`[key]`: answers the table it defines."""
    s.pos += 1
    _skip_ws(s)
    var at = s.pos
    var parts = _parse_key(s)
    if s.peek() != 0x5D:  # ]
        raise s.error(TomlRefusal.SYNTAX, s.pos, "expected ] to end the table header")
    s.pos += 1
    var parent = _header_parent(s, doc, parts, at)
    var last = parts[len(parts) - 1]
    var c = doc.child(parent, last)
    if c < 0:
        c = doc.new_table(s, parent, last, at)
    else:
        ref node = doc.nodes[c]
        if not node.is_table():
            if node.array_of_tables:
                raise _duplicate(s, at, parts, len(parts), "is an array of tables")
            raise _duplicate(
                s, at, parts, len(parts), "already holds a value that is not a table"
            )
        if node.closed:
            raise _duplicate(
                s, at, parts, len(parts), "is an inline table, which is complete"
            )
        if node.defined:
            raise _duplicate(s, at, parts, len(parts), "is already defined")
    doc.nodes[c].defined = True
    return c


def _array_table_header(mut s: _Scanner, mut doc: _Doc) raises TomlError -> Int:
    """`[[key]]`: appends a table to the array of tables `key` and answers
    it."""
    s.pos += 2
    _skip_ws(s)
    var at = s.pos
    var parts = _parse_key(s)
    for _ in range(2):
        if s.peek() != 0x5D:  # ]
            raise s.error(
                TomlRefusal.SYNTAX, s.pos, "expected ]] to end the header"
            )
        s.pos += 1
    var parent = _header_parent(s, doc, parts, at)
    var last = parts[len(parts) - 1]
    var arr = doc.child(parent, last)
    if arr < 0:
        arr = doc.new_node(s, TomlValue(TomlKind.ARRAY), parent, at)
        doc.nodes[arr].array_of_tables = True
        doc.add(parent, last.copy(), arr)
    elif not doc.nodes[arr].array_of_tables:
        var why = String("is already defined, and not as an array of tables")
        if doc.nodes[arr].is_array():
            why = "is an array written as a value, which is complete"
        raise _duplicate(s, at, parts, len(parts), why)
    var t = doc.new_node(s, TomlValue(TomlKind.TABLE), arr, at)
    doc.nodes[t].defined = True
    doc.nodes[arr].children.append(t)
    return t


# =============================================================================
# Key/value pairs.
# =============================================================================


def _key_value(mut s: _Scanner, mut doc: _Doc, section: Int) raises TomlError:
    """`key = value` in the section's table."""
    var at = s.pos
    var parts = _parse_key(s)
    var node = section
    for i in range(len(parts) - 1):
        var c = doc.child(node, parts[i])
        if c < 0:
            c = doc.new_table(s, node, parts[i], at)
        else:
            ref n = doc.nodes[c]
            if not n.is_table():
                if n.array_of_tables:
                    raise _duplicate(s, at, parts, i + 1, "is an array of tables")
                raise _duplicate(
                    s, at, parts, i + 1, "already holds a value that is not a table"
                )
            if n.closed:
                raise _duplicate(
                    s, at, parts, i + 1, "is an inline table, which is complete"
                )
            if n.defined:
                raise _duplicate(
                    s,
                    at,
                    parts,
                    i + 1,
                    "is a table defined in another section; dotted keys cannot add to it",
                )
        doc.dotted.append(c)
        node = c
    _assign(s, doc, node, parts, at)


def _assign(
    mut s: _Scanner, mut doc: _Doc, table: Int, parts: List[String], at: Int
) raises TomlError:
    """The `=` and the value of a pair whose key is `parts`, stored under the
    last part in `table`."""
    var last = parts[len(parts) - 1]
    if doc.child(table, last) >= 0:
        raise _duplicate(s, at, parts, len(parts), "is defined twice")
    if s.peek() != 0x3D:  # =
        raise s.error(TomlRefusal.SYNTAX, s.pos, "expected = after a key")
    s.pos += 1
    _skip_ws(s)
    var v = _value(s, doc, table)
    doc.add(table, last.copy(), v)


# =============================================================================
# Values.
# =============================================================================


def _value(mut s: _Scanner, mut doc: _Doc, parent: Int) raises TomlError -> Int:
    """The value at the position, as a new node under `parent`."""
    var at = s.pos
    var c = s.peek()
    if c == 0x22 or c == 0x27:  # " '
        var v = TomlValue(TomlKind.STRING)
        v._text = _parse_string(s)
        return doc.new_node(s, v^, parent, at)
    if c == 0x5B:  # [
        return _array(s, doc, parent)
    if c == 0x7B:  # {
        return _inline_table(s, doc, parent)
    var v = _parse_bare(s)
    return doc.new_node(s, v^, parent, at)


def _array(mut s: _Scanner, mut doc: _Doc, parent: Int) raises TomlError -> Int:
    var arr = doc.new_node(s, TomlValue(TomlKind.ARRAY), parent, s.pos)
    s.pos += 1
    while True:
        _skip_ws_lines_comments(s)
        if s.peek() == 0x5D:  # ]
            s.pos += 1
            break
        var e = _value(s, doc, arr)
        doc.nodes[arr].children.append(e)
        _skip_ws_lines_comments(s)
        var c = s.peek()
        if c == 0x2C:  # ,
            s.pos += 1
            continue
        if c == 0x5D:
            s.pos += 1
            break
        raise s.error(
            TomlRefusal.SYNTAX, s.pos, "expected , or ] after an array element"
        )
    doc.close(arr)
    return arr


def _inline_table(
    mut s: _Scanner, mut doc: _Doc, parent: Int
) raises TomlError -> Int:
    var table = doc.new_node(s, TomlValue(TomlKind.TABLE), parent, s.pos)
    s.pos += 1
    _skip_ws(s)
    if s.peek() == 0x7D:  # }
        s.pos += 1
        doc.close(table)
        return table
    while True:
        var at = s.pos
        var parts = _parse_key(s)
        var node = table
        for i in range(len(parts) - 1):
            var c = doc.child(node, parts[i])
            if c < 0:
                c = doc.new_table(s, node, parts[i], at)
            elif not doc.nodes[c].is_table() or doc.nodes[c].closed:
                raise _duplicate(
                    s,
                    at,
                    parts,
                    i + 1,
                    "is already defined in this inline table, and not as a table dotted keys can add to",
                )
            node = c
        _assign(s, doc, node, parts, at)
        _skip_ws(s)
        var c = s.peek()
        if c == 0x2C:  # ,
            s.pos += 1
            _skip_ws(s)
            continue
        if c == 0x7D:
            s.pos += 1
            break
        raise s.error(
            TomlRefusal.SYNTAX,
            s.pos,
            "expected , or } after a key/value pair of an inline table",
        )
    doc.close(table)
    return table
