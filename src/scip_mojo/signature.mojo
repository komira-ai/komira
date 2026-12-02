# =============================================================================
# signature -- the names a declaration header binds, read from its tokens.
# =============================================================================
#
# A header is read by brackets, not by grammar: a parameter list is the
# tokens between a `[` or `(` and its partner, its items are split at the
# commas of that one depth, and an item binds the last name it holds before
# its first `:` or `=` at its own depth (after `ref [origin]`, a convention
# such as `mut`, `out`, `var` or `deinit`, and a `*` or `**`). An item with
# no name there (`//`, `*`, `/`) or whose name is `_` binds nothing.
# =============================================================================

from .lexer import TOKEN_NAME, TOKEN_OP, Token


@fieldwise_init
struct Binding(Copyable, Movable):
    """A name a header binds: the index of its token in the line, and
    whether it is a compile-time parameter (in `[...]`)."""

    var token: Int
    var compile_time: Bool


def token_text(text: String, t: Token) -> String:
    """The bytes of token `t`."""
    return String(text[byte = t.start : t.end])


def is_op(text: String, t: Token, op: StaticString) -> Bool:
    """Whether `t` is the operator `op`."""
    return t.kind == TOKEN_OP and t.end - t.start == op.byte_length() and text[byte = t.start : t.end] == op


def is_word(text: String, t: Token, word: StaticString) -> Bool:
    """Whether `t` is the name `word`."""
    return t.kind == TOKEN_NAME and t.end - t.start == word.byte_length() and text[byte = t.start : t.end] == word


def is_open(text: String, t: Token) -> Bool:
    return is_op(text, t, "(") or is_op(text, t, "[") or is_op(text, t, "{")


def is_close(text: String, t: Token) -> Bool:
    return is_op(text, t, ")") or is_op(text, t, "]") or is_op(text, t, "}")


def matching_close(text: String, tokens: List[Token], open_at: Int) -> Int:
    """The index of the bracket that closes the one at `open_at`; the
    number of tokens when it never closes."""
    var depth = 0
    for i in range(open_at, len(tokens)):
        if is_open(text, tokens[i]):
            depth += 1
        elif is_close(text, tokens[i]):
            depth -= 1
            if depth == 0:
                return i
    return len(tokens)


def _item_binding(text: String, tokens: List[Token], start: Int, end: Int) -> Int:
    """The token index of the name the list item `[start, end)` binds, or
    -1 (see the module header)."""
    var name = -1
    var i = start
    while i < end:
        ref t = tokens[i]
        if is_op(text, t, ":") or is_op(text, t, "="):
            break
        if is_open(text, t):
            i = matching_close(text, tokens, i) + 1
            continue
        if t.kind == TOKEN_NAME:
            name = i
        i += 1
    if name >= 0 and is_word(text, tokens[name], "_"):
        return -1
    return name


def list_bindings(text: String, tokens: List[Token], open_at: Int, compile_time: Bool) -> List[Binding]:
    """The names the bracketed list opening at `open_at` binds, in order."""
    var out = List[Binding]()
    var close = matching_close(text, tokens, open_at)
    var start = open_at + 1
    var depth = 0
    for i in range(open_at + 1, close + 1):
        if i == close or (depth == 0 and is_op(text, tokens[i], ",")):
            if i > start:
                var at = _item_binding(text, tokens, start, i)
                if at >= 0:
                    out.append(Binding(at, compile_time))
            start = i + 1
            continue
        if is_open(text, tokens[i]):
            depth += 1
        elif is_close(text, tokens[i]):
            depth -= 1
    return out^


def target_names(text: String, tokens: List[Token], start: Int, end: Int) -> List[Int]:
    """The token indexes of the names in the target list `[start, end)`
    (`a`, `a, b`, `(a, b)`, `a: T`), or none when the list holds anything
    else at its own depth (a call, an attribute, a subscript)."""
    var out = List[Int]()
    var expect_name = True
    var i = start
    while i < end:
        ref t = tokens[i]
        if is_op(text, t, ":"):
            break
        if is_op(text, t, "(") or is_op(text, t, ")"):
            i += 1
            continue
        if expect_name:
            if t.kind != TOKEN_NAME:
                return List[Int]()
            if not is_word(text, t, "_"):
                out.append(i)
            expect_name = False
        else:
            if not is_op(text, t, ","):
                return List[Int]()
            expect_name = True
        i += 1
    return out^
