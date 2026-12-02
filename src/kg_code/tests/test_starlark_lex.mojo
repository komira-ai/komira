# The Starlark lexer: each kind of token, the layout tokens (indent, dedent,
# the end of a logical line), the positions it gives, and each text it
# stops at with an error. A token list is compared whole, as text.
from std.testing import assert_equal

from kg_code.starlark_lex import StarlarkToken, TOK_ERROR, TOK_STRING, starlark_tokens


def _show(text: String, start: Int = 0) -> String:
    """The tokens of `text` as one line: each kind, then `:` and its text
    when it has one."""
    var names: List[String] = ["NAME", "NUM", "STR", "OP", "NL", "IND", "DED", "EOF", "ERR"]
    var toks = starlark_tokens(text, start)
    var out = String("")
    for i in range(len(toks)):
        if i > 0:
            out += " "
        out += names[toks[i].kind]
        if toks[i].text.byte_length() > 0:
            out += ":" + toks[i].text
    return out^


def _last(text: String) -> StarlarkToken:
    var toks = starlark_tokens(text, 0)
    return toks[len(toks) - 1].copy()


def test_names_numbers_and_operators_of_each_width() raises:
    assert_equal(_show("a_1 = b //= 2"), "NAME:a_1 OP:= NAME:b OP://= NUM:2 NL EOF")
    assert_equal(_show("x<<=y>>=z"), "NAME:x OP:<<= NAME:y OP:>>= NAME:z NL EOF")
    assert_equal(
        _show("a//b<<c>>d<=e>=f==g!=h->i**j"),
        "NAME:a OP:// NAME:b OP:<< NAME:c OP:>> NAME:d OP:<= NAME:e OP:>= NAME:f OP:== NAME:g OP:!= NAME:h OP:-> NAME:i"
        " OP:** NAME:j NL EOF",
    )
    assert_equal(_show("a+=1;b-=2"), "NAME:a OP:+= NUM:1 OP:; NAME:b OP:-= NUM:2 NL EOF")
    assert_equal(_show("~a.b%c&d|e^f"), "OP:~ NAME:a OP:. NAME:b OP:% NAME:c OP:& NAME:d OP:| NAME:e OP:^ NAME:f NL EOF")
    # An operator that ends the text is not read past the end.
    assert_equal(_show("a+"), "NAME:a OP:+ NL EOF")


def test_numbers() raises:
    assert_equal(_show("12 0x1F 1.5 .5 1e-5 2E+3"), "NUM:12 NUM:0x1F NUM:1.5 NUM:.5 NUM:1e-5 NUM:2E+3 NL EOF")
    # A hex number has no exponent: its `e` is a digit, and the sign after it
    # is an operator; so is the minus after a decimal digit.
    assert_equal(_show("0x1e+1 3-1"), "NUM:0x1e OP:+ NUM:1 NUM:3 OP:- NUM:1 NL EOF")
    assert_equal(_show("0X1e-1"), "NUM:0X1e OP:- NUM:1 NL EOF")


def test_strings_of_each_quote_and_prefix() raises:
    assert_equal(_show("'a' \"b\""), "STR:a STR:b NL EOF")
    assert_equal(_show("'''it's''' \"\"\"a\"b\"\"\""), "STR:it's STR:a\"b NL EOF")
    assert_equal(_show("r'a' b'b' rb'c' br'd'"), "STR:a STR:b STR:c STR:d NL EOF")
    # An empty string, which is no start of a triple-quoted one.
    assert_equal(_show("x = '' + \"\""), "NAME:x OP:= STR OP:+ STR NL EOF")
    # A name before a quote that is no prefix is a name.
    assert_equal(_show("x'a'"), "NAME:x STR:a NL EOF")
    # Not UTF-8 in name position, but bytes in a string are kept.
    assert_equal(_show("'é'"), "STR:é NL EOF")


def test_escapes() raises:
    var toks = starlark_tokens("'\\n\\t\\r\\\\\\'\\\"'", 0)
    assert_equal(toks[0].text, "\n\t\r\\'\"")
    # Another escape is kept as written, also one before a non-ASCII byte.
    assert_equal(starlark_tokens("'a\\db\\é'", 0)[0].text, "a\\db\\é")
    # A backslash before a line break drops both, and counts the line.
    toks = starlark_tokens("'a\\\nb' c", 0)
    assert_equal(toks[0].text, "ab")
    assert_equal(toks[1].line, 2)
    # A raw string keeps every escape, also of its own quote, and a
    # backslash line break in it still counts the line.
    assert_equal(starlark_tokens("r'a\\nb\\'c'", 0)[0].text, "a\\nb\\'c")
    toks = starlark_tokens("r'''a\\\nb''' c", 0)
    assert_equal(toks[0].text, "a\\\nb")
    assert_equal(toks[1].line, 2)


def test_a_string_over_lines_is_at_its_first_line() raises:
    var toks = starlark_tokens("x = '''a\nb\n''' + y\nz\n", 0)
    assert_equal(toks[2].kind, TOK_STRING)
    assert_equal(toks[2].text, "a\nb\n")
    assert_equal(toks[2].line, 1)
    assert_equal(toks[2].col, 4)
    assert_equal(toks[2].offset, 4)
    # The `+` after it is on line 3, at its column there.
    assert_equal(toks[3].line, 3)
    assert_equal(toks[3].col, 4)
    assert_equal(toks[6].text, "z")
    assert_equal(toks[6].line, 4)
    assert_equal(toks[6].col, 0)
    assert_equal(toks[6].offset, 19)


def test_layout_of_blocks() raises:
    var src = String(
        "def f():\n"
        "    if a:\n"
        "\n"
        "        # a comment line\n"
        "        b\n"
        "    c\n"
        "d\n"
    )
    assert_equal(
        _show(src),
        "NAME:def NAME:f OP:( OP:) OP:: NL IND NAME:if NAME:a OP:: NL IND NAME:b NL DED NAME:c NL DED NAME:d NL EOF",
    )
    # At the end of the text every open level is closed, after the last
    # line's end, which a text with no final line break still gets.
    assert_equal(_show("if a:\n  if b:\n    c"), "NAME:if NAME:a OP:: NL IND NAME:if NAME:b OP:: NL IND NAME:c NL DED DED EOF")


def test_line_breaks_inside_brackets_and_after_a_backslash() raises:
    assert_equal(_show("f(a,\n  b)[\n0]{\n}\n"), "NAME:f OP:( NAME:a OP:, NAME:b OP:) OP:[ NUM:0 OP:] OP:{ OP:} NL EOF")
    assert_equal(_show("a = 1 + \\\n    2\nb\n"), "NAME:a OP:= NUM:1 OP:+ NUM:2 NL NAME:b NL EOF")
    # A closing bracket with none open is an operator; the parser refuses it.
    assert_equal(_show(")\na\n"), "OP:) NL NAME:a NL EOF")


def test_a_backslash_before_a_crlf_line_break_continues_the_line() raises:
    var toks = starlark_tokens("a = 1 + \\\r\n    2\r\nb\r\n", 0)
    assert_equal(_show("a = 1 + \\\r\n    2\r\nb\r\n"), "NAME:a OP:= NUM:1 OP:+ NUM:2 NL NAME:b NL EOF")
    assert_equal(toks[4].line, 2)
    # In a string, the backslash and the `\r\n` are dropped.
    toks = starlark_tokens("'a\\\r\nb' c", 0)
    assert_equal(toks[0].text, "ab")
    assert_equal(toks[1].line, 2)


def test_comments_blank_lines_and_carriage_returns() raises:
    assert_equal(_show("a  # trailing\r\n\r\n# alone\r\nb\r\n"), "NAME:a NL NAME:b NL EOF")
    # A comment that ends the text, and a text of blank space only.
    assert_equal(_show("a\n# last"), "NAME:a NL EOF")
    assert_equal(_show("a # last"), "NAME:a NL EOF")
    assert_equal(_show("  \n\t\n"), "EOF")
    assert_equal(_show(""), "EOF")


def test_from_an_offset_counts_the_lines_before_it() raises:
    var toks = starlark_tokens("a\nb\n  c\n", 4)
    assert_equal(_show("a\nb\n  c\n", 4), "IND NAME:c NL DED EOF")
    assert_equal(toks[1].line, 3)
    assert_equal(toks[1].col, 2)
    assert_equal(toks[1].offset, 6)


def test_each_error_stops_the_tokens() raises:
    var t = _last("a = $")
    assert_equal(t.kind, TOK_ERROR)
    assert_equal(t.text, "unexpected character `$`")
    assert_equal(t.line, 1)
    assert_equal(t.col, 4)
    assert_equal(_show("a = $ b"), "NAME:a OP:= ERR:unexpected character `$`")
    assert_equal(_last("x = !a").text, "unexpected character `!`")
    assert_equal(_last("x = \\ a").text, "unexpected character `\\`")
    # A non-ASCII byte outside a string, also right after an operator.
    assert_equal(_last("é").text, "unexpected non-ASCII character")
    assert_equal(_show("+é"), "OP:+ ERR:unexpected non-ASCII character")
    # A string not closed: by the end of its line, by the end of the text,
    # and a triple-quoted one at the end of the text, at its first line.
    assert_equal(_show("x = 'a\ny'\n"), "NAME:x OP:= ERR:the string is not closed")
    assert_equal(_last("x = 'a").text, "the string is not closed")
    assert_equal(_last("x = 'a\\").text, "the string is not closed")
    t = _last("x\ny = '''a\nb")
    assert_equal(t.text, "the string is not closed")
    assert_equal(t.line, 2)
    assert_equal(t.col, 4)
    # A dedent to a level no line opened.
    t = _last("if a:\n    b\n  c\n")
    assert_equal(t.text, "the indentation matches no outer line")
    assert_equal(t.line, 3)
    assert_equal(_show("if a:\n    b\n  c\n"), "NAME:if NAME:a OP:: NL IND NAME:b NL DED ERR:the indentation matches no outer line")


def main() raises:
    test_names_numbers_and_operators_of_each_width()
    test_numbers()
    test_strings_of_each_quote_and_prefix()
    test_escapes()
    test_a_string_over_lines_is_at_its_first_line()
    test_layout_of_blocks()
    test_line_breaks_inside_brackets_and_after_a_backslash()
    test_a_backslash_before_a_crlf_line_break_continues_the_line()
    test_comments_blank_lines_and_carriage_returns()
    test_from_an_offset_counts_the_lines_before_it()
    test_each_error_stops_the_tokens()
    print("OK")
