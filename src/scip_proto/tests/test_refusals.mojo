# =============================================================================
# test_refusals.mojo -- every refusal, by its whole message.
# =============================================================================
#
#   lexer      a string not closed on its line (at the end of the file, at a
#              newline, after a backslash before the newline), a block
#              comment never closed (on one line or across lines), a byte no
#              token starts with; a block comment across lines keeps the
#              line count of what follows.
#   parser     an unexpected token at the top level, in a message, a field,
#              an enum, a service and a method; a file that ends inside a
#              definition, a field or a statement (also where a word could
#              start a group); a second package statement; a
#              package name that ends in a dot; an option that closes a
#              bracket it never opened.
#   input      an empty path, a path given twice, and a file that does not
#              parse among others (it is named).
# Each refusal names the file, the line and the column, one-based.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from scip_proto import SCIP_PROTO_INPUT, SCIP_PROTO_SYNTAX, ProtoSource, index_proto_files


def _error_of(var sources: List[ProtoSource]) -> String:
    try:
        _ = index_proto_files(sources)
    except e:
        return String(e)
    return "no error"


def _error(text: String) -> String:
    var sources: List[ProtoSource] = [ProtoSource("x.proto", text)]
    return _error_of(sources^)


def _syntax(where: String, what: String) -> String:
    return String(SCIP_PROTO_SYNTAX) + ": x.proto:" + where + ": " + what


def test_the_lexer_refuses() raises:
    assert_equal(_error('syntax = "proto3;\n'), _syntax("1:10", "a string is not closed on its line"))
    assert_equal(_error('import "abc'), _syntax("1:8", "a string is not closed on its line"))
    assert_equal(_error('import "a\\\nb";'), _syntax("1:8", "a string is not closed on its line"))
    assert_equal(_error("\n  /* open"), _syntax("2:3", "a /* comment is never closed"))
    assert_equal(_error("/* a\nb"), _syntax("1:1", "a /* comment is never closed"))
    # A block comment across lines keeps the line count.
    assert_equal(_error("/* a\n b */ foo"), _syntax("2:7", "expected a top-level statement, found `foo`"))
    assert_equal(_error("message A { int32 é = 1; }"), _syntax("1:19", "byte 0xc3 starts no token"))
    assert_equal(_error("message A {}\n\x7f"), _syntax("2:1", "byte 0x7f starts no token"))


def test_the_parser_refuses() raises:
    assert_equal(_error("export message"), _syntax("1:1", "expected a top-level statement, found `export`"))
    assert_equal(_error("foo bar;"), _syntax("1:1", "expected a top-level statement, found `foo`"))
    assert_equal(_error("message A {"), _syntax("1:12", "the file ends inside message A"))
    assert_equal(_error("message"), _syntax("1:8", "the file ends inside a message"))
    assert_equal(_error("message A { optional group"), _syntax("1:27", "the file ends inside a field"))
    assert_equal(_error("option x = 1"), _syntax("1:13", "the file ends inside a statement"))
    assert_equal(_error("package a; package b;"), _syntax("1:12", "a second package statement"))
    assert_equal(_error("package a.;"), _syntax("1:11", "expected a name, found `;`"))
    assert_equal(_error("import foo;"), _syntax("1:8", "expected the imported path, found `foo`"))
    assert_equal(_error("option x = };"), _syntax("1:12", "expected `;`, found `}`"))
    assert_equal(_error("message A ;"), _syntax("1:11", "expected `{`, found `;`"))
    assert_equal(_error("message A { int32 a = b; }"), _syntax("1:23", "expected a number, found `b`"))
    assert_equal(_error("message A { int32 = 1; }"), _syntax("1:19", "expected a name, found `=`"))
    assert_equal(_error("message A { int32 a = 1 }"), _syntax("1:25", "expected `;`, found `}`"))
    assert_equal(_error("message A {\n  int32 a = 1;\n  9 b = 2;\n}"), _syntax("3:3", "expected a name, found `9`"))
    assert_equal(_error("enum E { V = 1 }"), _syntax("1:16", "expected `;`, found `}`"))
    assert_equal(
        _error("service S { message M {} }"),
        _syntax("1:13", "expected `rpc`, `option` or `}` in service S, found `message`"),
    )
    assert_equal(_error("service S { rpc A(B) gives (C); }"), _syntax("1:22", "expected `returns`, found `gives`"))
    assert_equal(_error("service S { rpc A(B) returns (C) }"), _syntax("1:34", "expected `;` or `{`, found `}`"))
    assert_equal(
        _error("service S { rpc A(B) returns (C) { foo; } }"),
        _syntax("1:36", "expected `option` or `}` in method A, found `foo`"),
    )


def test_a_set_of_files_is_refused() raises:
    var empty: List[ProtoSource] = [ProtoSource("a.proto", ""), ProtoSource("", "")]
    assert_equal(_error_of(empty^), String(SCIP_PROTO_INPUT) + ": file 1 has an empty path")
    var twice: List[ProtoSource] = [ProtoSource("a.proto", ""), ProtoSource("a.proto", "")]
    assert_equal(_error_of(twice^), String(SCIP_PROTO_INPUT) + ": the path a.proto is given twice")
    var bad: List[ProtoSource] = [ProtoSource("ok.proto", "message Ok {}"), ProtoSource("bad.proto", "message")]
    assert_equal(_error_of(bad^), String(SCIP_PROTO_SYNTAX) + ": bad.proto:1:8: the file ends inside a message")


def test_every_refusal_begins_with_its_token() raises:
    assert_true(_error("}").startswith(String(SCIP_PROTO_SYNTAX) + ": "))
    var twice: List[ProtoSource] = [ProtoSource("a", ""), ProtoSource("a", "")]
    assert_true(_error_of(twice^).startswith(String(SCIP_PROTO_INPUT) + ": "))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
