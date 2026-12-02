# =============================================================================
# test_reference_edges.mojo -- the forms a reference can take that the named
#   tests do not, every unresolved reason, the counts and the report, the
#   SCIP document of a set of files and its refusals.
# =============================================================================
#
#   reasons     each ZIG_UNRESOLVED_* reason has its word and `?` is none;
#               the document of a file holding all five describes each
#               reason's local symbol once, in reason order.
#   operands    `.?` and `.*` pass through; pointer, optional, `align`,
#               `allowzero` and `volatile` types reach their container; a
#               function's return type past `callconv(...)` and an error set;
#               `try`; `T{...}` values; `@This()` in a block of a method and
#               in a file; a string's member and a primitive-typed local's
#               member are values; `.name` after `if (c)` or `break :blk`
#               is inferred, not a member of the head or the label.
#   unresolved  a member of a call of a local, of a call's call, of a
#               function, of an enum member, of a bare union field, of a
#               var holding no chain, of an index, of a parenthesized
#               operand, of a const holding a choice of containers; a member
#               its container does not declare; a name a usingnamespace
#               might bring; an import of no string; a cycle of aliases and
#               a local defined by itself.
#   scopes      a labelled `inline for` and `switch`, a function type's
#               unnamed and named parameters, a parameter with a doc
#               comment and `noalias`, a `while` payload with a continue
#               expression, a `|` that closes no payload and an `asm` with no
#               operand list.
#   counts      resolved_count and unresolved_count, overall and by reason;
#               zig_unresolved_report's exact table, with `-` for a file of
#               no reference, and a share rounded down (66.6%); index_zig_files
#               is zig_file_document of each.
#   refusals    a path given twice, a file whose text is refused (named by
#               its path) and a path that is refused.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_raises, assert_true

from scip_zig import (
    SCIP_ZIG_PATH,
    SCIP_ZIG_SYNTAX,
    ZIG_UNRESOLVED_COMPTIME,
    ZIG_UNRESOLVED_EXTERNAL,
    ZIG_UNRESOLVED_INFERRED,
    ZIG_UNRESOLVED_UNDECLARED,
    ZIG_UNRESOLVED_VALUE,
    ZigFileIndex,
    ZigSource,
    index_zig_files,
    zig_file_document,
    zig_index_files,
    zig_unresolved_name,
    zig_unresolved_report,
)

comptime _SRC: String = (
    "const std = @import(\"std\");\n"
    "pub usingnamespace @import(\"m.zig\");\n"
    "const top = 1;\n"
    "const Me = @This();\n"
    "const S = struct {\n"
    "    x: u8,\n"
    "    fn me() void {\n"
    "        if (true) {\n"
    "            _ = @This().x;\n"
    "        }\n"
    "    }\n"
    "};\n"
    "const E = enum { a };\n"
    "const U = union(enum) { b, c: u8 };\n"
    "var m = 1 + 2;\n"
    "const a1 = b1;\n"
    "const b1 = a1;\n"
    "const T2 = if (top == 1) struct {} else struct {};\n"
    "fn make() callconv(.C) error{Bad}!*S {\n"
    "    return undefined;\n"
    "}\n"
    "fn getter() fn () S {\n"
    "    return undefined;\n"
    "}\n"
    "const F = fn (u8, n: u8) void;\n"
    "fn uses(\n"
    "    /// The pointer.\n"
    "    noalias p4: *align(4) const S,\n"
    "    pv: *allowzero volatile S,\n"
    "    opt: ?*S,\n"
    "    arr: []S,\n"
    "    s: S,\n"
    ") !void {\n"
    "    _ = p4.x;\n"
    "    _ = pv.x;\n"
    "    _ = opt.?.x;\n"
    "    _ = opt.?.*.x;\n"
    "    _ = make().x;\n"
    "    const t = try make();\n"
    "    _ = t.x;\n"
    "    const init = S{ .x = 1 };\n"
    "    _ = init.x;\n"
    "    _ = Me.top;\n"
    "    _ = \"ab\".len;\n"
    "    const fp = make;\n"
    "    _ = fp().x;\n"
    "    _ = getter()().x;\n"
    "    _ = make.x;\n"
    "    _ = E.a.x;\n"
    "    _ = U.b.y;\n"
    "    _ = m.x;\n"
    "    _ = arr[0].x;\n"
    "    _ = (s).x;\n"
    "    _ = T2.x;\n"
    "    _ = S.nothing;\n"
    "    _ = from_m;\n"
    "    _ = @import(top).x;\n"
    "    _ = a1.z;\n"
    "    const q = q.r;\n"
    "    _ = nope().x;\n"
    "    _ = std.mem;\n"
    "    const sw = switch (top) {\n"
    "        else => S{ .x = 2 },\n"
    "    };\n"
    "    _ = sw.x;\n"
    "    lbl: inline for (arr) |e| {\n"
    "        _ = e;\n"
    "        continue :lbl;\n"
    "    }\n"
    "    _ = sel: switch (top) {\n"
    "        else => break :sel 1,\n"
    "    };\n"
    "    var n: u8 = 0;\n"
    "    while (n < 3) : (n += 1) {}\n"
    "    var it = opt;\n"
    "    while (it) |v| : (it = null) {\n"
    "        _ = v;\n"
    "    }\n"
    "    if (true) | {}\n"
    "    _ = n.k;\n"
    "    const lab = blk: {\n"
    "        break :blk .none;\n"
    "    };\n"
    "    _ = lab;\n"
    "    _ = if (top == 1) .a else .b;\n"
    "    _ = error.Gone;\n"
    "    asm;\n"
    "}\n"
)


def _refs(x: ZigFileIndex) -> String:
    var out = String()
    for i in range(len(x.references)):
        ref r = x.references[i]
        var line = String(r.range[0] + 1)
        if r.unresolved == 0:
            out += line + " " + r.name + " " + r.symbol.replace("scip-zig . . . `e.zig`/", "") + "\n"
        else:
            out += line + " " + r.name + " ? " + zig_unresolved_name(r.unresolved) + "\n"
    return out^


def _index() raises -> ZigFileIndex:
    var sources = List[ZigSource]()
    sources.append(ZigSource("e.zig", _SRC))
    return zig_index_files(sources)[0].copy()


def test_each_reason_has_its_word() raises:
    assert_equal(zig_unresolved_name(ZIG_UNRESOLVED_COMPTIME), "comptime")
    assert_equal(zig_unresolved_name(ZIG_UNRESOLVED_VALUE), "value")
    assert_equal(zig_unresolved_name(ZIG_UNRESOLVED_INFERRED), "inferred")
    assert_equal(zig_unresolved_name(ZIG_UNRESOLVED_EXTERNAL), "external")
    assert_equal(zig_unresolved_name(ZIG_UNRESOLVED_UNDECLARED), "undeclared")
    assert_equal(zig_unresolved_name(0), "?")
    assert_equal(zig_unresolved_name(6), "?")


def test_every_operand_form_resolves_or_says_why() raises:
    assert_equal(
        _refs(_index()),
        "9 x S#x.\n"
        + "16 b1 b1.\n"
        + "17 a1 a1.\n"
        + "18 top top.\n"
        + "19 C ? inferred\n"
        + "19 S S#\n"
        + "22 S S#\n"
        + "28 S S#\n"
        + "29 S S#\n"
        + "30 S S#\n"
        + "31 S S#\n"
        + "32 S S#\n"
        + "34 x S#x.\n"
        + "35 x S#x.\n"
        + "36 x S#x.\n"
        + "37 x S#x.\n"
        + "38 make make().\n"
        + "38 x S#x.\n"
        + "39 make make().\n"
        + "40 x S#x.\n"
        + "41 S S#\n"
        + "41 x S#x.\n"
        + "42 x S#x.\n"
        + "43 Me Me.\n"
        + "43 top top.\n"
        + "44 len ? value\n"
        + "45 make make().\n"
        + "46 x ? comptime\n"
        + "47 getter getter().\n"
        + "47 x ? comptime\n"
        + "48 make make().\n"
        + "48 x ? value\n"
        + "49 E E#\n"
        + "49 a E#a.\n"
        + "49 x ? value\n"
        + "50 U U#\n"
        + "50 b U#b.\n"
        + "50 y ? value\n"
        + "51 m m.\n"
        + "51 x ? value\n"
        + "52 x ? value\n"
        + "53 x ? value\n"
        + "54 T2 T2.\n"
        + "54 x ? comptime\n"
        + "55 S S#\n"
        + "55 nothing ? undeclared\n"
        + "56 from_m ? undeclared\n"
        + "57 top top.\n"
        + "57 x ? external\n"
        + "58 a1 a1.\n"
        + "58 z ? undeclared\n"
        + "59 r ? undeclared\n"
        + "60 nope ? undeclared\n"
        + "60 x ? undeclared\n"
        + "61 std std.\n"
        + "61 mem ? external\n"
        + "62 top top.\n"
        + "63 S S#\n"
        + "63 x S#x.\n"
        + "65 x ? value\n"
        + "70 top top.\n"
        + "80 k ? value\n"
        + "82 none ? inferred\n"
        + "85 top top.\n"
        + "85 a ? inferred\n"
        + "85 b ? inferred\n"
        + "86 Gone ? inferred\n",
    )


def test_counts_by_reason() raises:
    var x = _index()
    assert_equal(x.resolved_count() + x.unresolved_count(), len(x.references))
    var by_reason = 0
    for reason in range(1, 6):
        var n = x.unresolved_count(reason)
        assert_true(n > 0, zig_unresolved_name(reason))
        by_reason += n
    assert_equal(by_reason, x.unresolved_count())
    assert_equal(x.unresolved_count(ZIG_UNRESOLVED_EXTERNAL), 2)
    assert_equal(x.unresolved_count(ZIG_UNRESOLVED_INFERRED), 5)


def test_the_document_describes_each_reason_once() raises:
    var x = _index()
    var doc = zig_file_document(x)
    var defs = len(x.definitions)
    assert_equal(len(doc.symbols), defs + 5)
    assert_equal(doc.symbols[defs].symbol, "local unresolved_comptime")
    assert_equal(doc.symbols[defs].display_name, "unresolved comptime")
    assert_equal(
        doc.symbols[defs].documentation,
        [
            String(
                "A name only evaluating the code would resolve: a member of a generic type, a builtin's result or a"
                " `type` parameter."
            )
        ],
    )
    assert_equal(doc.symbols[defs + 1].symbol, "local unresolved_value")
    assert_equal(
        doc.symbols[defs + 1].documentation,
        [String("A member of a value whose type is not a container declared by name.")],
    )
    assert_equal(doc.symbols[defs + 2].symbol, "local unresolved_inferred")
    assert_equal(
        doc.symbols[defs + 2].documentation,
        [String("A `.name` or `error.Name` whose container the compiler infers.")],
    )
    assert_equal(doc.symbols[defs + 3].symbol, "local unresolved_external")
    assert_equal(
        doc.symbols[defs + 3].documentation,
        [String("A name reached through an import of a file or module that was not indexed.")],
    )
    assert_equal(doc.symbols[defs + 4].symbol, "local unresolved_undeclared")
    assert_equal(
        doc.symbols[defs + 4].documentation,
        [String("A name no scope or container of the indexed files declares.")],
    )
    # The reference occurrences follow the definitions, in order, no role.
    assert_equal(len(doc.occurrences), defs + len(x.references))
    assert_equal(doc.occurrences[defs].symbol, "scip-zig . . . `e.zig`/S#x.")
    assert_equal(doc.occurrences[defs].symbol_roles, 0)
    assert_equal(doc.occurrences[defs].range, [Int32(8), 24, 25])
    assert_equal(doc.occurrences[defs + 1].symbol, "scip-zig . . . `e.zig`/b1.")
    assert_equal(doc.occurrences[defs + 4].symbol, "local unresolved_inferred")


def test_the_report_counts_each_file() raises:
    var sources = List[ZigSource]()
    sources.append(ZigSource("a.zig", "const b = @import(\"b.zig\");\nconst x = b.y.z;\nconst w = b.q;\n"))
    sources.append(ZigSource("b.zig", "pub const y = 1;\n"))
    var x = zig_index_files(sources)
    assert_equal(
        zig_unresolved_report(x),
        "file\treferences\tresolved\tunresolved\tunresolved share\tcomptime\tvalue\tinferred\texternal\tundeclared\n"
        + "a.zig\t5\t3\t2\t40.0%\t1\t0\t0\t0\t1\n"
        + "b.zig\t0\t0\t0\t-\t0\t0\t0\t0\t0\n"
        + "total\t5\t3\t2\t40.0%\t1\t0\t0\t0\t1\n",
    )
    var thirds = List[ZigSource]()
    thirds.append(ZigSource("t.zig", "const k = 1;\nconst x = k.a;\nconst y = k;\n"))
    var report = zig_unresolved_report(zig_index_files(thirds))
    assert_true("t.zig\t3\t2\t1\t33.3%\t1\t0\t0\t0\t0\n" in report, report)
    # The share is rounded down: 2 of 3 is 66.6%.
    var two_thirds = List[ZigSource]()
    two_thirds.append(ZigSource("h.zig", "const x = q.a;\nconst y = k;\nconst k = 1;\n"))
    report = zig_unresolved_report(zig_index_files(two_thirds))
    assert_true("h.zig\t3\t1\t2\t66.6%\t0\t0\t0\t0\t2\n" in report, report)


def test_index_zig_files_writes_each_document() raises:
    var sources = List[ZigSource]()
    sources.append(ZigSource("a.zig", "const b = @import(\"b.zig\");\nconst x = b.y;\n"))
    sources.append(ZigSource("b.zig", "pub const y = 1;\n"))
    var docs = index_zig_files(sources, "zig", "pkg")
    var x = zig_index_files(sources, "zig", "pkg")
    assert_equal(len(docs), 2)
    for i in range(2):
        assert_equal(docs[i].encode(), zig_file_document(x[i]).encode())
    assert_equal(docs[0].relative_path, "a.zig")
    assert_equal(docs[0].occurrences[3].symbol, "scip-zig zig pkg . `b.zig`/y.")
    assert_equal(len(docs[1].symbols), 1)


def test_a_set_refuses_by_file() raises:
    var twice = List[ZigSource]()
    twice.append(ZigSource("a.zig", "const a = 1;\n"))
    twice.append(ZigSource("a.zig", "const b = 1;\n"))
    with assert_raises(contains=SCIP_ZIG_PATH + ": `a.zig` is given twice"):
        _ = zig_index_files(twice)
    var broken = List[ZigSource]()
    broken.append(ZigSource("a.zig", "const a = 1;\n"))
    broken.append(ZigSource("b.zig", "const S = struct {"))
    with assert_raises(contains=SCIP_ZIG_SYNTAX + ": line 1 column 18: `{` is never closed (in b.zig)"):
        _ = zig_index_files(broken)
    var bad_path = List[ZigSource]()
    bad_path.append(ZigSource("../a.zig", "const a = 1;\n"))
    with assert_raises(contains=SCIP_ZIG_PATH):
        _ = index_zig_files(bad_path)


def test_no_files_no_indexes() raises:
    var none = List[ZigSource]()
    assert_equal(len(zig_index_files(none)), 0)
    assert_equal(
        zig_unresolved_report(List[ZigFileIndex]()),
        "file\treferences\tresolved\tunresolved\tunresolved share\tcomptime\tvalue\tinferred\texternal\tundeclared\n"
        + "total\t0\t0\t0\t-\t0\t0\t0\t0\t0\n",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
