//! Unit tests of sbom_check.zig: a document that names the closure, the
//! vendored libraries of the link inputs and the toolchain exactly passes;
//! one that leaves a package or a linked library out, adds one, repeats one,
//! names a library without a version or a SHA-256, lacks the toolchain, or is
//! not a CycloneDX 1.5 document of the program is refused with each finding
//! named; how a link input is mapped to a library; the import name of a
//! package file; the command line. The tool over a real program's `[sbom]`
//! is tests//functional/mojo_sbom.
const std = @import("std");
const S = @import("sbom_check.zig");
const t = std.testing;

const HEAD = "{\"bomFormat\":\"CycloneDX\",\"specVersion\":\"1.5\",\"version\":1," ++
    "\"metadata\":{\"component\":{\"type\":\"application\",\"bom-ref\":\"program:prog\",\"name\":\"prog\"}},";

const SHA = "37f5a379081b97adba3e1316017e09484d6c4ed6dc336d57fae6f0b7b27472fc";

fn pinned(comptime kind: []const u8, comptime name: []const u8) []const u8 {
    return "{\"type\":\"library\",\"bom-ref\":\"" ++ kind ++ ":" ++ name ++ "\",\"name\":\"" ++ name ++
        "\",\"version\":\"1.0\",\"hashes\":[{\"alg\":\"SHA-256\",\"content\":\"" ++ SHA ++ "\"}]}";
}

const TC = pinned("toolchain", "mojo-compiler");

/// A document with `components` and the toolchain's component last.
fn doc(comptime components: []const u8) []const u8 {
    return bare(components ++ (if (components.len > 0) "," else "") ++ TC);
}

/// A document with `components` only.
fn bare(comptime components: []const u8) []const u8 {
    return HEAD ++ "\"components\":[" ++ components ++ "]}\n";
}

fn lib(comptime name: []const u8) []const u8 {
    return "{\"type\":\"library\",\"bom-ref\":\"package:" ++ name ++ "\",\"name\":\"" ++ name ++ "\"}";
}

fn native(comptime name: []const u8) []const u8 {
    return pinned("native", name);
}

const VENDORS = [_]S.Vendor{
    .{ .package = "third_party/aws-lc", .library = "aws-lc" },
    .{ .package = "third_party/s2n-tls", .library = "s2n-tls" },
    .{ .package = "src/awslc", .library = "aws-lc" },
};

const AWSLC = "buck-out/v2/gen/komira/0123/third_party/aws-lc/__crypto_prefixed__/libcrypto_prefixed.pic.a";
const S2N = "buck-out/v2/gen/komira/0123/third_party/s2n-tls/__s2n_prefixed__/libs2n_prefixed.pic.a";

fn findings(text: []const u8, closure: []const []const u8) ![]const []const u8 {
    // The arena outlives the test: each test frees it through `deinit` below.
    return S.check(arena.allocator(), "prog", text, .{ .closure = closure });
}

fn linkFindings(text: []const u8, links: []const []const u8) ![]const []const u8 {
    return S.check(arena.allocator(), "prog", text, .{ .vendors = &VENDORS, .link_inputs = links });
}

var arena: std.heap.ArenaAllocator = undefined;

fn begin() void {
    arena = std.heap.ArenaAllocator.init(t.allocator);
}

fn end() void {
    arena.deinit();
}

fn expectFindings(want: []const []const u8, got: []const []const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

// ---- packages -----------------------------------------------------------------

test "a document naming every package of the closure once passes" {
    begin();
    defer end();
    const text = comptime doc(lib("a") ++ "," ++ lib("b") ++ "," ++ lib("c"));
    try expectFindings(&.{}, try findings(text, &.{ "c", "a", "b" }));
}

test "the closure may name a package twice; the document names it once" {
    begin();
    defer end();
    try expectFindings(&.{}, try findings(comptime doc(lib("a")), &.{ "a", "a" }));
}

test "a program with no packages and no C library passes with the toolchain alone" {
    begin();
    defer end();
    try expectFindings(&.{}, try findings(comptime doc(""), &.{}));
}

test "a package of the closure missing from the components is refused by name" {
    begin();
    defer end();
    try expectFindings(
        &.{"the package `b` of the closure is not a component"},
        try findings(comptime doc(lib("a")), &.{ "a", "b" }),
    );
}

test "every missing package is named, sorted, once" {
    begin();
    defer end();
    try expectFindings(&.{
        "the package `a` of the closure is not a component",
        "the package `z` of the closure is not a component",
    }, try findings(comptime doc(""), &.{ "z", "a", "z" }));
}

test "a component that is no package of the closure is refused by name" {
    begin();
    defer end();
    try expectFindings(
        &.{"the component `x` is not a package of the closure"},
        try findings(comptime doc(lib("a") ++ "," ++ lib("x")), &.{"a"}),
    );
}

test "a component listed twice is refused once" {
    begin();
    defer end();
    try expectFindings(
        &.{"the component `package:a` is listed twice"},
        try findings(comptime doc(lib("a") ++ "," ++ lib("a") ++ "," ++ lib("a")), &.{"a"}),
    );
}

test "repeats, then missing, then extra, each group sorted" {
    begin();
    defer end();
    const text = comptime doc(lib("y") ++ "," ++ lib("x") ++ "," ++ lib("y") ++ "," ++ lib("x"));
    try expectFindings(&.{
        "the component `package:x` is listed twice",
        "the component `package:y` is listed twice",
        "the package `a` of the closure is not a component",
        "the package `b` of the closure is not a component",
        "the component `x` is not a package of the closure",
        "the component `y` is not a package of the closure",
    }, try findings(text, &.{ "b", "a" }));
}

// ---- bom-ref and name -----------------------------------------------------------

test "a component with no bom-ref, or one that is not a string, is refused by its index" {
    begin();
    defer end();
    const text = comptime doc("{\"name\":\"a\"},{\"bom-ref\":7,\"name\":\"b\"}");
    try expectFindings(&.{ "component 0 has no bom-ref", "component 1 has no bom-ref" }, try findings(text, &.{}));
}

test "a component that is not an object has no bom-ref" {
    begin();
    defer end();
    try expectFindings(&.{"component 0 has no bom-ref"}, try findings(comptime doc("3"), &.{}));
}

test "a bom-ref of no known kind, an empty name after the kind and another toolchain are refused" {
    begin();
    defer end();
    const text = comptime doc("{\"bom-ref\":\"crate:a\",\"name\":\"a\"},{\"bom-ref\":\"package:\",\"name\":\"\"}," ++
        "{\"bom-ref\":\"toolchain:zig\",\"name\":\"zig\"}");
    try expectFindings(&.{
        "component 0: the bom-ref `crate:a` is no package:, native: or toolchain:mojo-compiler",
        "component 1: the bom-ref `package:` is no package:, native: or toolchain:mojo-compiler",
        "component 2: the bom-ref `toolchain:zig` is no package:, native: or toolchain:mojo-compiler",
    }, try findings(text, &.{}));
}

test "a component with no name, or a name that is not a string, is refused by its index" {
    begin();
    defer end();
    const text = comptime doc("{\"bom-ref\":\"package:a\"},{\"bom-ref\":\"package:b\",\"name\":7}");
    try expectFindings(&.{ "component 0 has no name", "component 1 has no name" }, try findings(text, &.{}));
}

test "a component whose name is not its bom-ref's is refused, and not counted" {
    begin();
    defer end();
    const text = comptime doc("{\"bom-ref\":\"package:a\",\"name\":\"b\"}");
    try expectFindings(&.{
        "component 0: the bom-ref `package:a` names `a`, its name is `b`",
        "the package `a` of the closure is not a component",
    }, try findings(text, &.{"a"}));
}

// ---- native libraries and the link inputs ---------------------------------------

test "each vendored library linked, named once with a version and a SHA-256, passes" {
    begin();
    defer end();
    const text = comptime doc(native("aws-lc") ++ "," ++ native("s2n-tls"));
    try expectFindings(&.{}, try linkFindings(text, &.{ S2N, AWSLC, AWSLC }));
}

test "a library linked but not a component is refused, naming it and its first input" {
    begin();
    defer end();
    const text = comptime doc(native("s2n-tls"));
    try expectFindings(
        &.{"the library `aws-lc` is linked (" ++ AWSLC ++ ") but is not a component"},
        try linkFindings(text, &.{ S2N, AWSLC, AWSLC }),
    );
}

test "a native component that no link input is of is refused" {
    begin();
    defer end();
    const text = comptime doc(native("aws-lc") ++ "," ++ native("zstd"));
    try expectFindings(
        &.{"the component `native:zstd` is not linked: no link input is of its packages"},
        try linkFindings(text, &.{AWSLC}),
    );
}

test "a program with no link input passes with no native component, and is refused one" {
    begin();
    defer end();
    try expectFindings(&.{}, try linkFindings(comptime doc(""), &.{}));
    try expectFindings(
        &.{"the component `native:aws-lc` is not linked: no link input is of its packages"},
        try linkFindings(comptime doc(native("aws-lc")), &.{}),
    );
}

test "flags and archives of first-party packages are no library" {
    begin();
    defer end();
    const links = [_][]const u8{ "-lm", "-Wl,--as-needed", "buck-out/v2/gen/komira/0123/src/fs/__komira_fs_posix__/libkomira_fs_posix.pic.a" };
    try expectFindings(&.{}, try linkFindings(comptime doc(""), &links));
}

test "an archive another package builds from a pinned archive is that library" {
    begin();
    defer end();
    const macos = "buck-out/v2/gen/komira/0123/src/awslc/__awslc_native_cxx__/libawslc.a";
    try expectFindings(&.{}, try linkFindings(comptime doc(native("aws-lc")), &.{macos}));
}

test "an archive of a third_party package that no vendor names is refused once, as unpinned" {
    begin();
    defer end();
    const lz4 = "buck-out/v2/gen/komira/0123/third_party/lz4/__lz4__/liblz4.pic.a";
    try expectFindings(
        &.{"the link input " ++ lz4 ++ " is of third_party/lz4, which no --vendor names: it has no pin"},
        try linkFindings(comptime doc(""), &.{ lz4, lz4 }),
    );
}

test "a link input of the komira cell is mapped to the library of the longest package it starts with" {
    begin();
    defer end();
    const a = arena.allocator();
    const vendors = [_]S.Vendor{
        .{ .package = "x", .library = "short" },
        .{ .package = "x/y", .library = "long" },
        .{ .package = "q/r/s/t", .library = "deep" },
        .{ .package = "/", .library = "empty" },
    };
    try t.expectEqualStrings("long", (try S.linkedLibrary(a, "gen/komira/h/x/y/lib.a", &vendors)).library);
    try t.expectEqualStrings("short", (try S.linkedLibrary(a, "gen/komira/h/x/z/lib.a", &vendors)).library);
    try t.expectEqualStrings("short", (try S.linkedLibrary(a, "komira/h/x/lib.a", &vendors)).library);
    // The longer package wins in either order.
    const reversed = [_]S.Vendor{ vendors[1], vendors[0] };
    try t.expectEqualStrings("long", (try S.linkedLibrary(a, "gen/komira/h/x/y/lib.a", &reversed)).library);
    // The package starts right after the cell and its configuration; segments match whole.
    try t.expect(try S.linkedLibrary(a, "gen/komira/h/w/x/y/lib.a", &vendors) == .other);
    try t.expect(try S.linkedLibrary(a, "gen/komira/h/xy/lib.a", &vendors) == .other);
    // A package is never the file itself, and a package longer than the path never matches.
    try t.expect(try S.linkedLibrary(a, "gen/komira/h/x", &vendors) == .other);
    try t.expect(try S.linkedLibrary(a, "gen/komira/h/q/r/s", &vendors) == .other);
    // Not of the komira cell: another cell, nothing after the cell, a flag, nothing.
    try t.expect(try S.linkedLibrary(a, "gen/tests/h/x/y/lib.a", &vendors) == .other);
    try t.expect(try S.linkedLibrary(a, "gen/tests/h/third_party/zlib/libz.a", &vendors) == .other);
    try t.expect(try S.linkedLibrary(a, "gen/komira/h", &vendors) == .other);
    try t.expect(try S.linkedLibrary(a, "", &vendors) == .other);
    try t.expect(try S.linkedLibrary(a, "-lc++", &vendors) == .other);
    // `third_party` with only the file after it names no package.
    try t.expect(try S.linkedLibrary(a, "gen/komira/h/third_party/lib.a", &vendors) == .other);
    try t.expectEqualStrings("third_party/zlib", (try S.linkedLibrary(a, "gen/komira/h/third_party/zlib/libz.a", &vendors)).unpinned);
}

// ---- version and hash -----------------------------------------------------------

test "a native or toolchain component with no version is refused; a package needs none" {
    begin();
    defer end();
    const text = comptime bare("{\"bom-ref\":\"native:aws-lc\",\"name\":\"aws-lc\",\"hashes\":[{\"alg\":\"SHA-256\",\"content\":\"" ++ SHA ++ "\"}]}," ++
        "{\"bom-ref\":\"native:s2n-tls\",\"name\":\"s2n-tls\",\"version\":\"\",\"hashes\":[{\"alg\":\"SHA-256\",\"content\":\"" ++ SHA ++ "\"}]}," ++
        "{\"bom-ref\":\"toolchain:mojo-compiler\",\"name\":\"mojo-compiler\",\"version\":1,\"hashes\":[{\"alg\":\"SHA-256\",\"content\":\"" ++ SHA ++ "\"}]}," ++
        lib("a"));
    try expectFindings(&.{
        "the component `native:aws-lc` has no version",
        "the component `native:s2n-tls` has no version",
        "the component `toolchain:mojo-compiler` has no version",
    }, try S.check(arena.allocator(), "prog", text, .{ .closure = &.{"a"}, .vendors = &VENDORS, .link_inputs = &.{ AWSLC, S2N } }));
}

fn hashed(comptime name: []const u8, comptime hashes: []const u8) []const u8 {
    return "{\"bom-ref\":\"native:" ++ name ++ "\",\"name\":\"" ++ name ++ "\",\"version\":\"1\"" ++ hashes ++ "}";
}

test "a component is refused unless one of its hashes is a SHA-256 of 64 lowercase hex digits" {
    begin();
    defer end();
    var vendors: [9]S.Vendor = undefined;
    var links: [9][]const u8 = undefined;
    for ("abcdefghi", 0..) |c, n| {
        const name = try std.fmt.allocPrint(arena.allocator(), "{c}", .{c});
        vendors[n] = .{ .package = name, .library = name };
        links[n] = try std.fmt.allocPrint(arena.allocator(), "gen/komira/h/{c}/l.a", .{c});
    }
    const upper = "37F5A379081B97ADBA3E1316017E09484D6C4ED6DC336D57FAE6F0B7B27472FC";
    const text = comptime doc(hashed("a", "") ++ "," ++
        hashed("b", ",\"hashes\":{}") ++ "," ++
        hashed("c", ",\"hashes\":[{\"alg\":\"SHA-1\",\"content\":\"" ++ SHA ++ "\"}]") ++ "," ++
        hashed("d", ",\"hashes\":[{\"alg\":\"SHA-256\",\"content\":\"" ++ SHA[0..63] ++ "\"}]") ++ "," ++
        hashed("e", ",\"hashes\":[{\"alg\":\"SHA-256\",\"content\":\"" ++ upper ++ "\"}]") ++ "," ++
        hashed("f", ",\"hashes\":[{\"alg\":\"SHA-256\",\"content\":\"" ++ SHA[0..63] ++ "g\"}]") ++ "," ++
        hashed("g", ",\"hashes\":[{\"alg\":\"SHA-256\",\"content\":7}]") ++ "," ++
        hashed("h", ",\"hashes\":[{\"alg\":\"SHA-1\",\"content\":\"x\"},{\"alg\":\"SHA-256\",\"content\":\"" ++ SHA ++ "\"}]") ++ "," ++
        hashed("i", ",\"hashes\":[3]"));
    try expectFindings(&.{
        "the component `native:a` has no SHA-256 hash",
        "the component `native:b` has no SHA-256 hash",
        "the component `native:c` has no SHA-256 hash",
        "the component `native:d` has no SHA-256 hash",
        "the component `native:e` has no SHA-256 hash",
        "the component `native:f` has no SHA-256 hash",
        "the component `native:g` has no SHA-256 hash",
        "the component `native:i` has no SHA-256 hash",
    }, try S.check(arena.allocator(), "prog", text, .{ .vendors = &vendors, .link_inputs = &links }));
}

test "a document without the toolchain's component is refused" {
    begin();
    defer end();
    try expectFindings(&.{"the component `toolchain:mojo-compiler` is missing"}, try findings(comptime bare(lib("a")), &.{"a"}));
}

test "every group of findings comes in its order" {
    begin();
    defer end();
    const lz4 = "gen/komira/h/third_party/lz4/liblz4.a";
    const text = comptime bare(lib("a") ++ "," ++ lib("a") ++ "," ++ lib("x") ++ "," ++ native("zstd") ++ "," ++
        "{\"bom-ref\":\"native:s2n-tls\",\"name\":\"s2n-tls\"}");
    try expectFindings(&.{
        "the component `package:a` is listed twice",
        "the package `b` of the closure is not a component",
        "the component `x` is not a package of the closure",
        "the library `aws-lc` is linked (" ++ AWSLC ++ ") but is not a component",
        "the component `native:zstd` is not linked: no link input is of its packages",
        "the link input " ++ lz4 ++ " is of third_party/lz4, which no --vendor names: it has no pin",
        "the component `native:s2n-tls` has no version",
        "the component `native:s2n-tls` has no SHA-256 hash",
        "the component `toolchain:mojo-compiler` is missing",
    }, try S.check(arena.allocator(), "prog", text, .{ .closure = &.{ "a", "b" }, .vendors = &VENDORS, .link_inputs = &.{ AWSLC, S2N, lz4 } }));
}

// ---- the document's shape -------------------------------------------------------

test "text that is not JSON is refused" {
    begin();
    defer end();
    const got = try findings("{not json", &.{});
    try t.expectEqual(@as(usize, 1), got.len);
    try t.expect(std.mem.startsWith(u8, got[0], "not JSON: "));
}

test "a document whose top level is not an object is refused" {
    begin();
    defer end();
    try expectFindings(&.{"not a CycloneDX document: the top level is not an object"}, try findings("[1]", &.{}));
}

test "another format, another spec version and another program are each refused" {
    begin();
    defer end();
    const text = "{\"bomFormat\":\"SPDX\",\"specVersion\":\"1.4\",\"version\":1," ++
        "\"metadata\":{\"component\":{\"type\":\"application\",\"name\":\"other\"}},\"components\":[" ++ TC ++ "]}";
    try expectFindings(&.{
        "bomFormat is not \"CycloneDX\"",
        "specVersion is not \"1.5\"",
        "metadata.component.name is not \"prog\"",
    }, try findings(text, &.{}));
}

test "a document with no metadata names no program" {
    begin();
    defer end();
    const text = "{\"bomFormat\":\"CycloneDX\",\"specVersion\":\"1.5\",\"components\":[" ++ TC ++ "]}";
    try expectFindings(&.{"metadata.component.name is not \"prog\""}, try findings(text, &.{}));
}

test "metadata with no component, and a format that is not a string, are refused" {
    begin();
    defer end();
    const text = "{\"bomFormat\":1,\"specVersion\":\"1.5\",\"metadata\":{},\"components\":[" ++ TC ++ "]}";
    try expectFindings(&.{ "bomFormat is not \"CycloneDX\"", "metadata.component.name is not \"prog\"" }, try findings(text, &.{}));
}

test "a document with no components is refused, and the missing packages are not listed" {
    begin();
    defer end();
    try expectFindings(&.{"components is missing"}, try findings(HEAD[0 .. HEAD.len - 1] ++ "}", &.{"a"}));
}

test "components that are not a list are refused" {
    begin();
    defer end();
    try expectFindings(&.{"components is not a list"}, try findings(HEAD ++ "\"components\":{}}", &.{"a"}));
}

// ---- package files and the command line -------------------------------------------

test "the import name of a package file is its name without .mojoc" {
    try t.expectEqualStrings("json", S.importName("buck-out/v2/gen/komira/x/src/json/__json__/pkg/json.mojoc").?);
    try t.expectEqualStrings("a", S.importName("a.mojoc").?);
    try t.expect(S.importName("pkg/.mojoc") == null);
    try t.expect(S.importName("pkg/json.mojopkg") == null);
    try t.expect(S.importName("") == null);
}

fn parse(argv: []const []const u8, err: *S.ArgsError) !?S.Args {
    return S.parseArgs(arena.allocator(), argv, err);
}

test "the command line names the program, the document, the output, the closure, the vendors and the link inputs" {
    begin();
    defer end();
    var err = S.ArgsError{ .message = "" };
    const args = (try parse(&.{
        "--pkg=x/a.mojoc",
        "--program",
        "prog",
        "--sbom",
        "in.json",
        "--vendor=third_party/a=liba",
        "--link-input=-lm",
        "--pkg=y/b.mojoc",
        "--out",
        "out.json",
        "--link-input=g/a/l.a",
        "--vendor=src/x=liba",
    }, &err)).?;
    try t.expectEqualStrings("prog", args.program);
    try t.expectEqualStrings("in.json", args.sbom);
    try t.expectEqualStrings("out.json", args.out);
    try t.expectEqual(@as(usize, 2), args.in.closure.len);
    try t.expectEqualStrings("a", args.in.closure[0]);
    try t.expectEqualStrings("b", args.in.closure[1]);
    try t.expectEqual(@as(usize, 2), args.in.vendors.len);
    try t.expectEqualStrings("third_party/a", args.in.vendors[0].package);
    try t.expectEqualStrings("liba", args.in.vendors[0].library);
    try t.expectEqualStrings("src/x", args.in.vendors[1].package);
    try t.expectEqual(@as(usize, 2), args.in.link_inputs.len);
    try t.expectEqualStrings("-lm", args.in.link_inputs[0]);
    try t.expectEqualStrings("g/a/l.a", args.in.link_inputs[1]);
}

test "a closure package that is not a .mojoc file is refused" {
    begin();
    defer end();
    var err = S.ArgsError{ .message = "" };
    try t.expect((try parse(&.{ "--program", "p", "--sbom", "i", "--out", "o", "--pkg=lib/a.so" }, &err)) == null);
    try t.expectEqualStrings("--pkg=lib/a.so is not a .mojoc package file", err.message);
}

test "a vendor that is not <package>=<library> is refused" {
    begin();
    defer end();
    var err = S.ArgsError{ .message = "" };
    for ([_][]const u8{ "--vendor=third_party/a", "--vendor==a", "--vendor=third_party/a=" }) |bad| {
        try t.expect((try parse(&.{ "--program", "p", "--sbom", "i", "--out", "o", bad }, &err)) == null);
        const want = try std.fmt.allocPrint(arena.allocator(), "{s} is not <package>=<library>", .{bad});
        try t.expectEqualStrings(want, err.message);
    }
}

test "an unknown argument, a flag with no value and a missing flag are refused" {
    begin();
    defer end();
    var err = S.ArgsError{ .message = "" };
    try t.expect((try parse(&.{"--pkg"}, &err)) == null);
    try t.expectEqualStrings("unknown argument --pkg", err.message);
    try t.expect((try parse(&.{ "--program", "p", "--sbom" }, &err)) == null);
    try t.expectEqualStrings("--sbom needs a value", err.message);
    try t.expect((try parse(&.{ "--program", "p", "--sbom", "i" }, &err)) == null);
    try t.expectEqualStrings(S.USAGE, err.message);
    try t.expect((try parse(&.{}, &err)) == null);
}
