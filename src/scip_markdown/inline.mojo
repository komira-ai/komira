# =============================================================================
# inline -- the code spans and link targets of one Markdown line.
# =============================================================================
#
# A CommonMark reading of one line at a time (a code span or a link that a
# line break splits is not read):
#
#   - A code span opens with a run of backticks and closes with the next run
#     of exactly as many. Its text is what lies between, less one space at
#     each end when both ends are spaces and the text is not all spaces. A run
#     nothing closes is plain text.
#   - A backslash before an ASCII punctuation byte escapes it: an escaped
#     backtick or bracket opens nothing.
#   - An inline link or image is `[text](target)` or `![text](target)`, the
#     target bare (balanced parentheses allowed) or in `<...>`, with an
#     optional title in quotes or parentheses after a space. Its text is read
#     on: a code span or an image in it counts. Its target is not: a backtick
#     in a URL opens no code span.
#   - An autolink is `<scheme:...>`, the scheme a letter and then one to 31
#     letters, digits, `+`, `.` or `-`; its target is what the brackets hold.
#   - An inline HTML comment, `<!--` to `-->` (or to the end of the line),
#     holds nothing.
#   - A reference definition is a line `[label]: target` (up to three spaces
#     before it), the target bare or in `<...>`; its target is a link target,
#     and nothing else on the line is read.
# =============================================================================

from .blocks import is_space

comptime _BACKTICK: UInt8 = 0x60
comptime _BACKSLASH: UInt8 = 0x5C
comptime _LBRACKET: UInt8 = 0x5B
comptime _RBRACKET: UInt8 = 0x5D
comptime _LPAREN: UInt8 = 0x28
comptime _RPAREN: UInt8 = 0x29
comptime _LT: UInt8 = 0x3C
comptime _GT: UInt8 = 0x3E


@fieldwise_init
struct Piece(Copyable, Movable):
    """A byte range `[start, end)` of a line."""

    var start: Int
    var end: Int


def _is_punct(c: UInt8) -> Bool:
    """An ASCII punctuation byte, the ones a backslash escapes."""
    return (c >= 0x21 and c <= 0x2F) or (c >= 0x3A and c <= 0x40) or (c >= 0x5B and c <= 0x60) or (c >= 0x7B and c <= 0x7E)


def _ticks(b: Span[UInt8, _], i: Int) -> Int:
    """The length of the run of backticks at `i`."""
    var k = i
    while k < len(b) and b[k] == _BACKTICK:
        k += 1
    return k - i


def _span_close(b: Span[UInt8, _], i: Int) -> Int:
    """With a run of backticks at `i`: where the next run of exactly as many
    starts, or -1."""
    var n = _ticks(b, i)
    var j = i + n
    while j < len(b):
        if b[j] != _BACKTICK:
            j += 1
            continue
        var m = _ticks(b, j)
        if m == n:
            return j
        j += m
    return -1


def _skip_spaces(b: Span[UInt8, _], var i: Int) -> Int:
    while i < len(b) and is_space(b[i]):
        i += 1
    return i


def _link_at(b: Span[UInt8, _], p: Int, mut text_end: Int, mut target: Piece) -> Int:
    """With `[` at `p`: the end of the inline link it opens, with the index of
    its text's `]` and its target's range; -1 when it opens none."""
    var n = len(b)
    var i = p + 1
    var depth = 0
    while i < n:
        var c = b[i]
        if c == _BACKSLASH and i + 1 < n:
            i += 2
            continue
        if c == _BACKTICK:
            var close = _span_close(b, i)
            i = (close if close >= 0 else i) + _ticks(b, i)
            continue
        if c == _LBRACKET:
            depth += 1
        elif c == _RBRACKET:
            if depth == 0:
                break
            depth -= 1
        i += 1
    if i + 1 >= n or b[i + 1] != _LPAREN:
        return -1
    var cb = i
    i = _skip_spaces(b, cb + 2)
    var start = i
    var end: Int
    if i < n and b[i] == _LT:
        var j = i + 1
        while j < n and b[j] != _GT:
            j += 1
        if j == n:
            return -1
        start = i + 1
        end = j
        i = j + 1
    else:
        var parens = 0
        while i < n and not is_space(b[i]):
            if b[i] == _BACKSLASH and i + 1 < n:
                i += 2
                continue
            if b[i] == _LPAREN:
                parens += 1
            elif b[i] == _RPAREN:
                if parens == 0:
                    break
                parens -= 1
            i += 1
        end = i
    var j = _skip_spaces(b, i)
    if j > i and j < n and (b[j] == UInt8(ord('"')) or b[j] == UInt8(ord("'")) or b[j] == _LPAREN):
        var closer = _RPAREN if b[j] == _LPAREN else b[j]
        var k = j + 1
        while k < n and b[k] != closer:
            k += 2 if b[k] == _BACKSLASH else 1
        if k >= n:
            return -1
        j = k + 1
    j = _skip_spaces(b, j)
    if j >= n or b[j] != _RPAREN:
        return -1
    text_end = cb
    target = Piece(start, end)
    return j + 1


def _autolink_end(b: Span[UInt8, _], p: Int) -> Int:
    """With `<` at `p`: the index after the `>` of the autolink it opens, or
    -1."""
    var n = len(b)
    var i = p + 1
    var scheme = 0
    while i < n and (
        (b[i] >= UInt8(ord("a")) and b[i] <= UInt8(ord("z")))
        or (b[i] >= UInt8(ord("A")) and b[i] <= UInt8(ord("Z")))
        or (scheme > 0 and ((b[i] >= UInt8(ord("0")) and b[i] <= UInt8(ord("9"))) or b[i] == UInt8(ord("+")) or b[i] == UInt8(ord(".")) or b[i] == UInt8(ord("-"))))
    ):
        scheme += 1
        i += 1
    if scheme < 2 or scheme > 32 or i >= n or b[i] != UInt8(ord(":")):
        return -1
    while i < n and b[i] != _GT and b[i] != _LT and not is_space(b[i]):
        i += 1
    if i == n or b[i] != _GT:
        return -1
    return i + 1


def reference_definition(line: String, mut target: Piece) -> Bool:
    """Whether `line` is a reference definition `[label]: target`, with its
    target's range."""
    var b = line.as_bytes()
    var n = len(b)
    var i = 0
    while i < 3 and i < n and b[i] == UInt8(ord(" ")):
        i += 1
    if i >= n or b[i] != _LBRACKET:
        return False
    var j = i + 1
    while j < n and b[j] != _RBRACKET:
        j += 1
    if j == i + 1 or j + 1 >= n or b[j + 1] != UInt8(ord(":")):
        return False
    var s = _skip_spaces(b, j + 2)
    if s < n and b[s] == _LT:
        var close = s + 1
        while close < n and b[close] != _GT:
            close += 1
        if close == n:
            return False
        target = Piece(s + 1, close)
        return True
    var e = s
    while e < n and not is_space(b[e]):
        e += 1
    if e == s:
        return False
    target = Piece(s, e)
    return True


def scan_inline(line: String, mut spans: List[Piece], mut links: List[Piece]):
    """Appends the text range of every code span of `line` to `spans` and the
    target range of every inline link, image and autolink to `links`, each in
    the order it starts."""
    var b = line.as_bytes()
    var n = len(b)
    # A link's `](target)`: when the scan reaches the `]` it goes on after it.
    var skip_at = List[Int]()
    var skip_to = List[Int]()
    var i = 0
    while i < n:
        var jumped = False
        for k in range(len(skip_at)):
            if skip_at[k] == i:
                i = skip_to[k]
                jumped = True
        if jumped:
            continue
        var c = b[i]
        if c == _BACKSLASH:
            i += 2 if i + 1 < n and _is_punct(b[i + 1]) else 1
        elif c == _BACKTICK:
            var run = _ticks(b, i)
            var close = _span_close(b, i)
            if close < 0:
                i += run
                continue
            var s = i + run
            var e = close
            var all_spaces = True
            for k in range(s, e):
                if b[k] != UInt8(ord(" ")):
                    all_spaces = False
            if not all_spaces and b[s] == UInt8(ord(" ")) and b[e - 1] == UInt8(ord(" ")):
                s += 1
                e -= 1
            spans.append(Piece(s, e))
            i = close + run
        elif c == _LT and line.find("<!--", i).or_else(-1) == i:
            var end = line.find("-->", i + 4).or_else(-1)
            i = n if end < 0 else end + 3
        elif c == _LT:
            var end = _autolink_end(b, i)
            if end >= 0:
                links.append(Piece(i + 1, end - 1))
                i = end
            else:
                i += 1
        elif c == _LBRACKET:
            var text_end = 0
            var target = Piece(0, 0)
            var end = _link_at(b, i, text_end, target)
            if end >= 0:
                links.append(target^)
                skip_at.append(text_end)
                skip_to.append(end)
            i += 1
        else:
            i += 1
