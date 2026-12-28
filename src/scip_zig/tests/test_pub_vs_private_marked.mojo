# =============================================================================
# test_pub_vs_private_marked.mojo -- a definition is public exactly when
#   another file can reach it through its container, and the SCIP symbol's
#   documentation shows it.
# =============================================================================
#
#   declarations  fn, const, var and usingnamespace are public with `pub`
#                 and private without, whatever else precedes them (extern,
#                 export, inline, threadlocal); a container's own members
#                 follow the same rule inside a private container.
#   fields        fields, enum members and error names are always public,
#                 since Zig has no private field.
#   tests         a test block is never public.
#   locals        a container declared in a block is private.
#   document      the first documentation entry of each SCIP symbol is its
#                 signature in a `zig` code block, which begins `pub ` for
#                 a public declaration and does not for a private one.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from scip_zig import ZigDefinition, index_zig_file, zig_definitions

comptime _SRC: String = (
    "pub fn open() void {}\n"
    "fn close() void {}\n"
    "pub const max = 4;\n"
    "const min = 1;\n"
    "pub var level: u8 = 0;\n"
    "var hidden: u8 = 0;\n"
    'pub extern "c" fn ext() void;\n'
    "export fn exp() void {}\n"
    "pub inline fn inl() void {}\n"
    "pub threadlocal var tl: u8 = 0;\n"
    "threadlocal var ptl: u8 = 0;\n"
    "pub usingnamespace @import(\"m.zig\");\n"
    "usingnamespace @import(\"n.zig\");\n"
    "const Private = struct {\n"
    "    field: u8,\n"
    "    pub fn visible() void {}\n"
    "    fn invisible() void {}\n"
    "};\n"
    "pub const Mode = enum { on, off };\n"
    "pub const Err = error{Broken};\n"
    'test "t" {}\n'
    "fn body() void {\n"
    "    const Local = struct { x: u8 };\n"
    "    _ = Local;\n"
    "}\n"
)


def _visibility(defs: List[ZigDefinition]) -> String:
    var out = String()
    for i in range(len(defs)):
        ref d = defs[i]
        var tail = d.symbol.replace("scip-zig . . . `v.zig`/", "")
        out += ("pub " if d.is_pub else "private ") + tail + "\n"
    return out^


def test_pub_marks_a_declaration_public() raises:
    var defs = zig_definitions("v.zig", _SRC)
    assert_equal(
        _visibility(defs),
        "pub open().\nprivate close().\npub max.\nprivate min.\npub level.\nprivate hidden.\n"
        + "pub ext().\nprivate exp().\npub inl().\npub tl.\nprivate ptl.\n"
        + "pub `usingnamespace #0`:\nprivate `usingnamespace #1`:\n"
        + "private Private#\npub Private#field.\npub Private#visible().\nprivate Private#invisible().\n"
        + "pub Mode#\npub Mode#on.\npub Mode#off.\npub Err#\npub Err#Broken.\n"
        + 'private `test "t"`:\n'
        + "private body().\nprivate body().Local#\npub body().Local#x.\n",
    )


def test_the_scip_signature_shows_pub() raises:
    var defs = zig_definitions("v.zig", _SRC)
    var doc = index_zig_file("v.zig", _SRC)
    assert_equal(len(doc.symbols), len(defs))
    assert_equal(doc.symbols[0].documentation[0], "```zig\npub fn open() void\n```")
    assert_equal(doc.symbols[1].documentation[0], "```zig\nfn close() void\n```")
    assert_equal(doc.symbols[11].documentation[0], '```zig\npub usingnamespace @import("m.zig")\n```')
    assert_equal(doc.symbols[12].documentation[0], '```zig\nusingnamespace @import("n.zig")\n```')
    for i in range(len(defs)):
        var sig = doc.symbols[i].documentation[0]
        assert_true(sig.startswith("```zig\n"))
        var shows_pub = sig.startswith("```zig\npub ")
        # A declaration's signature says `pub` exactly when it is public; a
        # field, member or error name is public with no keyword.
        if shows_pub:
            assert_true(defs[i].is_pub, defs[i].symbol)
        if not defs[i].is_pub:
            assert_false(shows_pub, defs[i].symbol)


def test_a_doc_comment_follows_the_signature() raises:
    var doc = index_zig_file("v.zig", "/// Opens.\n/// Twice.\npub fn open() void {}\n")
    assert_equal(len(doc.symbols[0].documentation), 2)
    assert_equal(doc.symbols[0].documentation[1], "Opens.\nTwice.")
    assert_equal(doc.symbols[0].display_name, "open")
    assert_equal(doc.symbols[0].kind, 17)
    assert_equal(doc.symbols[0].enclosing_symbol, "")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
