# =============================================================================
# toml/scan.mojo — the byte scanner under the parser: positions, the UTF-8
# check, whitespace, comments, line ends and the four string forms.
# =============================================================================
#
# `_Scanner` owns a copy of the document's bytes and a position. Every refusal
# is made by `_Scanner.error`, which turns a byte offset into the line and the
# column (in characters) that `TomlError` reports. The scan for the line runs
# only on the error path, so a document that parses pays nothing for it.
#
# Strings (TOML 1.0.0, "String"):
#   * basic `"..."`: the escapes \b \t \n \f \r \" \\ \uXXXX \UXXXXXXXX, where
#     a \u or \U escape must name a Unicode scalar value; no line end;
#   * multi-line basic `"""..."""`: a line end right after the opening quotes
#     is dropped; a backslash that ends a line (spaces and tabs may follow it)
#     drops every space, tab and line end up to the next other character; up
#     to two quotes may stand right before the closing three;
#   * literal `'...'` and multi-line literal `'''...'''`: no escapes.
# Control characters other than tab are refused in every form (U+007F
# included); a multi-line form also takes line ends, and a CRLF in it is read
# as LF.
# =============================================================================

from toml.error import TomlError, TomlRefusal, _hex_digit

comptime _TAB = 0x09
comptime _LF = 0x0A
comptime _CR = 0x0D
comptime _SPACE = 0x20
comptime _QUOTE = 0x22
comptime _HASH = 0x23
comptime _APOSTROPHE = 0x27
comptime _BACKSLASH = 0x5C


struct _Scanner(Movable):
    """The document's bytes and the position of the next byte to read."""

    var b: List[UInt8]
    var pos: Int

    def __init__(out self, text: Span[UInt8, _]):
        self.b = List[UInt8](capacity=len(text))
        self.b.extend(text)
        self.pos = 0

    def at_end(self) -> Bool:
        return self.pos >= len(self.b)

    def peek(self) -> Int:
        """The byte at the position, or -1 at the end."""
        return self.peek_at(0)

    def peek_at(self, offset: Int) -> Int:
        """The byte `offset` bytes past the position, or -1 past the end."""
        var i = self.pos + offset
        if i >= len(self.b):
            return -1
        return Int(self.b[i])

    def error(
        self, refusal: TomlRefusal, at: Int, var message: String
    ) -> TomlError:
        """A refusal at byte offset `at`, with its line and column."""
        var line = 1
        var line_start = 0
        for i in range(at):
            if self.b[i] == _LF:
                line += 1
                line_start = i + 1
        var column = 1
        for i in range(line_start, at):
            # A UTF-8 continuation byte is not a character of its own.
            if (self.b[i] & 0xC0) != 0x80:
                column += 1
        return TomlError(refusal, line, column, message^)

    def text(self, start: Int, end: Int) -> String:
        """The document's bytes from `start` to `end`, as text."""
        return String(unsafe_from_utf8=Span(self.b)[start:end])


def _first_bad_utf8(b: List[UInt8]) -> Int:
    """The offset of the first byte that starts no well-formed UTF-8 sequence
    (RFC 3629), or -1 when every byte does."""
    var n = len(b)
    var i = 0
    while i < n:
        var c = Int(b[i])
        if c < 0x80:
            i += 1
            continue
        var need: Int
        var lo = 0x80
        var hi = 0xBF
        if c < 0xC2:
            return i  # a stray continuation byte, or an overlong C0/C1 lead
        elif c < 0xE0:
            need = 1
        elif c < 0xF0:
            need = 2
            if c == 0xE0:
                lo = 0xA0  # overlong below U+0800
            elif c == 0xED:
                hi = 0x9F  # the surrogates U+D800..U+DFFF
        elif c < 0xF5:
            need = 3
            if c == 0xF0:
                lo = 0x90  # overlong below U+10000
            elif c == 0xF4:
                hi = 0x8F  # above U+10FFFF
        else:
            return i
        if i + need >= n:
            return i
        var second = Int(b[i + 1])
        if second < lo or second > hi:
            return i
        for k in range(2, need + 1):
            if (Int(b[i + k]) & 0xC0) != 0x80:
                return i
        i += need + 1
    return -1


def _is_control(c: Int) -> Bool:
    """A control character TOML refuses in strings and comments: below space
    except tab, and DEL. Line ends are judged by the caller first."""
    return (c < _SPACE and c != _TAB) or c == 0x7F


def _skip_ws(mut s: _Scanner):
    """Past spaces and tabs."""
    while True:
        var c = s.peek()
        if c != _SPACE and c != _TAB:
            return
        s.pos += 1


def _skip_comment(mut s: _Scanner) raises TomlError:
    """From a `#` to the line end (not consumed), refusing a control
    character."""
    s.pos += 1
    while True:
        var c = s.peek()
        if c == -1 or c == _LF:
            return
        if c == _CR:
            if s.peek_at(1) == _LF:
                return
            raise _bare_cr(s)
        if _is_control(c):
            raise _control(s)
        s.pos += 1


def _take_line_end(mut s: _Scanner) raises TomlError -> Bool:
    """Consumes an LF or a CRLF and answers True; answers False at anything
    else. A CR with no LF after it is refused."""
    var c = s.peek()
    if c == _LF:
        s.pos += 1
        return True
    if c == _CR:
        if s.peek_at(1) == _LF:
            s.pos += 2
            return True
        raise _bare_cr(s)
    return False


def _expect_line_end(mut s: _Scanner) raises TomlError:
    """After a key/value pair or a table header: spaces, an optional comment,
    then a line end or the end of the document."""
    _skip_ws(s)
    if s.peek() == _HASH:
        _skip_comment(s)
    if s.at_end():
        return
    if not _take_line_end(s):
        raise s.error(
            TomlRefusal.SYNTAX,
            s.pos,
            "expected the end of the line after a key/value pair or a table header",
        )


def _skip_ws_lines_comments(mut s: _Scanner) raises TomlError:
    """Inside an array: past spaces, tabs, line ends and comments."""
    while True:
        _skip_ws(s)
        var c = s.peek()
        if c == _HASH:
            _skip_comment(s)
        elif not _take_line_end(s):
            return


def _bare_cr(s: _Scanner) -> TomlError:
    return s.error(
        TomlRefusal.CONTROL_CHARACTER,
        s.pos,
        "a carriage return (U+000D) not followed by a line feed",
    )


def _control(s: _Scanner) -> TomlError:
    var c = UInt8(s.peek())
    var code = List[UInt8]()
    code.append(_hex_digit(c >> 4))
    code.append(_hex_digit(c & 0x0F))
    return s.error(
        TomlRefusal.CONTROL_CHARACTER,
        s.pos,
        String(
            "the control character U+00",
            String(unsafe_from_utf8=Span(code)),
            " is not allowed here",
        ),
    )


# =============================================================================
# Strings.
# =============================================================================


def _parse_string(mut s: _Scanner) raises TomlError -> String:
    """The string that starts at the position (a `"` or a `'`), in any of the
    four forms; the position ends past its closing quotes."""
    var q = s.peek()
    var multi = s.peek_at(1) == q and s.peek_at(2) == q
    var out = List[UInt8]()
    if q == _QUOTE:
        if multi:
            _multi_line(s, out, True)
        else:
            _single_line(s, out, True)
    elif multi:
        _multi_line(s, out, False)
    else:
        _single_line(s, out, False)
    return String(unsafe_from_utf8=Span(out))


def _unterminated(s: _Scanner, start: Int) -> TomlError:
    return s.error(
        TomlRefusal.UNTERMINATED_STRING, start, "the string is not closed"
    )


def _single_line(mut s: _Scanner, mut out: List[UInt8], basic: Bool) raises TomlError:
    var start = s.pos
    var q = s.peek()
    s.pos += 1
    while True:
        var c = s.peek()
        if c == q:
            s.pos += 1
            return
        if c == -1 or c == _LF:
            raise _unterminated(s, start)
        if c == _CR:
            if s.peek_at(1) == _LF:
                raise _unterminated(s, start)
            raise _bare_cr(s)
        if basic and c == _BACKSLASH:
            _escape(s, out, start, False)
            continue
        if _is_control(c):
            raise _control(s)
        out.append(UInt8(c))
        s.pos += 1


def _multi_line(mut s: _Scanner, mut out: List[UInt8], basic: Bool) raises TomlError:
    var start = s.pos
    var q = s.peek()
    s.pos += 3
    _ = _take_line_end(s)  # a line end right after the quotes is dropped
    while True:
        var c = s.peek()
        if c == q:
            var run = 1
            while s.peek_at(run) == q:
                run += 1
            if run < 3:
                for _ in range(run):
                    out.append(UInt8(q))
                s.pos += run
                continue
            # Three quotes close the string; up to two more before them are
            # its last characters.
            var extra = min(run - 3, 2)
            for _ in range(extra):
                out.append(UInt8(q))
            s.pos += 3 + extra
            return
        if c == -1:
            raise _unterminated(s, start)
        if _take_line_end(s):
            out.append(_LF)
            continue
        if basic and c == _BACKSLASH:
            _escape(s, out, start, True)
            continue
        if _is_control(c):
            raise _control(s)
        out.append(UInt8(c))
        s.pos += 1


def _escape(
    mut s: _Scanner, mut out: List[UInt8], start: Int, multi: Bool
) raises TomlError:
    """The escape at the position (a backslash) of a basic string that began
    at `start`."""
    var at = s.pos
    var c = s.peek_at(1)
    if c == -1:
        raise _unterminated(s, start)
    if c == 0x62:  # b
        out.append(0x08)
    elif c == 0x74:  # t
        out.append(_TAB)
    elif c == 0x6E:  # n
        out.append(_LF)
    elif c == 0x66:  # f
        out.append(0x0C)
    elif c == 0x72:  # r
        out.append(_CR)
    elif c == _QUOTE or c == _BACKSLASH:
        out.append(UInt8(c))
    elif c == 0x75 or c == 0x55:  # u, U
        var digits = 4 if c == 0x75 else 8
        var code = 0
        for k in range(digits):
            var d = _hex_value(s.peek_at(2 + k))
            if d < 0:
                raise s.error(
                    TomlRefusal.BAD_ESCAPE,
                    at,
                    String(
                        "the escape \\",
                        chr(c),
                        " needs ",
                        digits,
                        " hex digits",
                    ),
                )
            code = code * 16 + d
        if (code >= 0xD800 and code <= 0xDFFF) or code > 0x10FFFF:
            raise s.error(
                TomlRefusal.BAD_ESCAPE,
                at,
                String(
                    "the escape \\",
                    chr(c),
                    s.text(at + 2, at + 2 + digits),
                    " is not a Unicode scalar value",
                ),
            )
        _append_utf8(out, code)
        s.pos += 2 + digits
        return
    elif multi and (c == _SPACE or c == _TAB or c == _LF or c == _CR):
        _line_ending_backslash(s, at)
        return
    else:
        var shown = String("\\") + (
            chr(c) if c > _SPACE and c < 0x7F else String()
        )
        raise s.error(
            TomlRefusal.BAD_ESCAPE,
            at,
            String("the escape ", shown, " is not defined by TOML 1.0.0"),
        )
    s.pos += 2


def _line_ending_backslash(mut s: _Scanner, at: Int) raises TomlError:
    """A backslash at `at`, then spaces or tabs, then a line end: drops every
    space, tab and line end up to the next other character."""
    s.pos = at + 1
    _skip_ws(s)
    if not _take_line_end(s):
        raise s.error(
            TomlRefusal.BAD_ESCAPE,
            at,
            "a backslash followed by whitespace must end its line",
        )
    while True:
        _skip_ws(s)
        if not _take_line_end(s):
            return


def _hex_value(c: Int) -> Int:
    if c >= 0x30 and c <= 0x39:
        return c - 0x30
    if c >= 0x41 and c <= 0x46:
        return c - 0x37
    if c >= 0x61 and c <= 0x66:
        return c - 0x57
    return -1


def _append_utf8(mut out: List[UInt8], code: Int):
    """The UTF-8 bytes of the scalar value `code`."""
    if code < 0x80:
        out.append(UInt8(code))
    elif code < 0x800:
        out.append(UInt8(0xC0 | (code >> 6)))
        out.append(UInt8(0x80 | (code & 0x3F)))
    elif code < 0x10000:
        out.append(UInt8(0xE0 | (code >> 12)))
        out.append(UInt8(0x80 | ((code >> 6) & 0x3F)))
        out.append(UInt8(0x80 | (code & 0x3F)))
    else:
        out.append(UInt8(0xF0 | (code >> 18)))
        out.append(UInt8(0x80 | ((code >> 12) & 0x3F)))
        out.append(UInt8(0x80 | ((code >> 6) & 0x3F)))
        out.append(UInt8(0x80 | (code & 0x3F)))
