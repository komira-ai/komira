"""The Starlark lexer of the build-file indexer: the tokens of a BUCK, RULES
or `.bzl` file.

The layout is Python's: an `INDENT` token where a logical line is indented
deeper than the one before, a `DEDENT` for each level it leaves, and a
`NEWLINE` at the end of each logical line. A line break inside brackets, or
after a backslash that ends a line, continues the logical line. Blank lines
and comment lines give no token. At the end of the text the lexer closes the
last line and every open indentation level, then gives `EOF`.

What it accepts:
- a name: an ASCII letter or `_`, then letters, digits and `_` (keywords
  are names; the parser tells them apart);
- a number: a digit (or a `.` before a digit), then letters, digits, `_`
  and `.`, and a sign after the `e` of a decimal exponent; its spelling is
  not checked further;
- a string: `'...'`, `"..."`, `'''...'''` or `\"\"\"...\"\"\"`, with an `r`, `b`,
  `rb` or `br` prefix; the token holds its value, with the escapes
  `\\n`, `\\t`, `\\r`, `\\\\`, `\\'` and `\\"` decoded, a backslash before a line
  break (`\\n` or `\\r\\n`) dropped with the break, and any other escape
  kept as written. A raw string keeps every escape as written;
- an operator of Starlark (with `->`, which Buck2's dialect allows for a
  return type).

On anything else (another byte, a string not closed, a dedent to a level
that was never opened) the lexer gives an `ERROR` token whose text is the
message, and stops.
"""

from std.builtin.swap import swap

comptime TOK_NAME = 0
comptime TOK_NUMBER = 1
comptime TOK_STRING = 2
comptime TOK_OP = 3
comptime TOK_NEWLINE = 4
comptime TOK_INDENT = 5
comptime TOK_DEDENT = 6
comptime TOK_EOF = 7
comptime TOK_ERROR = 8

# The operators, longest first, each between spaces.
comptime _OPS3 = " //= <<= >>= "
comptime _OPS2 = " // << >> <= >= == != += -= *= /= %= &= |= ^= -> ** "
comptime _OPS1 = "+-*/%~&|^<>.,=;:()[]{}"
# The escapes a string decodes, and what each one decodes to.
comptime _ESC_FROM = "ntr\\'\""
comptime _ESC_TO = "\n\t\r\\'\""


@fieldwise_init
struct StarlarkToken(Copyable, Movable):
    """One token. `text` is a name, a number's spelling, a string's value,
    an operator, or the message of an `ERROR`; empty for the layout tokens.
    `line` is 1-based; `col` is the 0-based byte column; `offset` is the
    byte offset of its first byte in the text."""

    var kind: Int
    var text: String
    var line: Int
    var col: Int
    var offset: Int


def _is_name_start(c: UInt8) -> Bool:
    return (
        (c >= UInt8(ord("a")) and c <= UInt8(ord("z")))
        or (c >= UInt8(ord("A")) and c <= UInt8(ord("Z")))
        or c == UInt8(ord("_"))
    )


def _is_digit(c: UInt8) -> Bool:
    return c >= UInt8(ord("0")) and c <= UInt8(ord("9"))


def _is_name_byte(c: UInt8) -> Bool:
    return _is_name_start(c) or _is_digit(c)


def _is_blank(c: UInt8) -> Bool:
    """A space, a tab or a carriage return (a `\\r\\n` line ends at its
    `\\n`)."""
    return c == UInt8(ord(" ")) or c == UInt8(ord("\t")) or c == UInt8(ord("\r"))


def _line_break_at(b: Span[UInt8, _], i: Int) -> Int:
    """The length of the line break (`\n` or `\r\n`) at byte `i`, 0 when
    there is none."""
    if i < len(b) and b[i] == UInt8(ord("\n")):
        return 1
    if i + 1 < len(b) and b[i] == UInt8(ord("\r")) and b[i + 1] == UInt8(ord("\n")):
        return 2
    return 0


def is_starlark_name_start(c: UInt8) -> Bool:
    """Whether a name starts with the byte `c`."""
    return _is_name_start(c)


struct _Lexer:
    var i: Int
    var line: Int
    var line_start: Int
    var depth: Int
    var indents: List[Int]
    var out: List[StarlarkToken]

    def __init__(out self, text: String, start: Int):
        self.i = start
        self.line = 1
        var b = text.as_bytes()
        for k in range(start):
            if b[k] == UInt8(ord("\n")):
                self.line += 1
        self.line_start = start
        self.depth = 0
        self.indents = [0]
        self.out = List[StarlarkToken]()

    def emit(mut self, kind: Int, text: String, at: Int):
        """A token at byte `at` of the current line."""
        self.out.append(StarlarkToken(kind, text, self.line, at - self.line_start, at))

    def newline_at(mut self, i: Int):
        """Counts the line break at byte `i`."""
        self.line += 1
        self.line_start = i + 1

    def indentation(mut self, text: String) -> Bool:
        """At the start of a line outside brackets: skips a blank or
        comment line, or gives the layout tokens of the line's indentation.
        False at the end of the text or after an `ERROR`."""
        var b = text.as_bytes()
        var n = len(b)
        while True:
            var j = self.i
            while j < n and _is_blank(b[j]):
                j += 1
            if j >= n:
                self.i = j
                return False
            if b[j] == UInt8(ord("#")) or b[j] == UInt8(ord("\n")):
                var end = text.find("\n", j).or_else(-1)
                if end < 0:
                    self.i = n
                    return False
                self.newline_at(end)
                self.i = end + 1
                continue
            var width = j - self.i
            var top = self.indents[len(self.indents) - 1]
            if width > top:
                self.indents.append(width)
                self.emit(TOK_INDENT, String(""), j)
            while width < self.indents[len(self.indents) - 1]:
                _ = self.indents.pop()
                self.emit(TOK_DEDENT, String(""), j)
            if width != self.indents[len(self.indents) - 1]:
                self.emit(TOK_ERROR, String("the indentation matches no outer line"), j)
                return False
            self.i = j
            return True

    def string(mut self, text: String, start: Int, raw: Bool) -> Bool:
        """The string whose opening quote is at `self.i` (its prefix, if
        any, starts at `start`). False after an `ERROR`."""
        var b = text.as_bytes()
        var n = len(b)
        # The token's position, taken before a line break inside the string
        # moves the current line.
        var line = self.line
        var col = start - self.line_start
        var q = b[self.i]
        var triple = self.i + 2 < n and b[self.i + 1] == q and b[self.i + 2] == q
        var i = self.i + (3 if triple else 1)
        var value = String("")
        var seg = i
        while True:
            if i >= n:
                self.out.append(StarlarkToken(TOK_ERROR, String("the string is not closed"), line, col, start))
                return False
            var c = b[i]
            if c == q and (not triple or (i + 2 < n and b[i + 1] == q and b[i + 2] == q)):
                value += String(text[byte=seg:i])
                self.out.append(StarlarkToken(TOK_STRING, value, line, col, start))
                self.i = i + (3 if triple else 1)
                return True
            if c == UInt8(ord("\n")):
                if not triple:
                    self.out.append(StarlarkToken(TOK_ERROR, String("the string is not closed"), line, col, start))
                    return False
                self.newline_at(i)
            elif c == UInt8(ord("\\")) and i + 1 < n and not raw:
                value += String(text[byte=seg:i])
                var e = b[i + 1]
                var escapes = String(_ESC_FROM)
                var decoded = String(_ESC_TO)
                var k = escapes.find(chr(Int(e))).or_else(-1)
                if k >= 0:
                    value += String(decoded[byte=k : k + 1])
                elif e == UInt8(ord("\n")) or (e == UInt8(ord("\r")) and i + 2 < n and b[i + 2] == UInt8(ord("\n"))):
                    # A line continuation, `\r\n` as `\n`.
                    var nl = i + 1 if e == UInt8(ord("\n")) else i + 2
                    self.newline_at(nl)
                    i = nl + 1
                    seg = i
                    continue
                else:
                    # Kept as written: the backslash here, the byte after it
                    # with the next segment.
                    value += "\\"
                    i += 1
                    seg = i
                    continue
                i += 2
                seg = i
                continue
            elif c == UInt8(ord("\\")) and i + 1 < n:
                # A raw string keeps the escape; the quote or line break
                # after the backslash is still part of the string.
                if b[i + 1] == UInt8(ord("\n")):
                    self.newline_at(i + 1)
                i += 2
                continue
            i += 1

    def number(mut self, text: String):
        var b = text.as_bytes()
        var n = len(b)
        var j = self.i + 1
        var hex = b[self.i] == UInt8(ord("0")) and j < n and (b[j] == UInt8(ord("x")) or b[j] == UInt8(ord("X")))
        while j < n:
            var c = b[j]
            var sign = (c == UInt8(ord("+")) or c == UInt8(ord("-"))) and not hex
            if sign and (b[j - 1] == UInt8(ord("e")) or b[j - 1] == UInt8(ord("E"))):
                j += 1
            elif _is_name_byte(c) or c == UInt8(ord(".")):
                j += 1
            else:
                break
        self.emit(TOK_NUMBER, String(text[byte = self.i : j]), self.i)
        self.i = j

    def operator(mut self, text: String) -> Bool:
        """The operator at `self.i`, longest first. False after an
        `ERROR`."""
        var b = text.as_bytes()
        var n = len(b)
        if b[self.i] >= 128:
            self.emit(TOK_ERROR, String("unexpected non-ASCII character"), self.i)
            return False
        for width in range(3, 0, -1):
            var end = self.i + width
            # Every byte of the slice ASCII, so it cuts no character.
            var ascii = end <= n
            for k in range(self.i, min(end, n)):
                ascii = ascii and b[k] < 128
            if not ascii:
                continue
            var op = String(text[byte = self.i : end])
            var hit: Bool
            if width == 1:
                hit = String(_OPS1).find(op).or_else(-1) >= 0
            else:
                var ops = String(_OPS3) if width == 3 else String(_OPS2)
                hit = ops.find(" " + op + " ").or_else(-1) >= 0
            if hit:
                self.emit(TOK_OP, op, self.i)
                self.i = end
                if op == "(" or op == "[" or op == "{":
                    self.depth += 1
                elif (op == ")" or op == "]" or op == "}") and self.depth > 0:
                    self.depth -= 1
                return True
        self.emit(TOK_ERROR, "unexpected character `" + chr(Int(b[self.i])) + "`", self.i)
        return False

    def run(mut self, text: String):
        var b = text.as_bytes()
        var n = len(b)
        var at_line_start = True
        while True:
            if at_line_start and self.depth == 0:
                if not self.indentation(text):
                    if len(self.out) > 0 and self.out[len(self.out) - 1].kind == TOK_ERROR:
                        return
                    break
            at_line_start = False
            if self.i >= n:
                break
            var c = b[self.i]
            if _is_blank(c):
                self.i += 1
            elif c == UInt8(ord("#")):
                var end = text.find("\n", self.i).or_else(-1)
                self.i = end if end >= 0 else n
            elif c == UInt8(ord("\n")):
                if self.depth == 0:
                    self.emit(TOK_NEWLINE, String(""), self.i)
                    at_line_start = True
                self.newline_at(self.i)
                self.i += 1
            elif c == UInt8(ord("\\")) and _line_break_at(b, self.i + 1) > 0:
                var nl = self.i + _line_break_at(b, self.i + 1)
                self.newline_at(nl)
                self.i = nl + 1
            elif c == UInt8(ord("'")) or c == UInt8(ord('"')):
                if not self.string(text, self.i, False):
                    return
            elif _is_name_start(c):
                var j = self.i + 1
                while j < n and _is_name_byte(b[j]):
                    j += 1
                var word = String(text[byte = self.i : j])
                var quoted = j < n and (b[j] == UInt8(ord("'")) or b[j] == UInt8(ord('"')))
                if quoted and (word == "r" or word == "b" or word == "rb" or word == "br"):
                    var start = self.i
                    self.i = j
                    if not self.string(text, start, word != "b"):
                        return
                else:
                    self.emit(TOK_NAME, word, self.i)
                    self.i = j
            elif _is_digit(c) or (c == UInt8(ord(".")) and self.i + 1 < n and _is_digit(b[self.i + 1])):
                self.number(text)
            elif not self.operator(text):
                return
        # The end: close the last line and every indentation level.
        if len(self.out) > 0 and self.out[len(self.out) - 1].kind != TOK_NEWLINE:
            self.emit(TOK_NEWLINE, String(""), n)
        while len(self.indents) > 1:
            _ = self.indents.pop()
            self.emit(TOK_DEDENT, String(""), n)
        self.emit(TOK_EOF, String(""), n)


def starlark_tokens(text: String, start: Int) -> List[StarlarkToken]:
    """The tokens of `text` from byte `start`, which begins a line, to the
    end (see the module header). The last token is `EOF`, or `ERROR` when
    the lexer stopped."""
    var lx = _Lexer(text, start)
    lx.run(text)
    var out = List[StarlarkToken]()
    swap(out, lx.out)
    return out^
