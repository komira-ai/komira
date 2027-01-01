# =============================================================================
# blocks -- the block structure of a Markdown text: its lines, its front
#   matter, its fenced code blocks, its HTML comment blocks and its headings.
# =============================================================================
#
# A CommonMark reading of the parts the indexer uses, no more:
#
#   - A line ends at `\n`; a `\r` before it is not part of the line. A final
#     line with no newline is a line. A UTF-8 byte order mark at the start of
#     the text reads as three spaces, so the columns of the first line count
#     its bytes.
#   - Front matter is the lines between a first line `---` and the next line
#     `---` (spaces around either are allowed). Its `governs:` key is read, inline (`governs: [a, b]`), as a
#     scalar (`governs: a`) or as the `- <entry>` lines under it. A first line
#     `---` that nothing closes opens no front matter.
#   - A fenced code block opens with a run of three or more backticks or
#     tildes (at any indent: a fence in a list item is indented) and closes
#     with a run of the same character, at least as long, with only spaces
#     after it. A backtick fence's info string holds no backtick. A block left
#     open runs to the end of the text.
#   - An HTML comment block opens with a line that starts `<!--` (after
#     spaces) and runs to the first line holding `-->`.
#   - A heading is an ATX heading: up to three spaces, one to six `#`, then a
#     space, a tab or the end of the line. A closing run of `#` preceded by a
#     space is not its text.
#     Setext headings (a line underlined with `===` or `---`) are not read.
#   - A heading's anchor is GitHub's: the text with code span backticks and
#     link targets removed, lower-cased, keeping letters, digits, `_`, `-`
#     and spaces, spaces turned to `-`; a repeat of an anchor in one text
#     takes `-1`, `-2`, ... This is the slug of the repository's Markdown link
#     check. The headings differ from that check's where CommonMark reads no
#     heading and the check does: in front matter, in an HTML comment block,
#     and after a tab (an indented code line); and a line that is only `#`
#     runs is an empty heading here (its anchor is empty, or `-1`, ...).
# =============================================================================

comptime _NL: UInt8 = 0x0A
comptime _CR: UInt8 = 0x0D
comptime _SP: UInt8 = 0x20
comptime _TAB: UInt8 = 0x09
comptime _HASH: UInt8 = 0x23
comptime _BACKTICK: UInt8 = 0x60
comptime _TILDE: UInt8 = 0x7E


def is_space(c: UInt8) -> Bool:
    """A space or a tab."""
    return c == _SP or c == _TAB


def strip(s: String) -> String:
    """`s` without leading and trailing spaces and tabs."""
    var b = s.as_bytes()
    var i = 0
    var j = len(b)
    while i < j and is_space(b[i]):
        i += 1
    while j > i and is_space(b[j - 1]):
        j -= 1
    return String(s[byte=i:j])


def indent_of(line: String) -> Int:
    """The number of spaces and tabs a line starts with."""
    var b = line.as_bytes()
    var i = 0
    while i < len(b) and is_space(b[i]):
        i += 1
    return i


def split_lines(text: String) -> List[String]:
    """The lines of `text`, without their `\\n` (and a `\\r` before it); a
    byte order mark at the start reads as three spaces."""
    var out = List[String]()
    var b = text.as_bytes()
    var start = 0
    var bom = len(b) >= 3 and b[0] == 0xEF and b[1] == 0xBB and b[2] == 0xBF
    for i in range(len(b) + 1):
        if i < len(b) and b[i] != _NL:
            continue
        if i == len(b) and start == len(b):
            break
        var end = i
        if end > start and b[end - 1] == _CR:
            end -= 1
        if bom and start == 0:
            out.append("   " + String(text[byte=3:end]))
        else:
            out.append(String(text[byte=start:end]))
        start = i + 1
    return out^


# ---- front matter -----------------------------------------------------------


def _unquote(s: String) -> String:
    var b = s.as_bytes()
    if len(b) >= 2 and b[0] == b[len(b) - 1] and (b[0] == UInt8(ord('"')) or b[0] == UInt8(ord("'"))):
        return String(s[byte = 1 : len(b) - 1])
    return s


def front_matter_end(lines: List[String]) -> Int:
    """The index of the line that closes the front matter, or -1 when the
    text has none (its first line is not `---`, or nothing closes it)."""
    if len(lines) == 0 or strip(lines[0]) != "---":
        return -1
    for i in range(1, len(lines)):
        if strip(lines[i]) == "---":
            return i
    return -1


def front_matter_governs(lines: List[String], end: Int) -> List[String]:
    """The `governs:` entries of the front matter that line `end` closes, in
    order, unquoted; none when `end` is -1."""
    var out = List[String]()
    var in_list = False
    for i in range(1, end):
        ref line = lines[i]
        var s = strip(line)
        if in_list and s.startswith("-"):
            var v = _unquote(strip(String(s[byte = 1 : s.byte_length()])))
            if v.byte_length() > 0:
                out.append(v)
            continue
        if in_list and s.byte_length() == 0:
            continue
        in_list = False
        if not line.startswith("governs:"):
            continue
        var rest = strip(String(line[byte = 8 : line.byte_length()]))
        if rest.byte_length() == 0:
            in_list = True
        elif rest.startswith("[") and rest.endswith("]"):
            var parts = String(rest[byte = 1 : rest.byte_length() - 1]).split(",")
            for p in range(len(parts)):
                var v = _unquote(strip(String(parts[p])))
                if v.byte_length() > 0:
                    out.append(v)
        else:
            out.append(_unquote(rest))
    return out^


# ---- fenced code blocks -----------------------------------------------------


@fieldwise_init
struct Fence(Copyable, Movable):
    """One fenced code block. Lines are 0-based indexes into the text's
    lines.

    Fields:
        open_line: The opening fence's line.
        close_line: The closing fence's line, or -1 when the text ends first.
        indent: The spaces and tabs before the opening fence.
        char: The fence character, a backtick or a tilde.
        length: The length of the opening run.
        info: The info string, without surrounding spaces.
    """

    var open_line: Int
    var close_line: Int
    var indent: Int
    var char: UInt8
    var length: Int
    var info: String


def _run(b: Span[UInt8, _], start: Int) -> Int:
    """The length of the run of `b[start]` from `start`."""
    var k = start
    while k < len(b) and b[k] == b[start]:
        k += 1
    return k - start


def _opening(line: String, mut fence: Fence) -> Bool:
    var b = line.as_bytes()
    var i = indent_of(line)
    if i >= len(b) or (b[i] != _BACKTICK and b[i] != _TILDE):
        return False
    var run = _run(b, i)
    if run < 3:
        return False
    var info = strip(String(line[byte = i + run : len(b)]))
    if b[i] == _BACKTICK and info.find("`").or_else(-1) >= 0:
        return False
    fence.indent = i
    fence.char = b[i]
    fence.length = run
    fence.info = info^
    return True


def _closes(line: String, fence: Fence) -> Bool:
    var b = line.as_bytes()
    var i = indent_of(line)
    if i >= len(b) or b[i] != fence.char:
        return False
    var run = _run(b, i)
    if run < fence.length:
        return False
    return indent_of(String(line[byte = i + run : len(b)])) == len(b) - i - run


comptime LINE_TEXT: Int = 0
"""A line of Markdown text."""
comptime LINE_CODE: Int = 1
"""A fence line or a line inside a fenced code block."""
comptime LINE_RAW: Int = 2
"""A line read as no Markdown: front matter, or an HTML comment block."""


def block_lines(lines: List[String], first: Int, mut fences: List[Fence]) -> List[Int]:
    """What each line is (`LINE_*`), in one pass from line `first` (the lines
    before it are `LINE_RAW`), appending each fenced code block to `fences`
    in order. A fence inside an HTML comment block opens no code block, and
    `<!--` inside a fenced block opens no comment."""
    var kinds = List[Int](length=len(lines), fill=LINE_RAW)
    var i = first
    while i < len(lines):
        var f = Fence(i, -1, 0, 0, 0, String(""))
        if _opening(lines[i], f):
            kinds[i] = LINE_CODE
            var j = i + 1
            while j < len(lines) and not _closes(lines[j], f):
                kinds[j] = LINE_CODE
                j += 1
            if j < len(lines):
                kinds[j] = LINE_CODE
                f.close_line = j
            fences.append(f^)
            i = j + 1
        elif strip(lines[i]).startswith("<!--"):
            var j = i
            var from_ = lines[i].find("<!--").or_else(-1) + 4
            while j < len(lines) and lines[j].find("-->", from_ if j == i else 0).or_else(-1) < 0:
                j += 1
            i = j + 1
        else:
            kinds[i] = LINE_TEXT
            i += 1
    return kinds^


# ---- headings ---------------------------------------------------------------


def heading_level(line: String, mut start: Int, mut end: Int) -> Int:
    """The level (1 to 6) of the ATX heading `line` is, with its text's byte
    range `[start, end)`; 0 when it is no heading."""
    var b = line.as_bytes()
    var n = len(b)
    var i = 0
    while i < 3 and i < n and b[i] == _SP:
        i += 1
    var h = i
    while h < n and b[h] == _HASH:
        h += 1
    var level = h - i
    if level < 1 or level > 6 or (h < n and not is_space(b[h])):
        return 0
    var s = h
    while s < n and is_space(b[s]):
        s += 1
    var e = n
    while e > s and is_space(b[e - 1]):
        e -= 1
    # A closing run of `#`: the whole text, or one a space comes before.
    var c = e
    while c > s and b[c - 1] == _HASH:
        c -= 1
    if c == s or is_space(b[c - 1]):
        e = c
        while e > s and is_space(b[e - 1]):
            e -= 1
    start = s
    end = e
    return level


def _keep_code_point(cp: Int) -> Bool:
    """Python's `[\\w\\- ]` for a code point: ASCII exactly; above ASCII,
    letters are kept and the punctuation and symbol blocks dropped."""
    if cp < 128:
        return (
            (cp >= 48 and cp <= 57)
            or (cp >= 97 and cp <= 122)
            or (cp >= 65 and cp <= 90)
            or cp == 95
            or cp == 45
            or cp == 32
        )
    if cp < 0xC0 or cp == 0xD7 or cp == 0xF7:
        return False
    if (cp >= 0x2000 and cp < 0x2C00) or (cp >= 0x3000 and cp < 0x3040):
        return False
    if (cp >= 0xFE00 and cp < 0xFE70) or (cp >= 0xFF00 and cp < 0xFF10):
        return False
    return cp < 0x1F000


def _drop_code_backticks(text: String) -> String:
    """`text` with the backticks of each closed code span removed."""
    var b = text.as_bytes()
    var out = String()
    var start = 0
    var i = 0
    while i < len(b):
        if b[i] != _BACKTICK:
            i += 1
            continue
        var j = i + 1
        while j < len(b) and b[j] != _BACKTICK:
            j += 1
        if j == len(b):
            break
        out += String(text[byte=start:i]) + String(text[byte = i + 1 : j])
        i = j + 1
        start = i
    return out + String(text[byte = start : len(b)])


def _drop_link_targets(text: String) -> String:
    """`text` with each `[label](target)` written as its label."""
    var b = text.as_bytes()
    var out = String()
    var start = 0
    var i = 0
    while i < len(b):
        if b[i] != UInt8(ord("[")):
            i += 1
            continue
        var j = i + 1
        while j < len(b) and b[j] != UInt8(ord("]")):
            j += 1
        if j + 1 >= len(b) or b[j + 1] != UInt8(ord("(")):
            i += 1
            continue
        var k = j + 2
        while k < len(b) and b[k] != UInt8(ord(")")):
            k += 1
        if k == len(b):
            i += 1
            continue
        out += String(text[byte=start:i]) + String(text[byte = i + 1 : j])
        i = k + 1
        start = i
    return out + String(text[byte = start : len(b)])


def slug(text: String) -> String:
    """GitHub's anchor for a heading's text (before a repeat's suffix)."""
    var plain = _drop_link_targets(_drop_code_backticks(text))
    var b = plain.as_bytes()
    var out = String()
    var i = 0
    while i < len(b):
        var c = Int(b[i])
        var width = 1
        var cp = c
        if c >= 0xF0:
            width = 4
            cp = c & 0x07
        elif c >= 0xE0:
            width = 3
            cp = c & 0x0F
        elif c >= 0xC0:
            width = 2
            cp = c & 0x1F
        var end = min(i + width, len(b))
        for k in range(i + 1, end):
            cp = (cp << 6) | (Int(b[k]) & 0x3F)
        if _keep_code_point(cp):
            if cp >= 65 and cp <= 90:
                out += chr(cp + 32)
            elif cp == 32:
                out += "-"
            else:
                out += String(plain[byte=i:end])
        i = end
    return out^
