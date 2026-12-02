# =============================================================================
# lexer -- Mojo source text as logical lines of tokens.
# =============================================================================
#
# A syntactic reading, not the compiler's: it knows names, strings, numbers,
# brackets and operators, and how lines join, and nothing of types.
#
#   - A logical line is one statement line: physical lines joined while a
#     bracket is open or a line ends in `\`. Its indent is the width of the
#     leading white space of its first physical line (a tab advances to the
#     next multiple of 8). A blank line or a line holding only a comment
#     starts no logical line.
#   - A `;` outside brackets ends a logical line, and the next statement on
#     the physical line starts one with the same indent; the `;` itself is
#     dropped.
#   - A comment (`#` to the end of the line) is dropped, and so is a UTF-8
#     byte order mark at the start of the text.
#   - A string is one token, however many lines it spans: an optional prefix
#     of letters (`r`, `b`, ...) then `"`, `'`, `\"\"\"` or `'''`. A backslash
#     escapes the next byte. A single-quoted string the line ends before it
#     closes ends with the line; a triple-quoted one that never closes runs to
#     the end of the text. So no text, however malformed, makes the lexer fail.
#   - A name is a letter, `_` or any byte above 0x7F, then those and digits;
#     or a backtick name (`` `a b` ``), whose token holds the backticks.
#   - A position is a 0-based line and a 0-based UTF-8 byte offset in that
#     line (SCIP's UTF8CodeUnitOffsetFromLineStart).
# =============================================================================

comptime TOKEN_NAME: Int = 1
comptime TOKEN_STRING: Int = 2
comptime TOKEN_NUMBER: Int = 3
comptime TOKEN_OP: Int = 4


@fieldwise_init
struct Token(Copyable, Movable):
    """One token: its kind, its bytes `[start, end)` in the text, and its start
    and end positions (the end is exclusive)."""

    var kind: Int
    var start: Int
    var end: Int
    var line: Int
    var col: Int
    var end_line: Int
    var end_col: Int


@fieldwise_init
struct LogicalLine(Copyable, Movable):
    """One statement line: the indent of its first physical line and its
    tokens, never empty."""

    var indent: Int
    var tokens: List[Token]


comptime _NL: UInt8 = 0x0A
comptime _CR: UInt8 = 0x0D
comptime _SP: UInt8 = 0x20
comptime _TAB: UInt8 = 0x09
comptime _FF: UInt8 = 0x0C
comptime _HASH: UInt8 = 0x23
comptime _BSLASH: UInt8 = 0x5C
comptime _DQ: UInt8 = 0x22
comptime _SQ: UInt8 = 0x27
comptime _BTICK: UInt8 = 0x60


def is_name_start(c: UInt8) -> Bool:
    """Whether `c` can begin a name."""
    var i = Int(c)
    return (i >= 0x41 and i <= 0x5A) or (i >= 0x61 and i <= 0x7A) or i == 0x5F or i >= 0x80


def is_name_byte(c: UInt8) -> Bool:
    """Whether `c` can continue a name."""
    var i = Int(c)
    return is_name_start(c) or (i >= 0x30 and i <= 0x39)


def _is_digit(c: UInt8) -> Bool:
    return Int(c) >= 0x30 and Int(c) <= 0x39


def _is_string_prefix(b: Span[UInt8, _], start: Int, end: Int) -> Bool:
    """Whether the name `[start, end)` is a string prefix: one or two of the
    letters r, b, f, u in either case."""
    if end - start > 2:
        return False
    for i in range(start, end):
        var c = Int(b[i]) | 0x20
        if c != 0x72 and c != 0x62 and c != 0x66 and c != 0x75:
            return False
    return True


struct _Cursor:
    """A byte position with its line and column."""

    var pos: Int
    var line: Int
    var col: Int

    def __init__(out self):
        self.pos = 0
        self.line = 0
        self.col = 0

    def advance(mut self, b: Span[UInt8, _]):
        """Step over one byte, counting a newline."""
        if b[self.pos] == _NL:
            self.line += 1
            self.col = 0
        else:
            self.col += 1
        self.pos += 1


def _op_width(b: Span[UInt8, _], i: Int) -> Int:
    """The width of the operator at `i`: `...`, `**=`, `//=`, `<<=`, `>>=`,
    `->`, `**`, `//`, `<<`, `>>` and any of `=!<>+-*/%&|^@:~` followed by
    `=`; one byte otherwise."""
    var n = len(b)
    var c = b[i]
    var c1 = b[i + 1] if i + 1 < n else UInt8(0)
    var c2 = b[i + 2] if i + 2 < n else UInt8(0)
    if c == UInt8(ord(".")) and c1 == c and c2 == c:
        return 3
    var doubled = (
        c == UInt8(ord("*")) or c == UInt8(ord("/")) or c == UInt8(ord("<")) or c == UInt8(ord(">"))
    ) and c1 == c
    if doubled:
        return 3 if c2 == UInt8(ord("=")) else 2
    if c == UInt8(ord("-")) and c1 == UInt8(ord(">")):
        return 2
    if c1 == UInt8(ord("=")):
        var s = String("=!<>+-*/%&|^@:~")
        var sb = s.as_bytes()
        for k in range(len(sb)):
            if sb[k] == c:
                return 2
    return 1


def _skip_string(b: Span[UInt8, _], mut cur: _Cursor):
    """Step over the string whose opening quote is at `cur`."""
    var n = len(b)
    var q = b[cur.pos]
    var triple = cur.pos + 2 < n and b[cur.pos + 1] == q and b[cur.pos + 2] == q
    if triple:
        for _ in range(3):
            cur.advance(b)
        while cur.pos < n:
            if b[cur.pos] == _BSLASH and cur.pos + 1 < n:
                cur.advance(b)
                cur.advance(b)
                continue
            if b[cur.pos] == q and cur.pos + 2 < n and b[cur.pos + 1] == q and b[cur.pos + 2] == q:
                for _ in range(3):
                    cur.advance(b)
                return
            cur.advance(b)
        return
    cur.advance(b)
    while cur.pos < n:
        var c = b[cur.pos]
        if c == _NL or c == _CR:
            return
        if c == _BSLASH and cur.pos + 1 < n and b[cur.pos + 1] != _NL:
            cur.advance(b)
            cur.advance(b)
            continue
        cur.advance(b)
        if c == q:
            return


def logical_lines(text: String) -> List[LogicalLine]:
    """The logical lines of `text`, in order (see the module header)."""
    var b = text.as_bytes()
    var n = len(b)
    var out = List[LogicalLine]()
    var tokens = List[Token]()
    var indent = 0
    var depth = 0
    var at_line_start = True
    var cur = _Cursor()
    # A UTF-8 byte order mark is skipped; columns on the first line still
    # count its three bytes.
    if n >= 3 and b[0] == 0xEF and b[1] == 0xBB and b[2] == 0xBF:
        for _ in range(3):
            cur.advance(b)
    while cur.pos < n:
        if at_line_start:
            at_line_start = False
            if depth == 0 and len(tokens) == 0:
                var width = 0
                while cur.pos < n and (b[cur.pos] == _SP or b[cur.pos] == _TAB or b[cur.pos] == _FF):
                    if b[cur.pos] == _TAB:
                        width = (width // 8 + 1) * 8
                    elif b[cur.pos] == _SP:
                        width += 1
                    cur.advance(b)
                indent = width
                continue
        var c = b[cur.pos]
        if c == _NL:
            cur.advance(b)
            at_line_start = True
            if depth == 0 and len(tokens) > 0:
                out.append(LogicalLine(indent, tokens^))
                tokens = List[Token]()
            continue
        if c == _SP or c == _TAB or c == _CR or c == _FF:
            cur.advance(b)
            continue
        if c == _HASH:
            while cur.pos < n and b[cur.pos] != _NL:
                cur.advance(b)
            continue
        if c == _BSLASH and cur.pos + 1 < n and (b[cur.pos + 1] == _NL or b[cur.pos + 1] == _CR):
            # A line continuation: the next physical line joins this one.
            cur.advance(b)
            if b[cur.pos] == _CR:
                cur.advance(b)
            if cur.pos < n and b[cur.pos] == _NL:
                cur.advance(b)
            continue
        var start = cur.pos
        var line = cur.line
        var col = cur.col
        var kind: Int
        if c == _DQ or c == _SQ:
            _skip_string(b, cur)
            kind = TOKEN_STRING
        elif c == _BTICK:
            cur.advance(b)
            while cur.pos < n and b[cur.pos] != _BTICK and b[cur.pos] != _NL:
                cur.advance(b)
            if cur.pos < n and b[cur.pos] == _BTICK:
                cur.advance(b)
            kind = TOKEN_NAME
        elif is_name_start(c):
            while cur.pos < n and is_name_byte(b[cur.pos]):
                cur.advance(b)
            kind = TOKEN_NAME
            if cur.pos < n and (b[cur.pos] == _DQ or b[cur.pos] == _SQ) and _is_string_prefix(b, start, cur.pos):
                _skip_string(b, cur)
                kind = TOKEN_STRING
        elif _is_digit(c) or (c == UInt8(ord(".")) and cur.pos + 1 < n and _is_digit(b[cur.pos + 1])):
            while cur.pos < n:
                var d = b[cur.pos]
                if is_name_byte(d) or d == UInt8(ord(".")):
                    cur.advance(b)
                elif (d == UInt8(ord("+")) or d == UInt8(ord("-"))) and (Int(b[cur.pos - 1]) | 0x20) == 0x65:
                    cur.advance(b)
                else:
                    break
            kind = TOKEN_NUMBER
        elif c == UInt8(ord(";")) and depth == 0:
            cur.advance(b)
            if len(tokens) > 0:
                out.append(LogicalLine(indent, tokens^))
                tokens = List[Token]()
            continue
        else:
            var w = _op_width(b, cur.pos)
            for _ in range(w):
                cur.advance(b)
            kind = TOKEN_OP
            if c == UInt8(ord("(")) or c == UInt8(ord("[")) or c == UInt8(ord("{")):
                depth += 1
            elif (c == UInt8(ord(")")) or c == UInt8(ord("]")) or c == UInt8(ord("}"))) and depth > 0:
                depth -= 1
        tokens.append(Token(kind, start, cur.pos, line, col, cur.line, cur.col))
    if len(tokens) > 0:
        out.append(LogicalLine(indent, tokens^))
    return out^
