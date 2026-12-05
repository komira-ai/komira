# =============================================================================
# test_import_chain_resolves.mojo -- a name reached through `@import` chains
#   and const aliases resolves to the definition in the file that makes it.
# =============================================================================
#
#   chain        `util.math.add`: a const holding an import, a `pub const`
#                in the imported file holding another import, then the
#                function there.
#   alias        `util.Point`, a const alias of `math.Point`, is a reference
#                to the alias; a member reached through it is the struct's.
#   typed        a field through a const of a declared type (`origin:
#                Point`), through a local of a `T{...}` value, and
#                `T{ .x = ... }`'s field, all resolve to the struct's field.
#   paths        `@import` from a subdirectory, with `..`, with `.` and an
#                empty segment, and a direct `@import("...").Name`.
#   external     `@import("std")`, a file that is not among the files and a
#                path above the root are external, and so is every member
#                reached through them.
#   order        each file's references come in the order their names
#                appear, with the ranges of their names, and a file with no
#                use of a name has none.
# =============================================================================

from std.testing import TestSuite, assert_equal

from scip_zig import (
    ZIG_UNRESOLVED_EXTERNAL,
    ZigFileIndex,
    ZigSource,
    zig_index_files,
    zig_unresolved_name,
)


def _refs(x: ZigFileIndex) -> String:
    """Each reference as `name symbol` or `name ? reason`, one per line."""
    var out = String()
    for i in range(len(x.references)):
        ref r = x.references[i]
        if r.unresolved == 0:
            out += r.name + " " + r.symbol + "\n"
        else:
            out += r.name + " ? " + zig_unresolved_name(r.unresolved) + "\n"
    return out^


def _sources() -> List[ZigSource]:
    var out = List[ZigSource]()
    out.append(
        ZigSource(
            "main.zig",
            "const std = @import(\"std\");\n"
            + "const util = @import(\"lib/util.zig\");\n"
            + "pub fn main() void {\n"
            + "    util.math.add(1, 2);\n"
            + "    const p = util.Point{ .x = 1 };\n"
            + "    _ = p.x;\n"
            + "    _ = util.origin.x;\n"
            + "    _ = util.shared.version;\n"
            + "    _ = @import(\"lib/math.zig\").Point;\n"
            + "    std.debug.print(\"\", .{});\n"
            + "}\n",
        )
    )
    out.append(
        ZigSource(
            "lib/util.zig",
            "pub const math = @import(\"math.zig\");\n"
            + "pub const Point = math.Point;\n"
            + "pub const origin: Point = .{ .x = 0 };\n"
            + "pub const shared = @import(\"../shared.zig\");\n"
            + "pub const same = @import(\".//math.zig\").add;\n"
            + "pub const gone = @import(\"missing.zig\").thing;\n"
            + "pub const above = @import(\"../../out.zig\").thing;\n",
        )
    )
    out.append(
        ZigSource(
            "lib/math.zig",
            "pub fn add(a: i32, b: i32) i32 {\n"
            + "    return a + b;\n"
            + "}\n"
            + "pub const Point = struct { x: i32 };\n",
        )
    )
    out.append(ZigSource("shared.zig", "pub const version = 1;\n"))
    return out^


def test_a_chain_of_imports_and_aliases_resolves() raises:
    var x = zig_index_files(_sources())
    assert_equal(len(x), 4)
    assert_equal(x[0].relative_path, "main.zig")
    assert_equal(
        _refs(x[0]),
        "util scip-zig . . . `main.zig`/util.\n"
        + "math scip-zig . . . lib/`util.zig`/math.\n"
        + "add scip-zig . . . lib/`math.zig`/add().\n"
        + "util scip-zig . . . `main.zig`/util.\n"
        + "Point scip-zig . . . lib/`util.zig`/Point.\n"
        + "x scip-zig . . . lib/`math.zig`/Point#x.\n"
        + "x scip-zig . . . lib/`math.zig`/Point#x.\n"
        + "util scip-zig . . . `main.zig`/util.\n"
        + "origin scip-zig . . . lib/`util.zig`/origin.\n"
        + "x scip-zig . . . lib/`math.zig`/Point#x.\n"
        + "util scip-zig . . . `main.zig`/util.\n"
        + "shared scip-zig . . . lib/`util.zig`/shared.\n"
        + "version scip-zig . . . `shared.zig`/version.\n"
        + "Point scip-zig . . . lib/`math.zig`/Point#\n"
        + "std scip-zig . . . `main.zig`/std.\n"
        + "debug ? external\n"
        + "print ? external\n",
    )


def test_the_imported_file_resolves_its_own_imports() raises:
    var x = zig_index_files(_sources())
    assert_equal(
        _refs(x[1]),
        "math scip-zig . . . lib/`util.zig`/math.\n"
        + "Point scip-zig . . . lib/`math.zig`/Point#\n"
        + "Point scip-zig . . . lib/`util.zig`/Point.\n"
        + "x ? inferred\n"
        + "add scip-zig . . . lib/`math.zig`/add().\n"
        + "thing ? external\n"
        + "thing ? external\n",
    )
    # Parameters, primitives and the definitions' own names are no references.
    assert_equal(len(x[2].references), 0)
    assert_equal(len(x[3].references), 0)


def test_references_carry_the_range_of_their_name() raises:
    var x = zig_index_files(_sources())
    ref r = x[0].references
    assert_equal(r[0].range, [Int32(3), 4, 8])
    assert_equal(r[1].range, [Int32(3), 9, 13])
    assert_equal(r[2].range, [Int32(3), 14, 17])
    assert_equal(r[2].symbol, "scip-zig . . . lib/`math.zig`/add().")
    assert_equal(r[2].unresolved, 0)
    assert_equal(r[16].name, "print")
    assert_equal(r[16].symbol, "")
    assert_equal(r[16].unresolved, ZIG_UNRESOLVED_EXTERNAL)
    assert_equal(r[16].range, [Int32(9), 14, 19])


def test_a_file_alone_has_its_imports_external() raises:
    var one = List[ZigSource]()
    one.append(_sources()[0].copy())
    var x = zig_index_files(one)
    assert_equal(x[0].references[0].symbol, "scip-zig . . . `main.zig`/util.")
    assert_equal(x[0].references[1].unresolved, ZIG_UNRESOLVED_EXTERNAL)
    assert_equal(x[0].references[2].unresolved, ZIG_UNRESOLVED_EXTERNAL)


def test_manager_and_package_name_the_symbols() raises:
    var x = zig_index_files(_sources(), "zig", "demo")
    assert_equal(x[0].references[2].symbol, "scip-zig zig demo . lib/`math.zig`/add().")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
