//! Unit tests of sbom_check.zig: a document that names the closure exactly
//! passes; one that leaves a package out, adds one, repeats one, or is not a
//! CycloneDX 1.5 document of the program is refused with each finding named;
//! the import name of a package file; the command line. The tool over a real
//! program's `[sbom]` is tests//functional/mojo_sbom.
const std = @import("std");
const S = @import("sbom_check.zig");
const t = std.testing;

const HEAD = "{\"bomFormat\":\"CycloneDX\",\"specVersion\":\"1.5\",\"version\":1," ++
    "\"metadata\":{\"component\":{\"type\":\"application\",\"bom-ref\":\"program:prog\",\"name\":\"prog\"}},";

fn doc(comptime components: []const u8) []const u8 {
    return HEAD ++ "\"components\":[" ++ components ++ "]}\n";
}

fn lib(comptime name: []const u8) []const u8 {
    return "{\"type\":\"library\",\"bom-ref\":\"package:" ++ name ++ "\",\"name\":\"" ++ name ++ "\"}";
}

fn findings(text: []const u8, closure: []const []const u8) ![]const []const u8 {
    // The arena outlives the test: each test frees it through `deinit` below.
    return S.check(arena.allocator(), "prog", text, closure);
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

test "a program with no packages passes with no components" {
    begin();
    defer end();
    try expectFindings(&.{}, try findings(comptime doc(""), &.{}));
}

test "a package of the closure missing from the components is refused by name" {
    begin();
    defer end();
    const text = comptime doc(lib("a") ++ "," ++ lib("c"));
    try expectFindings(&.{"the package `b` of the closure is not a component"}, try findings(text, &.{ "a", "b", "c" }));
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
    const text = comptime doc(lib("a") ++ "," ++ lib("unused"));
    try expectFindings(&.{"the component `unused` is not a package of the closure"}, try findings(text, &.{"a"}));
}

test "a component listed twice is refused once" {
    begin();
    defer end();
    const text = comptime doc(lib("a") ++ "," ++ lib("a") ++ "," ++ lib("a"));
    try expectFindings(&.{"the component `a` is listed twice"}, try findings(text, &.{"a"}));
}

test "repeats, then missing, then extra, each group sorted" {
    begin();
    defer end();
    const text = comptime doc(lib("y") ++ "," ++ lib("x") ++ "," ++ lib("x") ++ "," ++ lib("k"));
    try expectFindings(&.{
        "the component `x` is listed twice",
        "the package `b` of the closure is not a component",
        "the component `x` is not a package of the closure",
        "the component `y` is not a package of the closure",
    }, try findings(text, &.{ "k", "b" }));
}

test "a component with no name, or a name that is not a string, is refused by its index" {
    begin();
    defer end();
    const text = comptime doc("{\"type\":\"library\"}," ++ "{\"name\":7}," ++ lib("a"));
    try expectFindings(&.{ "component 0 has no name", "component 1 has no name" }, try findings(text, &.{"a"}));
}

test "a component that is not an object has no name" {
    begin();
    defer end();
    try expectFindings(&.{"component 0 has no name"}, try findings(comptime doc("\"a\""), &.{}));
}

test "text that is not JSON is refused" {
    begin();
    defer end();
    try expectFindings(&.{"not JSON: SyntaxError"}, try findings("{x}", &.{}));
}

test "a document whose top level is not an object is refused" {
    begin();
    defer end();
    try expectFindings(&.{"not a CycloneDX document: the top level is not an object"}, try findings("[]", &.{}));
}

test "another format, another spec version and another program are each refused" {
    begin();
    defer end();
    const text = "{\"bomFormat\":\"SPDX\",\"specVersion\":\"1.4\"," ++
        "\"metadata\":{\"component\":{\"name\":\"other\"}},\"components\":[]}";
    try expectFindings(&.{
        "bomFormat is not \"CycloneDX\"",
        "specVersion is not \"1.5\"",
        "metadata.component.name is not \"prog\"",
    }, try findings(text, &.{}));
}

test "a document with no metadata names no program" {
    begin();
    defer end();
    const text = "{\"bomFormat\":\"CycloneDX\",\"specVersion\":\"1.5\",\"components\":[]}";
    try expectFindings(&.{"metadata.component.name is not \"prog\""}, try findings(text, &.{}));
}

test "metadata with no component, and a format that is not a string, are refused" {
    begin();
    defer end();
    const text = "{\"bomFormat\":1,\"specVersion\":\"1.5\",\"metadata\":{},\"components\":[]}";
    try expectFindings(&.{ "bomFormat is not \"CycloneDX\"", "metadata.component.name is not \"prog\"" }, try findings(text, &.{}));
}

test "a document with no components is refused, and the missing packages are not listed" {
    begin();
    defer end();
    try expectFindings(&.{"components is missing"}, try findings(HEAD ++ "\"x\":0}", &.{"a"}));
}

test "components that are not a list are refused" {
    begin();
    defer end();
    try expectFindings(&.{"components is not a list"}, try findings(HEAD ++ "\"components\":{}}", &.{"a"}));
}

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

test "the command line names the program, the document, the output and the closure" {
    begin();
    defer end();
    var err = S.ArgsError{ .message = "" };
    const args = (try parse(&.{ "--pkg=x/a.mojoc", "--program", "prog", "--sbom", "in.json", "--pkg=y/b.mojoc", "--out", "out.json" }, &err)).?;
    try t.expectEqualStrings("prog", args.program);
    try t.expectEqualStrings("in.json", args.sbom);
    try t.expectEqualStrings("out.json", args.out);
    try t.expectEqual(@as(usize, 2), args.closure.len);
    try t.expectEqualStrings("a", args.closure[0]);
    try t.expectEqualStrings("b", args.closure[1]);
}

test "a closure package that is not a .mojoc file is refused" {
    begin();
    defer end();
    var err = S.ArgsError{ .message = "" };
    try t.expect((try parse(&.{ "--program", "p", "--sbom", "i", "--out", "o", "--pkg=lib/a.so" }, &err)) == null);
    try t.expectEqualStrings("--pkg=lib/a.so is not a .mojoc package file", err.message);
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
    try t.expectEqualStrings("usage: sbom_check --program <name> --sbom <in> --out <out> [--pkg=<path>]...", err.message);
    try t.expect((try parse(&.{}, &err)) == null);
}
