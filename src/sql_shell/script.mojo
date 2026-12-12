# =============================================================================
# sql_shell/script.mojo -- SQL text split into statements
# =============================================================================
#
# A script (the text of `-c`, of a `-f` file, or the lines typed so far) is
# split at each `;` that is not inside a `'...'` string, a `"..."` name, a
# `-- ...` comment (to the end of its line) or a `/* ... */` comment. A quote
# inside a string is written twice (`'it''s'`), which reads as the string
# ending and a new one starting, so it splits nowhere. A statement that holds
# only blanks and complete comments is dropped; text after the last `;` that
# ends inside a string, a quoted name or a `/* ... */` comment is not blank.
#
# Each statement keeps where it starts in the script, as `sql.sql_position`
# counts it (lines from 1; columns from 1, in characters). Its
# `parser_text()` is the statement with as many newlines and spaces before it
# as put its first character at that place, so the parser's ` at line <L>,
# column <C>` names the place in the script, not in the statement. The SQL
# parser reads `--` comments but not `/* ... */` ones, so `parser_text()` also
# writes each character of a block comment as one space, keeping its newlines:
# the statement reads as before and every place after the comment keeps its
# line and column.
"""SQL text split into its statements, each with the line and column it
starts at."""

from sql.sql_position import SqlPosition, position_of


@fieldwise_init
struct ScriptStatement(Copyable, Movable):
    """One statement of a script: its text without the `;` that ends it, and
    where that text starts in the script."""

    var text: String
    var start: SqlPosition

    def parser_text(self) -> String:
        """The text, placed at `start`: `start.line - 1` newlines and
        `start.column - 1` spaces, then the text with each `/* ... */`
        comment written as blanks (one space a character, its newlines
        kept)."""
        var out = String("")
        for _ in range(self.start.line - 1):
            out += "\n"
        for _ in range(self.start.column - 1):
            out += " "
        return out + _blank_block_comments(self.text)


struct SplitScript(Movable):
    """A script's complete statements (each ended by a `;`), and what follows
    the last `;`: `rest`, which is a statement still being written when it
    holds more than blanks and comments (`rest_is_blank` False)."""

    var statements: List[ScriptStatement]
    var rest: ScriptStatement
    var rest_is_blank: Bool

    def __init__(out self, var statements: List[ScriptStatement], var rest: ScriptStatement, rest_is_blank: Bool):
        self.statements = statements^
        self.rest = rest^
        self.rest_is_blank = rest_is_blank

    def all_statements(self) -> List[ScriptStatement]:
        """Every statement, the rest last when it is not blank: what `-c` and
        `-f` run."""
        var out = self.statements.copy()
        if not self.rest_is_blank:
            out.append(self.rest.copy())
        return out^


comptime _NORMAL = 0
comptime _SINGLE = 1
comptime _DOUBLE = 2
comptime _LINE_COMMENT = 3
comptime _BLOCK_COMMENT = 4


def _is_blank(b: UInt8) -> Bool:
    return b == UInt8(ord(" ")) or b == UInt8(ord("\t")) or b == UInt8(ord("\n")) or b == UInt8(ord("\r"))


def _blank_block_comments(text: String) -> String:
    """`text` with each `/* ... */` comment outside strings, quoted names and
    `--` comments written as one space a character, its newlines kept; an
    unclosed one is blanked to the end. A statement starts outside every
    string and comment, so its own text is scanned from the start."""
    var src = text.as_bytes()
    var n = len(src)
    var out = String("")
    var state = _NORMAL
    var copied = 0
    var i = 0
    while i < n:
        var b = src[i]
        var next = src[i + 1] if i + 1 < n else UInt8(0)
        if state == _SINGLE:
            if b == UInt8(ord("'")):
                state = _NORMAL
        elif state == _DOUBLE:
            if b == UInt8(ord('"')):
                state = _NORMAL
        elif state == _LINE_COMMENT:
            if b == UInt8(ord("\n")):
                state = _NORMAL
        elif state == _BLOCK_COMMENT:
            if b == UInt8(ord("*")) and next == UInt8(ord("/")):
                out += "  "
                state = _NORMAL
                i += 1
                copied = i + 1
            elif b == UInt8(ord("\n")):
                out += "\n"
            elif (b & 0xC0) != 0x80:
                # One space a character: a UTF-8 continuation byte adds none.
                out += " "
        elif b == UInt8(ord("-")) and next == UInt8(ord("-")):
            state = _LINE_COMMENT
            i += 1
        elif b == UInt8(ord("/")) and next == UInt8(ord("*")):
            out += String(text[byte=copied:i]) + "  "
            state = _BLOCK_COMMENT
            i += 1
        elif b == UInt8(ord("'")):
            state = _SINGLE
        elif b == UInt8(ord('"')):
            state = _DOUBLE
        i += 1
    if state != _BLOCK_COMMENT:
        out += String(text[byte=copied:n])
    return out^


def split_script(text: String) -> SplitScript:
    """`text` split into statements at each `;` outside strings, quoted names
    and comments."""
    var src = text.as_bytes()
    var n = len(src)
    var statements = List[ScriptStatement]()
    var state = _NORMAL
    var start = 0
    var content = False
    var i = 0
    while i < n:
        var b = src[i]
        var next = src[i + 1] if i + 1 < n else UInt8(0)
        if state == _SINGLE:
            if b == UInt8(ord("'")):
                state = _NORMAL
        elif state == _DOUBLE:
            if b == UInt8(ord('"')):
                state = _NORMAL
        elif state == _LINE_COMMENT:
            if b == UInt8(ord("\n")):
                state = _NORMAL
        elif state == _BLOCK_COMMENT:
            if b == UInt8(ord("*")) and next == UInt8(ord("/")):
                state = _NORMAL
                i += 1
        elif b == UInt8(ord("-")) and next == UInt8(ord("-")):
            state = _LINE_COMMENT
            i += 1
        elif b == UInt8(ord("/")) and next == UInt8(ord("*")):
            state = _BLOCK_COMMENT
            i += 1
        elif b == UInt8(ord(";")):
            if content:
                statements.append(
                    ScriptStatement(String(text[byte=start:i]), position_of(text, start))
                )
            start = i + 1
            content = False
        else:
            if b == UInt8(ord("'")):
                state = _SINGLE
            elif b == UInt8(ord('"')):
                state = _DOUBLE
            if not _is_blank(b):
                content = True
        i += 1
    var rest = ScriptStatement(String(text[byte=start:n]), position_of(text, start))
    # A rest that ends inside a string, a quoted name or a block comment is a
    # statement still being written, even when no word of it is outside the
    # comment yet (a `/*` on a line of its own).
    var open_quote_or_comment = state == _SINGLE or state == _DOUBLE or state == _BLOCK_COMMENT
    return SplitScript(statements^, rest^, not content and not open_quote_or_comment)
