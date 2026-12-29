# =============================================================================
# test_comptime_name_goes_unresolved.mojo -- a name only evaluating the code
#   would resolve is unresolved, with the reason comptime, and never resolved
#   to a definition that happens to share its name.
# =============================================================================
#
#   generic      a member of a call of a function returning `type`
#                (`IntList.init`, `Pair(u8).a`), and a member of what such a
#                member returns, is comptime, though `init` is declared.
#   parameters   a member of a `type` or `anytype` parameter is comptime.
#   builtins     a member of `@field(...)`, `@Type(...)` or a local holding
#                one is comptime; `@This()` is not: inside the generic type
#                it stands for the type's members, so `self.items` resolves.
#   consts       a container-level const whose value is no chain of names
#                is comptime; the call of what is no function is comptime.
#   document     each comptime reference is an occurrence of the local
#                symbol `local unresolved_comptime`, which the document
#                describes once.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from scip_zig import (
    ZIG_UNRESOLVED_COMPTIME,
    ZigFileIndex,
    ZigSource,
    zig_file_document,
    zig_index_files,
    zig_unresolved_name,
)

comptime _SRC: String = (
    "fn List(comptime T: type) type {\n"
    "    return struct {\n"
    "        items: []T,\n"
    "        const Self = @This();\n"
    "        pub fn init() Self {\n"
    "            return .{ .items = &.{} };\n"
    "        }\n"
    "        pub fn len(self: Self) usize {\n"
    "            return self.items.len;\n"
    "        }\n"
    "    };\n"
    "}\n"
    "const IntList = List(u32);\n"
    "fn Pair(comptime A: type) type {\n"
    "    return struct { a: A };\n"
    "}\n"
    "const init = 0;\n"
    "const Sum = 1 + 2;\n"
    "pub fn use(comptime T: type, x: anytype) void {\n"
    "    const l = IntList.init();\n"
    "    _ = l.len();\n"
    "    _ = T.max;\n"
    "    _ = x.field;\n"
    "    _ = @field(l, \"items\").ptr;\n"
    "    _ = Pair(u8).a;\n"
    "    const C = @Type(.{ .Int = .{ .bits = 3 } });\n"
    "    _ = C.zero;\n"
    "    _ = Sum.x;\n"
    "    _ = init().y;\n"
    "}\n"
)


def _refs(x: ZigFileIndex) -> String:
    var out = String()
    for i in range(len(x.references)):
        ref r = x.references[i]
        if r.unresolved == 0:
            out += r.name + " " + r.symbol.replace("scip-zig . . . `c.zig`/", "") + "\n"
        else:
            out += r.name + " ? " + zig_unresolved_name(r.unresolved) + "\n"
    return out^


def _index() raises -> ZigFileIndex:
    var sources = List[ZigSource]()
    sources.append(ZigSource("c.zig", _SRC))
    return zig_index_files(sources)[0].copy()


def test_comptime_names_are_unresolved_comptime() raises:
    assert_equal(
        _refs(_index()),
        # Inside the generic type: `@This()` stands for its members.
        "Self List().Self.\n"
        + "items ? inferred\n"
        + "Self List().Self.\n"
        + "items List().items.\n"
        + "len ? value\n"
        + "List List().\n"
        + "IntList IntList.\n"
        + "init ? comptime\n"
        + "len ? comptime\n"
        + "max ? comptime\n"
        + "field ? comptime\n"
        + "ptr ? comptime\n"
        + "Pair Pair().\n"
        + "a ? comptime\n"
        + "Int ? inferred\n"
        + "bits ? inferred\n"
        + "zero ? comptime\n"
        + "Sum Sum.\n"
        + "x ? comptime\n"
        + "init init.\n"
        + "y ? comptime\n",
    )


def test_a_comptime_name_is_never_a_declared_name() raises:
    # `init` is declared twice (the generic type's and the file's), and the
    # one reached through IntList is neither.
    var x = _index()
    assert_equal(x.unresolved_count(ZIG_UNRESOLVED_COMPTIME), 9)
    for i in range(len(x.references)):
        ref r = x.references[i]
        if r.unresolved == ZIG_UNRESOLVED_COMPTIME:
            assert_equal(r.symbol, "")
        # Only the bare `init()` of line 29 resolves, to the file's const.
        if r.name == "init" and r.unresolved == 0:
            assert_equal(r.range[0], 28)
            assert_equal(r.symbol, "scip-zig . . . `c.zig`/init.")
        assert_false(r.symbol.endswith("List().init()."), r.symbol)


def test_the_document_names_the_comptime_reason() raises:
    var x = _index()
    var doc = zig_file_document(x)
    var defs = len(x.definitions)
    assert_equal(len(doc.occurrences), defs + len(x.references))
    # `init` of `IntList.init()` on line 20.
    var occ = doc.occurrences[defs + 7].copy()
    assert_equal(occ.symbol, "local unresolved_comptime")
    assert_equal(occ.symbol_roles, 0)
    assert_equal(occ.range, [Int32(19), 22, 26])
    var described = 0
    for i in range(len(doc.symbols)):
        if doc.symbols[i].symbol == "local unresolved_comptime":
            described += 1
            assert_equal(doc.symbols[i].display_name, "unresolved comptime")
            assert_equal(doc.symbols[i].kind, 0)
    assert_equal(described, 1)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
