# =============================================================================
# lexer -- Zig source text to tokens, with every bracket matched.
# =============================================================================
#
# Private to the package (nothing here but SCIP_ZIG_SYNTAX is exported): the
# tokens of the Zig grammar of ZIG_LANGUAGE_VERSION that the declaration
# parser reads. Each token is a kind and a byte range of the source; its text
# is the source's bytes in that range.
#
#   identifiers   a bare name (a keyword is its own kind), `@"..."` (a
#                 quoted name) and `@name` (a builtin)
#   literals      a string, one line of a multiline string (`\\` to the end
#                 of the line), a character and a number
#   comments      a doc comment (`///`, not `////`) and a container doc
#                 comment (`//!`) are tokens; any other comment is dropped
#   punctuation   Zig's operators, longest first
#
# A string, a character literal or a quoted name that reaches the end of its
# line, `@` followed by neither a name nor `"`, and a byte that starts no token
# (a non-ASCII byte outside a literal or a comment) are refused. After the
# lexing every `(`, `[` and `{` is matched with its closer, and an unclosed
# opener, a closer with no opener and a closer of another kind are refused.
# A UTF-8 byte order mark at the start is skipped, as Zig does. Every refusal
# raises an Error that begins SCIP_ZIG_SYNTAX and names the
# 1-based line and column.

comptime SCIP_ZIG_SYNTAX: String = "ScipZigError.SYNTAX"
"""The token every refusal of Zig text begins with."""

comptime _TK_IDENT: Int = 1
comptime _TK_KEYWORD: Int = 2
comptime _TK_QUOTED_IDENT: Int = 3
comptime _TK_BUILTIN: Int = 4
comptime _TK_STRING: Int = 5
comptime _TK_MULTILINE_STRING: Int = 6
comptime _TK_CHAR: Int = 7
comptime _TK_NUMBER: Int = 8
comptime _TK_DOC_COMMENT: Int = 9
comptime _TK_CONTAINER_DOC_COMMENT: Int = 10
comptime _TK_PUNCT: Int = 11

# Zig's operators and punctuation, longest first, so the first match is the
# longest one.
comptime _PUNCTUATION: List[String] = [
    "<<|=",
    "<<=",
    ">>=",
    "...",
    "+%=",
    "-%=",
    "*%=",
    "+|=",
    "-|=",
    "*|=",
    "<<|",
    "==",
    "=>",
    "!=",
    "||",
    "|=",
    "%=",
    "^=",
    "+=",
    "-=",
    "*=",
    "/=",
    "&=",
    "<=",
    ">=",
    "<<",
    ">>",
    "++",
    "**",
    "+%",
    "-%",
    "*%",
    "+|",
    "-|",
    "*|",
    "->",
    "..",
    ".*",
    ".?",
    "!",
    "|",
    "=",
    "(",
    ")",
    ";",
    "%",
    "{",
    "}",
    "[",
    "]",
    ".",
    "^",
    "+",
    "-",
    "*",
    ":",
    "/",
    "&",
    "?",
    "<",
    ">",
    "~",
    ",",
]

# The keywords of the Zig grammar.
comptime _KEYWORDS: List[String] = [
    "addrspace",
    "align",
    "allowzero",
    "and",
    "anyframe",
    "anytype",
    "asm",
    "async",
    "await",
    "break",
    "callconv",
    "catch",
    "comptime",
    "const",
    "continue",
    "defer",
    "else",
    "enum",
    "errdefer",
    "error",
    "export",
    "extern",
    "fn",
    "for",
    "if",
    "inline",
    "linksection",
    "noalias",
    "noinline",
    "nosuspend",
    "opaque",
    "or",
    "orelse",
    "packed",
    "pub",
    "resume",
    "return",
    "struct",
    "suspend",
    "switch",
    "test",
    "threadlocal",
    "try",
    "union",
    "unreachable",
    "usingnamespace",
    "var",
    "volatile",
    "while",
]


@fieldwise_init
struct _ZigToken(Copyable, Movable, ImplicitlyCopyable):
    """One token of Zig source.

    Fields:
        kind: Which `TK_*` it is.
        start: The offset of its first byte.
        end: The offset just past its last byte.
    """

    var kind: Int
    var start: Int
    var end: Int


def _is_letter(c: UInt8) -> Bool:
    var i = Int(c)
    return (i >= 0x41 and i <= 0x5A) or (i >= 0x61 and i <= 0x7A) or i == 0x5F


def _is_digit(c: UInt8) -> Bool:
    return Int(c) >= 0x30 and Int(c) <= 0x39


def _is_name_byte(c: UInt8) -> Bool:
    return _is_letter(c) or _is_digit(c)


def _byte_text(b: Span[UInt8, _], start: Int, end: Int) -> String:
    """The text of `b[start:end)`; the lexer cuts only at ASCII bytes, so a
    piece of valid UTF-8 is valid UTF-8."""
    var buf = List[UInt8](capacity=end - start)
    for i in range(start, end):
        buf.append(b[i])
    return String(unsafe_from_utf8=Span(buf))


def _bytes_equal(b: Span[UInt8, _], start: Int, end: Int, word: String) -> Bool:
    """Whether `b[start:end)` is the text `word`."""
    var w = word.as_bytes()
    if len(w) != end - start:
        return False
    for i in range(len(w)):
        if b[start + i] != w[i]:
            return False
    return True


def _line_starts(b: Span[UInt8, _]) -> List[Int]:
    """The offset of the first byte of each line."""
    var out: List[Int] = [0]
    for i in range(len(b)):
        if b[i] == 0x0A:
            out.append(i + 1)
    return out^


def _line_of(starts: List[Int], offset: Int) -> Int:
    """The 0-based line holding byte `offset`."""
    var lo = 0
    var hi = len(starts) - 1
    while lo < hi:
        var mid = (lo + hi + 1) // 2
        if starts[mid] <= offset:
            lo = mid
        else:
            hi = mid - 1
    return lo


def _syntax_error(starts: List[Int], offset: Int, var what: String) -> Error:
    """A refusal naming the 1-based line and column of byte `offset`."""
    var line = _line_of(starts, offset)
    return Error(
        SCIP_ZIG_SYNTAX
        + ": line "
        + String(line + 1)
        + " column "
        + String(offset - starts[line] + 1)
        + ": "
        + what^
    )


def _end_of_line(b: Span[UInt8, _], pos: Int) -> Int:
    var i = pos
    while i < len(b) and b[i] != 0x0A:
        i += 1
    return i


def _quoted_end(b: Span[UInt8, _], starts: List[Int], open: Int, quote: UInt8, what: String) raises -> Int:
    """The offset just past the closing `quote` of the literal opened at
    `open`; a backslash escapes the byte after it."""
    var i = open + 1
    while i < len(b):
        var c = b[i]
        if c == 0x0A:
            break
        if c == 0x5C:  # backslash
            i += 2
            continue
        if c == quote:
            return i + 1
        i += 1
    raise _syntax_error(starts, open, what + " is not closed on its line")


def _is_keyword(b: Span[UInt8, _], start: Int, end: Int, words: List[String]) -> Bool:
    for i in range(len(words)):
        if _bytes_equal(b, start, end, words[i]):
            return True
    return False


def _punct_len(b: Span[UInt8, _], pos: Int, ops: List[String]) -> Int:
    """The length of the longest operator at `pos`, 0 when none starts there."""
    for i in range(len(ops)):
        var n = ops[i].byte_length()
        if pos + n <= len(b) and _bytes_equal(b, pos, pos + n, ops[i]):
            return n
    return 0


def _lex_zig(source: String) raises -> List[_ZigToken]:
    """The tokens of `source`, comments other than doc comments dropped.

    Raises:
        An Error beginning SCIP_ZIG_SYNTAX: an unclosed string, character
        literal or quoted name, a lone `@`, or a byte that starts no token.
    """
    var b = source.as_bytes()
    var starts = _line_starts(b)
    var words = materialize[_KEYWORDS]()
    var ops = materialize[_PUNCTUATION]()
    var out = List[_ZigToken]()
    var n = len(b)
    var i = 0
    if n >= 3 and b[0] == 0xEF and b[1] == 0xBB and b[2] == 0xBF:
        # A UTF-8 byte order mark, which Zig skips.
        i = 3
    while i < n:
        var c = b[i]
        if c == 0x20 or c == 0x09 or c == 0x0A or c == 0x0D:
            i += 1
            continue
        if c == 0x2F and i + 1 < n and b[i + 1] == 0x2F:  # //
            var e = _end_of_line(b, i)
            if i + 2 < n and b[i + 2] == 0x2F and not (i + 3 < n and b[i + 3] == 0x2F):
                out.append(_ZigToken(_TK_DOC_COMMENT, i, e))
            elif i + 2 < n and b[i + 2] == 0x21:  # //!
                out.append(_ZigToken(_TK_CONTAINER_DOC_COMMENT, i, e))
            i = e
            continue
        if c == 0x5C and i + 1 < n and b[i + 1] == 0x5C:  # \\ multiline string line
            var e = _end_of_line(b, i)
            out.append(_ZigToken(_TK_MULTILINE_STRING, i, e))
            i = e
            continue
        if _is_letter(c):
            var e = i + 1
            while e < n and _is_name_byte(b[e]):
                e += 1
            out.append(_ZigToken(_TK_KEYWORD if _is_keyword(b, i, e, words) else _TK_IDENT, i, e))
            i = e
            continue
        if c == 0x40:  # @
            if i + 1 < n and b[i + 1] == 0x22:
                var e = _quoted_end(b, starts, i + 1, 0x22, "a quoted name")
                out.append(_ZigToken(_TK_QUOTED_IDENT, i, e))
                i = e
                continue
            if i + 1 < n and _is_letter(b[i + 1]):
                var e = i + 2
                while e < n and _is_name_byte(b[e]):
                    e += 1
                out.append(_ZigToken(_TK_BUILTIN, i, e))
                i = e
                continue
            raise _syntax_error(starts, i, "`@` is followed by neither a name nor `\"`")
        if c == 0x22:  # "
            var e = _quoted_end(b, starts, i, 0x22, "a string")
            out.append(_ZigToken(_TK_STRING, i, e))
            i = e
            continue
        if c == 0x27:  # '
            var e = _quoted_end(b, starts, i, 0x27, "a character literal")
            out.append(_ZigToken(_TK_CHAR, i, e))
            i = e
            continue
        if _is_digit(c):
            # A decimal exponent is `e`, a hexadecimal one `p` (`e` is a
            # hexadecimal digit), either upper case.
            var hex = c == 0x30 and i + 1 < n and (b[i + 1] == 0x78 or b[i + 1] == 0x58)
            var e = i + 1
            while e < n:
                var d = b[e]
                var low = b[e - 1] | 0x20
                if _is_name_byte(d):
                    e += 1
                elif d == 0x2E and e + 1 < n and _is_digit(b[e + 1]):  # 1.5, not 0..5
                    e += 1
                elif (d == 0x2B or d == 0x2D) and ((hex and low == 0x70) or (not hex and low == 0x65)):
                    # The sign of an exponent: 1e-5, 0x1p+3.
                    e += 1
                else:
                    break
            out.append(_ZigToken(_TK_NUMBER, i, e))
            i = e
            continue
        var p = _punct_len(b, i, ops)
        if p == 0:
            raise _syntax_error(starts, i, "byte " + String(Int(c)) + " starts no token")
        out.append(_ZigToken(_TK_PUNCT, i, i + p))
        i += p
    return out^


def _closer_of(b: Span[UInt8, _], t: _ZigToken) -> UInt8:
    """The closer of the opener `t`, 0 when `t` is not an opener."""
    if t.kind != _TK_PUNCT or t.end - t.start != 1:
        return 0
    var c = b[t.start]
    if c == 0x28:
        return 0x29
    if c == 0x5B:
        return 0x5D
    if c == 0x7B:
        return 0x7D
    return 0


def _is_closer(b: Span[UInt8, _], t: _ZigToken) -> Bool:
    if t.kind != _TK_PUNCT or t.end - t.start != 1:
        return False
    var c = b[t.start]
    return c == 0x29 or c == 0x5D or c == 0x7D


def _match_brackets(source: String, tokens: List[_ZigToken]) raises -> List[Int]:
    """For each token, the index of the bracket it is matched with, or -1
    for a token that is not a bracket.

    Raises:
        An Error beginning SCIP_ZIG_SYNTAX: an opener never closed, a closer
        with no opener, or a closer of another kind than its opener.
    """
    var b = source.as_bytes()
    var starts = _line_starts(b)
    var partner = List[Int](length=len(tokens), fill=-1)
    var open = List[Int]()
    for i in range(len(tokens)):
        var t = tokens[i]
        if _closer_of(b, t) != 0:
            open.append(i)
        elif _is_closer(b, t):
            if len(open) == 0:
                raise _syntax_error(starts, t.start, "`" + _byte_text(b, t.start, t.end) + "` closes nothing")
            var o = open.pop()
            if _closer_of(b, tokens[o]) != b[t.start]:
                raise _syntax_error(
                    starts,
                    t.start,
                    "`"
                    + _byte_text(b, t.start, t.end)
                    + "` closes the `"
                    + _byte_text(b, tokens[o].start, tokens[o].end)
                    + "` of line "
                    + String(_line_of(starts, tokens[o].start) + 1),
                )
            partner[o] = i
            partner[i] = o
    if len(open) > 0:
        var t = tokens[open[len(open) - 1]]
        raise _syntax_error(starts, t.start, "`" + _byte_text(b, t.start, t.end) + "` is never closed")
    return partner^
