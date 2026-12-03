# =============================================================================
# lexer -- the tokens of a `.proto` file, with their positions.
# =============================================================================
#
# A token is an identifier, a number, a quoted string or one punctuation
# byte, with the line it is on and its first and end byte on that line, all
# zero-based (the UTF-8 offsets SCIP's `UTF8CodeUnitOffsetFromLineStart`
# names). Whitespace, comments and a byte order mark at the start of the
# file are dropped. The `//` comment lines that
# stand alone on the lines just above a token, with no blank line or other
# comment between, are that token's leading comment (`doc`): the
# documentation of what it starts.
#
# The lexer reads protoc's tokens and nothing richer: an identifier is
# `[A-Za-z_][A-Za-z0-9_]*`; a number starts with a digit, or a `.` before a
# digit, and runs over letters, digits, `_` and `.`, and a sign right after an
# exponent `e` or `E` of a decimal number; a string is `"..."` or `'...'` on one
# line, its `\\`, `\"` and `\'` escapes decoded and every other escape kept
# as written. A string that reaches the end of its line, a `/*` comment with
# no `*/`, and a byte outside a string or comment that is none of these and
# not ASCII punctuation are refused, naming the file, the line and the
# column (both one-based).

comptime TOKEN_IDENT: Int = 1
comptime TOKEN_NUMBER: Int = 2
comptime TOKEN_STRING: Int = 3
comptime TOKEN_PUNCT: Int = 4

comptime SCIP_PROTO_SYNTAX: String = "ScipProtoError.SYNTAX"
"""The token every refusal of a file that does not parse begins with."""


def syntax_error(path: String, line: Int, col: Int, what: String) -> Error:
    """The refusal `SCIP_PROTO_SYNTAX: <path>:<line>:<col>: <what>`, the
    position one-based."""
    return Error(SCIP_PROTO_SYNTAX + ": " + path + ":" + String(line + 1) + ":" + String(col + 1) + ": " + what)


@fieldwise_init
struct Token(Copyable, Movable):
    """One token.

    Fields:
        kind: Which `TOKEN_*` it is.
        text: The identifier, the number as written, the decoded string or
            the punctuation byte.
        line: The zero-based line it starts on.
        start: Its first byte's zero-based offset in that line.
        end_line: The line its last byte is on (the line it starts on: no
            token spans lines).
        end: The offset after its last byte in `end_line`.
        doc: Its leading comment, one string per comment line.
    """

    var kind: Int
    var text: String
    var line: Int
    var start: Int
    var end_line: Int
    var end: Int
    var doc: List[String]

    def is_punct(self, p: String) -> Bool:
        """Whether it is the punctuation byte `p`."""
        return self.kind == TOKEN_PUNCT and self.text == p

    def is_word(self, w: String) -> Bool:
        """Whether it is the identifier `w`."""
        return self.kind == TOKEN_IDENT and self.text == w


def _is_letter(c: UInt8) -> Bool:
    return (c >= UInt8(ord("a")) and c <= UInt8(ord("z"))) or (c >= UInt8(ord("A")) and c <= UInt8(ord("Z"))) or c == UInt8(ord("_"))


def _is_digit(c: UInt8) -> Bool:
    return c >= UInt8(ord("0")) and c <= UInt8(ord("9"))


def _is_space(c: UInt8) -> Bool:
    # space, \t, \n, \v, \f, \r
    return c == 0x20 or (c >= 0x09 and c <= 0x0D)


def _is_punct(c: UInt8) -> Bool:
    # The printable ASCII bytes but quotes; `lex` tries letters, digits and
    # `_` first.
    if c <= 0x20 or c >= 0x7F:
        return False
    return c != UInt8(ord('"')) and c != UInt8(ord("'"))


def _hex_byte(c: UInt8) -> String:
    """`0x` and the two lowercase hex digits of `c`."""
    var digits = String("0123456789abcdef")
    var d = digits.as_bytes()
    var out = List[UInt8]()
    out.append(UInt8(ord("0")))
    out.append(UInt8(ord("x")))
    out.append(d[Int(c >> 4)])
    out.append(d[Int(c & 0x0F)])
    return String(unsafe_from_utf8=Span(out))


def _comment_text(text: String, start: Int, end: Int) -> String:
    """The text of a `//` comment from `start` (the first `/`) to `end`, the
    `//`, one space after it and a final `\\r` dropped."""
    var b = text.as_bytes()
    var s = start + 2
    var e = end
    if e > s and b[e - 1] == UInt8(ord("\r")):
        e -= 1
    if s < e and b[s] == UInt8(ord(" ")):
        s += 1
    return String(text[byte=s:e])


def lex(path: String, text: String) raises -> List[Token]:
    """The tokens of `text`, the `.proto` file at `path` (named in a
    refusal).

    Raises:
        An Error beginning `SCIP_PROTO_SYNTAX` for an unterminated string or
        block comment and for a byte no token starts with.
    """
    var b = text.as_bytes()
    var n = len(b)
    var out = List[Token]()
    var i = 0
    var line = 0
    var line_start = 0
    # The line of the last token, so a comment after code on its line is not
    # anyone's leading comment.
    var last_token_line = -1
    var doc = List[String]()
    var doc_last_line = -1
    # A UTF-8 byte order mark at the start is not text, as protoc has it.
    if n >= 3 and b[0] == 0xEF and b[1] == 0xBB and b[2] == 0xBF:
        i = 3
        line_start = 3
    while i < n:
        var c = b[i]
        if c == UInt8(ord("\n")):
            line += 1
            i += 1
            line_start = i
            continue
        if _is_space(c):
            i += 1
            continue
        if c == UInt8(ord("/")) and i + 1 < n and b[i + 1] == UInt8(ord("/")):
            var e = i
            while e < n and b[e] != UInt8(ord("\n")):
                e += 1
            if last_token_line == line:
                doc = List[String]()
            else:
                if len(doc) == 0 or doc_last_line != line - 1:
                    doc = List[String]()
                doc.append(_comment_text(text, i, e))
                doc_last_line = line
            i = e
            continue
        if c == UInt8(ord("/")) and i + 1 < n and b[i + 1] == UInt8(ord("*")):
            var open_line = line
            var open_col = i - line_start
            var j = i + 2
            var closed = False
            while j < n:
                if b[j] == UInt8(ord("*")) and j + 1 < n and b[j + 1] == UInt8(ord("/")):
                    closed = True
                    j += 2
                    break
                if b[j] == UInt8(ord("\n")):
                    line += 1
                    line_start = j + 1
                j += 1
            if not closed:
                raise syntax_error(path, open_line, open_col, "a /* comment is never closed")
            doc = List[String]()
            i = j
            continue
        var start = i - line_start
        var kind: Int
        var tok_text: String
        if _is_letter(c):
            var j = i + 1
            while j < n and (_is_letter(b[j]) or _is_digit(b[j])):
                j += 1
            kind = TOKEN_IDENT
            tok_text = String(text[byte=i:j])
            i = j
        elif _is_digit(c) or (c == UInt8(ord(".")) and i + 1 < n and _is_digit(b[i + 1])):
            var hex = c == UInt8(ord("0")) and i + 1 < n and (b[i + 1] == UInt8(ord("x")) or b[i + 1] == UInt8(ord("X")))
            var j = i + 1
            while j < n:
                var d = b[j]
                if _is_letter(d) or _is_digit(d) or d == UInt8(ord(".")):
                    j += 1
                elif (
                    (d == UInt8(ord("+")) or d == UInt8(ord("-")))
                    and not hex
                    and (b[j - 1] == UInt8(ord("e")) or b[j - 1] == UInt8(ord("E")))
                ):
                    j += 1
                else:
                    break
            kind = TOKEN_NUMBER
            tok_text = String(text[byte=i:j])
            i = j
        elif c == UInt8(ord('"')) or c == UInt8(ord("'")):
            var buf = List[UInt8]()
            var j = i + 1
            var closed = False
            while j < n and b[j] != UInt8(ord("\n")):
                var d = b[j]
                if d == c:
                    closed = True
                    j += 1
                    break
                if d == UInt8(ord("\\")) and j + 1 < n and b[j + 1] != UInt8(ord("\n")):
                    var e = b[j + 1]
                    if e == UInt8(ord("\\")) or e == UInt8(ord('"')) or e == UInt8(ord("'")):
                        buf.append(e)
                    else:
                        buf.append(d)
                        buf.append(e)
                    j += 2
                    continue
                buf.append(d)
                j += 1
            if not closed:
                raise syntax_error(path, line, start, "a string is not closed on its line")
            kind = TOKEN_STRING
            tok_text = String(unsafe_from_utf8=Span(buf))
            i = j
        elif _is_punct(c):
            kind = TOKEN_PUNCT
            tok_text = String(text[byte = i : i + 1])
            i += 1
        else:
            raise syntax_error(path, line, start, "byte " + _hex_byte(c) + " starts no token")
        var tok_doc = List[String]()
        if len(doc) > 0 and doc_last_line == line - 1:
            tok_doc = doc^
            doc = List[String]()
        else:
            doc = List[String]()
        out.append(Token(kind, tok_text^, line, start, line, i - line_start, tok_doc^))
        last_token_line = line
    return out^
