# =============================================================================
# test_zig_syntax_refused.mojo -- text whose declarations cannot be read is
#   refused by name, at its line and column, never indexed in part.
# =============================================================================
#
#   lexing      an unclosed string, character literal and quoted name, a
#               lone `@`, a byte that starts no token (ASCII and not).
#   brackets    an opener never closed, a closer with no opener, a closer of
#               another kind.
#   functions   no name, no `(` after the name, no body and no `;`.
#   variables   no name, no `=` or `;`, no `;` after the value.
#   members     `pub` or a modifier before something that is not a
#               declaration, a stray `;` or `,`, a test with no block, an
#               enum member that is not a name, a union field that is not a
#               name, any field of an opaque type, an error set entry that
#               is not a name or is not followed by `,` or `}`, a
#               usingnamespace with no `;`.
#   accepted    a doc comment after the last member of a container or error
#               set documents nothing and is not refused.
# =============================================================================

from std.testing import TestSuite, assert_equal

from scip_zig import SCIP_ZIG_SYNTAX, zig_definitions


def _refusal(source: String) -> String:
    try:
        _ = zig_definitions("r.zig", source)
    except e:
        return String(e)
    return "accepted"


def _at(line: Int, column: Int, what: String) -> String:
    return SCIP_ZIG_SYNTAX + ": line " + String(line) + " column " + String(column) + ": " + what


def test_lexing_refusals() raises:
    assert_equal(_refusal('const s = "abc;\n'), _at(1, 11, "a string is not closed on its line"))
    assert_equal(_refusal("const c = 'a;"), _at(1, 11, "a character literal is not closed on its line"))
    assert_equal(_refusal('const @"abc = 1;'), _at(1, 8, "a quoted name is not closed on its line"))
    assert_equal(_refusal('const s = "ends in a backslash\\'), _at(1, 11, "a string is not closed on its line"))
    assert_equal(_refusal("const x = @ 1;"), _at(1, 11, '`@` is followed by neither a name nor `"`'))
    assert_equal(_refusal("const x = @"), _at(1, 11, '`@` is followed by neither a name nor `"`'))
    assert_equal(_refusal("const a = 1;\nconst x = $;"), _at(2, 11, "byte 36 starts no token"))
    assert_equal(_refusal("const é = 1;"), _at(1, 7, "byte 195 starts no token"))


def test_bracket_refusals() raises:
    assert_equal(_refusal("const S = struct {\n"), _at(1, 18, "`{` is never closed"))
    assert_equal(_refusal("}"), _at(1, 1, "`}` closes nothing"))
    assert_equal(_refusal("fn f() void {\n    (]\n}"), _at(2, 6, "`]` closes the `(` of line 2"))


def test_function_refusals() raises:
    assert_equal(_refusal("pub fn (x: u8) void {}"), _at(1, 8, "a function declaration has a name"))
    assert_equal(_refusal("fn f void {}"), _at(1, 6, "expected `(` after the function's name"))
    assert_equal(_refusal("fn f() void"), _at(1, 12, "expected the body or `;` of function `f`"))
    assert_equal(
        _refusal("const S = struct { fn f() void };"),
        _at(1, 32, "expected the body or `;` of function `f`"),
    )


def test_variable_refusals() raises:
    assert_equal(_refusal("const = 1;"), _at(1, 7, "a `const` declaration has a name"))
    assert_equal(_refusal("var x"), _at(1, 6, "expected `=` or `;` after `x`"))
    assert_equal(_refusal("const x = 1"), _at(1, 12, "expected `;`"))


def test_member_refusals() raises:
    assert_equal(_refusal("pub x: u8,"), _at(1, 5, "expected `fn`, `const`, `var` or `usingnamespace`"))
    assert_equal(_refusal("export x: u8,"), _at(1, 8, "expected `fn`, `const`, `var` or `usingnamespace`"))
    assert_equal(_refusal("const S = struct { ; };"), _at(1, 20, "expected a declaration or a field"))
    assert_equal(_refusal("const S = struct { , };"), _at(1, 20, "expected a declaration or a field"))
    assert_equal(_refusal('test "x";'), _at(1, 9, "expected the block of a test"))
    assert_equal(_refusal("const E = enum { a: u8 };"), _at(1, 18, "expected the name of an enum member"))
    assert_equal(_refusal("const E = enum { u8.x };"), _at(1, 18, "expected the name of an enum member"))
    assert_equal(_refusal("const U = union { u8.x };"), _at(1, 19, "expected the name of a union field"))
    assert_equal(_refusal("const U = union { *u8 };"), _at(1, 19, "expected the name of a union field"))
    assert_equal(_refusal("const O = opaque { x: u8 };"), _at(1, 20, "an opaque type has no fields"))
    assert_equal(_refusal("const E = error{ 1 };"), _at(1, 18, "expected an error name"))
    assert_equal(_refusal("const E = error{ A B };"), _at(1, 20, "expected `,` or `}` after an error name"))
    assert_equal(_refusal("usingnamespace x"), _at(1, 17, "expected `;`"))


def test_a_trailing_doc_comment_is_not_refused() raises:
    var defs = zig_definitions("r.zig", "const S = struct {\n    a: u8,\n    /// nothing\n};\n")
    assert_equal(len(defs), 2)
    defs = zig_definitions("r.zig", "const E = error{\n    A,\n    /// nothing\n};\n")
    assert_equal(len(defs), 2)
    defs = zig_definitions("r.zig", "const a = 1;\n/// nothing\n")
    assert_equal(len(defs), 1)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
