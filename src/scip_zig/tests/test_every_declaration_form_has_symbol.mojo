# =============================================================================
# test_every_declaration_form_has_symbol.mojo -- each declaration form of
#   Zig makes one definition with its symbol, kind, ranges, signature and doc.
# =============================================================================
#
#   functions    fn with and without pub, extern with and without a library,
#                export, inline, noinline; the signature is the prototype
#                with its spacing made one space; a container in the return
#                type nests under the function.
#   containers   struct, enum, union, opaque and error set constants, with
#                packed, extern and a tag or backing type; a plain const and
#                var, threadlocal, extern var with no value; a var holding a
#                container literal is a var whose members nest under it.
#   fields       a field with a default and a doc comment, a comptime field,
#                a quoted name, tuple fields named 0 and 1, a bare union
#                field, enum members with and without a value, and the
#                non-exhaustive marker `_`, which is no member.
#   nesting      a generic type's struct nests under its function, a local
#                container under its function, a container in a field's type
#                under the field, one in a labelled block under the const,
#                one in a parameter type under the function.
#   paths        the file's path is a namespace per segment, the manager and
#                package are in the symbol, and a path that is empty,
#                absolute or has an empty, `.` or `..` segment is refused;
#                so is a manager or package that cannot be in a symbol, and
#                an empty quoted name.
#   blocks       a comptime block in a function is not read; a local var
#                holding a container is no definition; two unnamed
#                containers under one function give their members one
#                symbol, at two ranges.
#   literals     braces and declarations inside strings, characters,
#                multiline strings and comments are not read; numbers with
#                exponents, ranges and operators lex; CRLF line endings; a
#                byte order mark is skipped and counted in byte positions.
#   kinds        every kind has a name and a SCIP kind; a number that is no
#                kind has neither.
#   empty        a ZigDefinition made with no arguments has every field
#                empty, kind 0 (no kind) and is not public.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from kg_scip import SCIP_SYMBOL_ID
from scip_zig import (
    SCIP_ZIG_PATH,
    ZIG_CONST,
    ZIG_ENUM,
    ZIG_ENUM_MEMBER,
    ZIG_ERROR_NAME,
    ZIG_ERROR_SET,
    ZIG_FIELD,
    ZIG_FN,
    ZIG_OPAQUE,
    ZIG_STRUCT,
    ZIG_TEST,
    ZIG_UNION,
    ZIG_USINGNAMESPACE,
    ZIG_VAR,
    ZigDefinition,
    index_zig_file,
    scip_kind_of,
    zig_definitions,
    zig_kind_name,
)

comptime _P: String = "scip-zig . . . `a.zig`/"


def _defs(source: String) raises -> List[ZigDefinition]:
    return zig_definitions("a.zig", source)


def _listing(defs: List[ZigDefinition]) -> String:
    """`<kind> <symbol without the file's prefix> <enclosing, the same>` per
    definition, a line each."""
    var out = String()
    for i in range(len(defs)):
        ref d = defs[i]
        out += zig_kind_name(d.kind) + " " + d.symbol.replace(_P, "") + " <" + d.enclosing_symbol.replace(_P, "") + ">\n"
    return out^


def _signatures(defs: List[ZigDefinition]) -> String:
    var out = String()
    for i in range(len(defs)):
        out += defs[i].signature + "\n"
    return out^


def _path_error(path: String) -> String:
    try:
        _ = zig_definitions(path, "const a = 1;")
    except e:
        return String(e)
    return "accepted"


comptime _FNS: String = (
    "/// Adds.\n"
    "pub fn add(a: i32,\n"
    "    b: i32) i32 {\n"
    "    return a + b;\n"
    "}\n"
    'extern "c" fn puts(s: [*:0]const u8) c_int;\n'
    "export fn e() void {}\n"
    "inline fn i() void {}\n"
    "noinline fn n() void {}\n"
    "fn f() error{Bad}!struct { v: u8 } {\n"
    "    return .{ .v = 1 };\n"
    "}\n"
    "pub extern fn g() void;\n"
)


def test_every_function_form_is_a_function() raises:
    var defs = _defs(_FNS)
    assert_equal(
        _listing(defs),
        "fn add(). <>\nfn puts(). <>\nfn e(). <>\nfn i(). <>\nfn n(). <>\nfn f(). <>\n"
        + "error name f().Bad. <f().>\nfield f().v. <f().>\nfn g(). <>\n",
    )
    assert_equal(
        _signatures(defs),
        "pub fn add(a: i32, b: i32) i32\n"
        + 'extern "c" fn puts(s: [*:0]const u8) c_int\n'
        + "export fn e() void\ninline fn i() void\nnoinline fn n() void\n"
        + "fn f() error{Bad}!struct { v: u8 }\nBad\nv: u8\npub extern fn g() void\n",
    )
    assert_equal(defs[0].name, "add")
    assert_equal(defs[0].documentation, "Adds.")
    assert_equal(defs[0].range, [Int32(1), 7, 10])
    assert_equal(defs[0].enclosing_range, [Int32(1), 0, 4, 1])
    assert_equal(defs[1].range, [Int32(5), 14, 18])
    assert_equal(defs[1].enclosing_range, [Int32(5), 0, 43])
    assert_equal(defs[1].documentation, "")
    for i in range(len(defs)):
        if defs[i].kind == ZIG_FN:
            assert_true(defs[i].symbol.endswith("()."), defs[i].symbol)


comptime _CONTAINERS: String = (
    "pub const Point = struct { x: f32 };\n"
    "const Tag = enum(u8) { a };\n"
    "const V = union(enum) { a: u8 };\n"
    "const P = packed struct(u32) { a: u32 };\n"
    "const C = extern union { a: u8 };\n"
    "pub const H = opaque {};\n"
    "const E = error{A};\n"
    "const n: usize = 1;\n"
    "var v: u8 = 2;\n"
    "pub threadlocal var t: u8 = 0;\n"
    "extern var d: c_int;\n"
    'pub extern "c" var errno: c_int;\n'
    "var anon = struct { z: u8 }{ .z = 1 };\n"
    "const Merged = error{B} || E;\n"
)


def test_every_container_and_variable_form() raises:
    var defs = _defs(_CONTAINERS)
    assert_equal(
        _listing(defs),
        "struct Point# <>\nfield Point#x. <Point#>\n"
        + "enum Tag# <>\nenum member Tag#a. <Tag#>\n"
        + "union V# <>\nfield V#a. <V#>\n"
        + "struct P# <>\nfield P#a. <P#>\n"
        + "union C# <>\nfield C#a. <C#>\n"
        + "opaque H# <>\n"
        + "error set E# <>\nerror name E#A. <E#>\n"
        + "const n. <>\nvar v. <>\nvar t. <>\nvar d. <>\nvar errno. <>\n"
        + "var anon. <>\nfield anon.z. <anon.>\n"
        + "error set Merged# <>\nerror name Merged#B. <Merged#>\n",
    )
    assert_equal(
        _signatures(defs),
        "pub const Point = struct\nx: f32\nconst Tag = enum(u8)\na\nconst V = union(enum)\na: u8\n"
        + "const P = packed struct(u32)\na: u32\nconst C = extern union\na: u8\npub const H = opaque\n"
        + "const E = error\nA\nconst n: usize\nvar v: u8\npub threadlocal var t: u8\nextern var d: c_int\n"
        + 'pub extern "c" var errno: c_int\nvar anon\nz: u8\nconst Merged = error\nB\n',
    )


comptime _FIELDS: String = (
    "const S = struct {\n"
    "    /// The width.\n"
    "    w: u32 = 4,\n"
    "    comptime k: u8 = 1,\n"
    '    @"type": u8,\n'
    "};\n"
    "const T = struct { u8, []const u8 };\n"
    "const U = union(enum) { on: bool, off };\n"
    "const N = enum { a, b = 3, _ };\n"
    "const Dangling = struct {\n"
    "    a: u8,\n"
    "    /// documents nothing\n"
    "};\n"
)


def test_every_field_form_is_a_field() raises:
    var defs = _defs(_FIELDS)
    assert_equal(
        _listing(defs),
        "struct S# <>\nfield S#w. <S#>\nfield S#k. <S#>\nfield S#type. <S#>\n"
        + "struct T# <>\nfield T#0. <T#>\nfield T#1. <T#>\n"
        + "union U# <>\nfield U#on. <U#>\nfield U#off. <U#>\n"
        + "enum N# <>\nenum member N#a. <N#>\nenum member N#b. <N#>\n"
        + "struct Dangling# <>\nfield Dangling#a. <Dangling#>\n",
    )
    assert_equal(
        _signatures(defs),
        "const S = struct\nw: u32\ncomptime k: u8\n@\"type\": u8\nconst T = struct\nu8\n[]const u8\n"
        + "const U = union(enum)\non: bool\noff\nconst N = enum\na\nb\nconst Dangling = struct\na: u8\n",
    )
    assert_equal(defs[1].documentation, "The width.")
    assert_equal(defs[1].range, [Int32(2), 4, 5])
    assert_equal(defs[1].enclosing_range, [Int32(2), 4, 14])
    assert_equal(defs[2].enclosing_range, [Int32(3), 4, 22])
    assert_equal(defs[3].name, "type")
    assert_equal(defs[3].range, [Int32(4), 4, 11])
    assert_equal(defs[5].name, "0")
    assert_equal(defs[6].name, "1")
    assert_equal(defs[6].range, [Int32(6), 23, 24])
    for i in range(len(defs)):
        var k = defs[i].kind
        if k == ZIG_FIELD or k == ZIG_ENUM_MEMBER:
            assert_true(defs[i].is_pub, defs[i].symbol)


comptime _NESTED: String = (
    "pub fn List(comptime T: type) type {\n"
    "    return struct {\n"
    "        items: []T,\n"
    "        pub fn get(self: @This(), i: usize) T {\n"
    "            return self.items[i];\n"
    "        }\n"
    "    };\n"
    "}\n"
    "fn local() void {\n"
    "    const Node = struct { next: ?*@This() };\n"
    "    var count: u8 = 0;\n"
    "    _ = .{ Node, &count };\n"
    "}\n"
    "const Cfg = struct {\n"
    "    opts: struct { verbose: bool },\n"
    "    pub const Inner = struct { deep: u8 };\n"
    "};\n"
    "const x = blk: {\n"
    "    const L = struct { a: u8 };\n"
    "    break :blk L;\n"
    "};\n"
    "fn takes(o: union(enum) { a: u8 }) void {\n"
    "    _ = o;\n"
    "}\n"
    "comptime {\n"
    "    const Hidden = struct { h: u8 };\n"
    "    _ = Hidden;\n"
    "}\n"
)


def test_containers_nest_under_the_definition_that_holds_them() raises:
    var defs = _defs(_NESTED)
    assert_equal(
        _listing(defs),
        "fn List(). <>\nfield List().items. <List().>\nfn List().get(). <List().>\n"
        + "fn local(). <>\nstruct local().Node# <local().>\nfield local().Node#next. <local().Node#>\n"
        + "struct Cfg# <>\nfield Cfg#opts. <Cfg#>\nfield Cfg#opts.verbose. <Cfg#opts.>\n"
        + "struct Cfg#Inner# <Cfg#>\nfield Cfg#Inner#deep. <Cfg#Inner#>\n"
        + "const x. <>\nstruct x.L# <x.>\nfield x.L#a. <x.L#>\n"
        + "fn takes(). <>\nfield takes().a. <takes().>\n",
    )
    # A local container is private to its block.
    assert_false(defs[4].is_pub)


def test_the_path_manager_and_package_are_in_the_symbol() raises:
    var defs = zig_definitions("src/lib/a.zig", "pub const x = 1;", "zig", "mylib")
    assert_equal(defs[0].symbol, "scip-zig zig mylib . src/lib/`a.zig`/x.")
    var doc = index_zig_file("src/lib/a.zig", "pub const x = 1;", "zig", "mylib")
    assert_equal(doc.symbols[0].symbol, defs[0].symbol)


def test_a_path_that_names_no_file_is_refused() raises:
    assert_equal(_path_error(""), SCIP_ZIG_PATH + ": the relative path is empty")
    assert_equal(
        _path_error("/abs.zig"),
        SCIP_ZIG_PATH + ": `/abs.zig` is not a relative path of a file (segment 1 is ``)",
    )
    assert_equal(
        _path_error("a//b.zig"),
        SCIP_ZIG_PATH + ": `a//b.zig` is not a relative path of a file (segment 2 is ``)",
    )
    assert_equal(
        _path_error("./a.zig"),
        SCIP_ZIG_PATH + ": `./a.zig` is not a relative path of a file (segment 1 is `.`)",
    )
    assert_equal(
        _path_error("a/../b.zig"),
        SCIP_ZIG_PATH + ": `a/../b.zig` is not a relative path of a file (segment 2 is `..`)",
    )
    assert_equal(
        _path_error("dir/"),
        SCIP_ZIG_PATH + ": `dir/` is not a relative path of a file (segment 2 is ``)",
    )


def _symbol_error(source: String, manager: String, package_name: String) -> String:
    try:
        _ = zig_definitions("a.zig", source, manager, package_name)
    except e:
        return String(e)
    return "accepted"


def test_a_symbol_that_cannot_be_written_is_refused() raises:
    assert_equal(
        _symbol_error("const a = 1;", ".", ""),
        SCIP_SYMBOL_ID + ": manager `.` is the placeholder for an empty manager",
    )
    assert_equal(
        _symbol_error("const a = 1;", "", " p"),
        SCIP_SYMBOL_ID + ": package name ` p` begins or ends with a space",
    )
    assert_equal(_symbol_error('const @"" = 1;', "", ""), SCIP_SYMBOL_ID + ": a descriptor has an empty name")


comptime _BLOCKS: String = (
    "fn f() void {\n"
    "    comptime {\n"
    "        const H = struct { h: u8 };\n"
    "        _ = H;\n"
    "    }\n"
    "    var S = struct { a: u8 }{ .a = 1 };\n"
    "    _ = &S;\n"
    "}\n"
    "fn g(a: struct { x: u8 }, b: struct { x: u8 }) void {\n"
    "    _ = a;\n"
    "    _ = b;\n"
    "}\n"
)


def test_blocks_comptime_local_var_and_unnamed_siblings() raises:
    var defs = _defs(_BLOCKS)
    # A comptime block in a function is not read; a local var is no
    # definition, its container's members nest under the function; two
    # unnamed containers under one function give their members one symbol.
    assert_equal(
        _listing(defs),
        "fn f(). <>\nfield f().a. <f().>\nfn g(). <>\nfield g().x. <g().>\nfield g().x. <g().>\n",
    )
    assert_equal(defs[3].symbol, defs[4].symbol)
    assert_true(defs[3].range != defs[4].range)


comptime _LITERALS: String = (
    'const s = "not { a brace";\n'
    "const c = '{';\n"
    "const e = '\\'';\n"
    'const q = "esc \\" }";\n'
    "const m =\n"
    "    \\\\ multi } line {\n"
    "    \\\\ fn fake() void {}\n"
    ";\n"
    "// fn commented() void {\n"
    "//// const four = 1;\n"
    "const h = 0x1p+3;\n"
    "const f = 1e-5;\n"
    "const r = [_]u8{ 1, 2 }[0..1];\n"
    "pub fn after() void {\n"
    "    if (h == 0x1e+1 and f >= 0.5) {} else {}\n"
    "    switch (c) {\n"
    "        '{' => {},\n"
    "        else => {},\n"
    "    }\n"
    "    var i: u8 = 0;\n"
    "    i +%= 1;\n"
    "    i <<|= 1;\n"
    "}\n"
    'const @"in\\"q" = 1;\n'
    "const b = @as(u8, 1);\n"
)


def test_literals_and_comments_hide_no_definition_and_make_none() raises:
    var defs = _defs(_LITERALS)
    assert_equal(
        _listing(defs),
        "const s. <>\nconst c. <>\nconst e. <>\nconst q. <>\nconst m. <>\nconst h. <>\nconst f. <>\n"
        + "const r. <>\nfn after(). <>\nconst `in\\\"q`. <>\nconst b. <>\n",
    )
    assert_equal(defs[9].name, 'in\\"q')


def test_a_byte_order_mark_is_skipped() raises:
    var defs = _defs(chr(0xFEFF) + "const a = 1;\n")
    assert_equal(len(defs), 1)
    assert_equal(defs[0].name, "a")
    # The mark is three bytes of line 0; positions are bytes.
    assert_equal(defs[0].range, [Int32(0), 9, 10])


def test_crlf_line_endings_and_doc_comment_lines() raises:
    var src = String("/// doc\r\n///two\r\n///  indented\r\npub const a = 1;\r\nconst b = 2;\r\n")
    var defs = _defs(src)
    assert_equal(len(defs), 2)
    assert_equal(defs[0].documentation, "doc\ntwo\n indented")
    assert_equal(defs[0].enclosing_range, [Int32(3), 0, 16])
    assert_equal(defs[1].range, [Int32(4), 6, 7])


def test_an_empty_file_has_no_definitions() raises:
    assert_equal(len(_defs("")), 0)
    assert_equal(len(_defs("//! only a container doc comment\n// and a comment\n")), 0)


def test_a_new_definition_is_empty() raises:
    var d = ZigDefinition()
    assert_equal(d.name, "")
    assert_equal(d.kind, 0)
    assert_false(d.is_pub)
    assert_equal(d.symbol, "")
    assert_equal(d.enclosing_symbol, "")
    assert_equal(len(d.range), 0)
    assert_equal(len(d.enclosing_range), 0)
    assert_equal(d.signature, "")
    assert_equal(d.documentation, "")
    assert_equal(zig_kind_name(d.kind), "?")


def test_every_kind_has_a_name_and_a_scip_kind() raises:
    var kinds: List[Int] = [
        ZIG_FN,
        ZIG_STRUCT,
        ZIG_ENUM,
        ZIG_UNION,
        ZIG_OPAQUE,
        ZIG_ERROR_SET,
        ZIG_CONST,
        ZIG_VAR,
        ZIG_TEST,
        ZIG_USINGNAMESPACE,
        ZIG_FIELD,
        ZIG_ENUM_MEMBER,
        ZIG_ERROR_NAME,
    ]
    var names = String()
    var scip = String()
    for i in range(len(kinds)):
        names += zig_kind_name(kinds[i]) + ","
        scip += String(scip_kind_of(kinds[i])) + ","
    assert_equal(
        names,
        "fn,struct,enum,union,opaque,error set,const,var,test,usingnamespace,field,enum member,error name,",
    )
    # Function, Struct, Enum, Union, Type, Error, Constant, Variable,
    # Function, Namespace, Field, EnumMember, EnumMember (scip.proto).
    assert_equal(scip, "17,49,11,59,54,63,8,61,17,30,15,12,12,")
    assert_equal(zig_kind_name(0), "?")
    assert_equal(scip_kind_of(0), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
