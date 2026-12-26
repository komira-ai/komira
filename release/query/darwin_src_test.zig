//! The cases of darwin_src (darwin_src.zig). The fixture testdata/libraries.json is the output of
//!
//!   buildrules uquery 'kind("mojo_library|gated|shared|system|native|cxx_library", komira//src/...)' --json
//!
//! over a graph store made from `buck2 uquery --output-all-attributes --json //...`, cut to the
//! library of each kind darwin_src.bzl names (DARWIN_SRC_ONE_OF_EACH), the two per-CPU-level links
//! of libkomira and one conformance test, which DARWIN_SRC_EXCLUDED leaves out. The files the list
//! prints are the names of the files committed under release/darwin_src for those libraries, which
//! release/darwin_src.bxl's guard holds equal to what `generate` writes. The texts of the guard
//! are those `darwin_src_cases` (release/darwin_src.bzl) asserts.
const std = @import("std");
const t = std.testing;
const tk = @import("twinkit");
const ds = @import("darwin_src.zig");
const Owning = @import("testkit").Owning;

const LIBRARIES = @embedFile("testdata/libraries.json");

const KINDS = "mojo_library|gated|shared|system|native|cxx_library";
const REGENERATE = "out=$(./buck2 bxl komira//release/darwin_src.bxl:generate) && [ -d \"$out\" ] && [ \"$out\" != / ] && git rm -rqf --ignore-unmatch release/darwin_src && git clean -fdq -- release/darwin_src && cp -rL --no-preserve=mode \"$out\"/. release/ && git add release/darwin_src";

const SCOPE_ROW = "scope\tkomira//src/...\n";
const KINDS_ROW = "kinds\t" ++ KINDS ++ "\n";
const PATH_ROW = "path\trelease/darwin_src\n";
const REGENERATE_ROW = "regenerate\t" ++ REGENERATE ++ "\n";
const EXCLUDED_ROWS =
    "excluded\tkomira//src/so:libkomira_x86_64_v2\tkomira-limit:isa-variants-linux-x86-64: a per-CPU-level link of libkomira, x86-64 machine code no other platform builds\n" ++
    "excluded\tkomira//src/so:libkomira_x86_64_v3\tkomira-limit:isa-variants-linux-x86-64: a per-CPU-level link of libkomira, x86-64 machine code no other platform builds\n" ++
    "excluded\tkomira//src/tests/conformance/komira_http_conformance:komira_http_conformance\tkomira-limit:h2spec-linux-x86-64: runs h2spec, whose release has amd64 builds only\n";
const ONE_OF_EACH_ROWS =
    "one_of_each\t_c_shared_lib\tkomira//src/udf_python:komira_udf_python\n" ++
    "one_of_each\t_native_shared_library\tkomira//src/async_rt:komira_async_native\n" ++
    "one_of_each\tcxx_library\tkomira//src/async_rt:komira_async_posix\n" ++
    "one_of_each\tmojo_gated_lib_rule\tkomira//src/atomic_alias:lib\n" ++
    "one_of_each\tmojo_library_rule\tkomira//src/agg:agg\n" ++
    "one_of_each\tmojo_shared_lib_rule\tkomira//src/so:libkomira\n" ++
    "one_of_each\tmojo_system_lib_rule\tkomira//src/compression:syslib_bzip2\n" ++
    "one_of_each\tnative_archive\tkomira//src/awslc:awslc_native_archive\n" ++
    "one_of_each\tnative_library_rule\tkomira//src/awslc:awslc_native\n";
const DATA = SCOPE_ROW ++ KINDS_ROW ++ PATH_ROW ++ REGENERATE_ROW ++ EXCLUDED_ROWS ++ ONE_OF_EACH_ROWS;

/// The lines the list prints for the fixture: the committed files, less `release/`.
const LISTED = [_][]const u8{
    "darwin_src/komira/src/agg:agg",
    "darwin_src/komira/src/async_rt:komira_async_native",
    "darwin_src/komira/src/async_rt:komira_async_posix",
    "darwin_src/komira/src/atomic_alias:lib",
    "darwin_src/komira/src/awslc:awslc_native",
    "darwin_src/komira/src/awslc:awslc_native_archive",
    "darwin_src/komira/src/compression:syslib_bzip2",
    "darwin_src/komira/src/so:libkomira",
    "darwin_src/komira/src/udf_python:komira_udf_python",
};
const LISTING = blk: {
    var s: []const u8 = "";
    for (LISTED) |l| s = s ++ l ++ "\n";
    break :blk s;
};

const World = struct {
    arena: std.heap.ArenaAllocator,
    tmp: std.testing.TmpDir,

    fn init() World {
        return .{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{ .iterate = true }) };
    }
    fn deinit(w: *World) void {
        w.tmp.cleanup();
        w.arena.deinit();
    }
    fn ctx(w: *World, data: []const u8, libraries: []const u8) !tk.Ctx {
        const a = w.arena.allocator();
        const inputs = try a.alloc(tk.Input, 1);
        inputs[0] = .{ .name = ds.LIBRARIES, .text = libraries };
        return .{ .a = a, .dir = w.tmp.dir, .data = (try tk.Data.parse(a, data)).?, .inputs = inputs };
    }
    fn write(w: *World, path: []const u8) !void {
        if (std.fs.path.dirname(path)) |d| try w.tmp.dir.makePath(d);
        try w.tmp.dir.writeFile(.{ .sub_path = path, .data = "" });
    }
    /// The committed tree of the fixture: a file under release/ for each line of LISTING.
    fn tree(w: *World) !void {
        for (LISTED) |l| try w.write(try std.fmt.allocPrint(w.arena.allocator(), "release/{s}", .{l}));
    }
    fn accepted(w: *World, data: []const u8, libraries: []const u8) ![]const u8 {
        var c = try w.ctx(data, libraries);
        return switch (try ds.twin.answer(&c)) {
            .accepted => |s| s,
            .refused => error.TestExpectedAccepted,
        };
    }
    fn refused(w: *World, data: []const u8, libraries: []const u8) ![]const u8 {
        var c = try w.ctx(data, libraries);
        return switch (try ds.twin.answer(&c)) {
            .refused => |s| s,
            .accepted => error.TestExpectedRefusal,
        };
    }
};

test "the list prints the committed file of each library of the query, less the excluded, relative to release/" {
    var w = World.init();
    defer w.deinit();
    try t.expectEqualStrings(LISTING, try w.accepted(DATA, LIBRARIES));
}

test "the list is the same in whatever order the query gives the libraries" {
    var w = World.init();
    defer w.deinit();
    try t.expectEqualStrings(LISTING, try w.accepted(DATA, "[\"komira//src/so:libkomira\", \"komira//src/agg:agg\", \"komira//src/awslc:awslc_native_archive\", \"komira//src/so:libkomira_x86_64_v2\", \"komira//src/awslc:awslc_native\", \"komira//src/async_rt:komira_async_native\", \"komira//src/async_rt:komira_async_posix\", \"komira//src/atomic_alias:lib\", \"komira//src/compression:syslib_bzip2\", \"komira//src/udf_python:komira_udf_python\"]"));
}

test "the query is kind(<kinds>, <scope>) over the cell, printing labels" {
    var w = World.init();
    defer w.deinit();
    const a = w.arena.allocator();
    try w.tmp.dir.writeFile(.{ .sub_path = "data.tsv", .data = DATA });
    var out = std.Io.Writer.Allocating.init(a);
    var err = std.Io.Writer.Allocating.init(a);
    const code = try tk.run(a, w.tmp.dir, ds.twin, &.{ "queries", "--data", "data.tsv" }, &out.writer, &err.writer);
    try t.expectEqual(@as(u8, tk.EXIT_OK), code);
    try t.expectEqualStrings("libraries\tkomira\t\tkind(\"mojo_library|gated|shared|system|native|cxx_library\", komira//src/...)\n", out.written());
    try t.expectEqualStrings("", err.written());
}

test "the command writes the list as files under the directory --out names" {
    var w = World.init();
    defer w.deinit();
    const a = w.arena.allocator();
    try w.tmp.dir.writeFile(.{ .sub_path = "data.tsv", .data = DATA });
    try w.tmp.dir.writeFile(.{ .sub_path = "libraries.json", .data = LIBRARIES });
    var out = std.Io.Writer.Allocating.init(a);
    var err = std.Io.Writer.Allocating.init(a);
    const code = try tk.run(a, w.tmp.dir, ds.twin, &.{ "answer", "--data", "data.tsv", "--query", "libraries=libraries.json", "--out", "gen" }, &out.writer, &err.writer);
    try t.expectEqual(@as(u8, tk.EXIT_OK), code);
    try t.expectEqualStrings(LISTING, out.written());
    var c = try w.ctx(DATA, LIBRARIES);
    const written = try c.files("gen");
    try t.expectEqual(LISTED.len, written.len);
    try t.expectEqualStrings("gen/darwin_src/komira/src/agg:agg", written[0]);
}

test "a path that does not start with release/ is printed whole" {
    var w = World.init();
    defer w.deinit();
    const data = SCOPE_ROW ++ KINDS_ROW ++ "path\tgen/darwin_src\n" ++ REGENERATE_ROW;
    try t.expectEqualStrings("gen/darwin_src/komira/src/agg:agg\n", try w.accepted(data, "[\"komira//src/agg:agg\"]"));
}

test "a query that lists no library, or only excluded ones, is refused with the failure generate ends in" {
    var w = World.init();
    defer w.deinit();
    const want = "darwin_src: the query mojo_library|gated|shared|system|native|cxx_library over komira//src/... lists no library to write";
    try t.expectEqualStrings(want, try w.refused(DATA, "[]"));
    try t.expectEqualStrings(want, try w.refused(DATA, "[\"komira//src/so:libkomira_x86_64_v2\"]"));
}

test "a label with no cell, an excluded row with no reason field and a missing key are bad input, named" {
    var w = World.init();
    defer w.deinit();
    var c = try w.ctx(DATA, "[\"src/agg:agg\"]");
    try t.expectError(error.BadInput, ds.twin.answer(&c));
    try t.expectEqualStrings("the label `src/agg:agg` names no cell (`<cell>//<package>:<name>`)", c.why);

    c = try w.ctx(SCOPE_ROW ++ KINDS_ROW ++ PATH_ROW ++ REGENERATE_ROW ++ "excluded\tkomira//a:a\n", LIBRARIES);
    try t.expectError(error.BadInput, ds.twin.answer(&c));
    try t.expectEqualStrings("an `excluded` row of the data is not `<label><TAB><reason>`", c.why);

    c = try w.ctx(KINDS_ROW ++ PATH_ROW ++ REGENERATE_ROW, LIBRARIES);
    try t.expectError(error.BadInput, ds.twin.answer(&c));
    try t.expectEqualStrings("the data holds 0 `scope` rows, not one", c.why);
    try t.expectError(error.BadInput, ds.twin.queries(&c));

    c = try w.ctx(DATA, "{");
    try t.expectError(error.BadInput, ds.twin.answer(&c));
    try t.expectEqualStrings("the query libraries is not JSON", c.why);
}

// ---- the guard: the cases of darwin_src_cases (release/darwin_src.bzl) -----------------------------------

const LIBS = [_][]const u8{ "komira//src/a:a", "komira//src/b:lib", "komira//src/x:x" };
const EXCL = [_]ds.Excluded{.{ .label = "komira//src/x:x", .why = "x is Linux only" }};
const CURRENT = [_][]const u8{ "release/darwin_src/komira/src/a:a", "release/darwin_src/komira/src/b:lib" };
const PRE = "the macOS list of the //src libraries (//release:darwin_src_libs, release/darwin_src/) is out of date: ";
const POST = ". Write every file from the graph: " ++ REGENERATE;

fn table(excluded: []const ds.Excluded) ds.Table {
    return .{ .scope = "komira//src/...", .kinds = KINDS, .path = "release/darwin_src", .regenerate = REGENERATE, .excluded = excluded };
}

fn findingsOf(w: *World, libs: []const []const u8, have: []const []const u8, excluded: []const ds.Excluded) ![]const u8 {
    var c = try w.ctx("", "[]");
    return ds.findings(&c, table(excluded), libs, have);
}

fn expectFindings(want: []const u8, libs: []const []const u8, have: []const []const u8, excluded: []const ds.Excluded) !void {
    var w = World.init();
    defer w.deinit();
    try t.expectEqualStrings(want, try findingsOf(&w, libs, have, excluded));
}

test "the files of the libraries are one per library that is not excluded, sorted" {
    var w = World.init();
    defer w.deinit();
    var c = try w.ctx("", "[]");
    const got = try ds.files(&c, table(&EXCL), &LIBS);
    try t.expectEqual(@as(usize, 2), got.len);
    try t.expectEqualStrings(CURRENT[0], got[0]);
    try t.expectEqualStrings(CURRENT[1], got[1]);
}

test "a current tree has no finding, in whatever order the libraries and files come" {
    try expectFindings("", &LIBS, &CURRENT, &EXCL);
    try expectFindings("", &.{ LIBS[2], LIBS[1], LIBS[0] }, &.{ CURRENT[1], CURRENT[0] }, &EXCL);
    try expectFindings("", &.{}, &.{}, &.{});
}

test "a library with no file is named as one to add" {
    try expectFindings(PRE ++ "1 library target(s) of komira//src/... have no file (first 1), add each as an empty file: release/darwin_src/komira/src/new:new" ++ POST, &(LIBS ++ [_][]const u8{"komira//src/new:new"}), &CURRENT, &EXCL);
}

test "a file whose library is gone, is excluded or names no label is named as one to delete" {
    const gone = "release/darwin_src/komira/src/gone:gone";
    try expectFindings(PRE ++ "1 file(s) name no library of the list (first 1), delete each: " ++ gone ++ POST, &LIBS, &(CURRENT ++ [_][]const u8{gone}), &EXCL);
    const excluded = "release/darwin_src/komira/src/x:x";
    try expectFindings(PRE ++ "1 file(s) name no library of the list (first 1), delete each: " ++ excluded ++ POST, &LIBS, &(CURRENT ++ [_][]const u8{excluded}), &EXCL);
    const no_label = "release/darwin_src/komira/src/a_a";
    try expectFindings(PRE ++ "1 file(s) name no library of the list (first 1), delete each: " ++ no_label ++ POST, &LIBS, &(CURRENT ++ [_][]const u8{no_label}), &EXCL);
}

test "an excluded row that names no library, and one with a blank reason, are named" {
    try expectFindings(PRE ++ "DARWIN_SRC_EXCLUDED (release/darwin_src.bzl) names 1 target(s) that are no library of komira//src/... (delete each row): komira//src/gone:gone" ++ POST, &LIBS, &CURRENT, &(EXCL ++ [_]ds.Excluded{.{ .label = "komira//src/gone:gone", .why = "gone is Linux only" }}));
    try expectFindings(PRE ++ "DARWIN_SRC_EXCLUDED (release/darwin_src.bzl) gives no reason for 1 target(s) (name the limit or the issue that keeps each out): komira//src/x:x" ++ POST, &LIBS, &CURRENT, &.{.{ .label = "komira//src/x:x", .why = " \t" }});
}

test "the rows that name no library, or give no reason, are named in label order" {
    const rows = [_]ds.Excluded{
        .{ .label = "komira//src/z:z", .why = "" },
        .{ .label = "komira//src/y:y", .why = "y" },
        .{ .label = "komira//src/x:x", .why = "x" },
    };
    try expectFindings(PRE ++ "DARWIN_SRC_EXCLUDED (release/darwin_src.bzl) names 2 target(s) that are no library of komira//src/... (delete each row): komira//src/y:y komira//src/z:z; DARWIN_SRC_EXCLUDED (release/darwin_src.bzl) gives no reason for 1 target(s) (name the limit or the issue that keeps each out): komira//src/z:z" ++ POST, &LIBS, &CURRENT, &rows);
}

test "a library and a file swapped are both named, the one to add first" {
    try expectFindings(PRE ++ "1 library target(s) of komira//src/... have no file (first 1), add each as an empty file: release/darwin_src/komira/src/a:a; 1 file(s) name no library of the list (first 1), delete each: release/darwin_src/komira/src/b:b" ++ POST, &.{"komira//src/a:a"}, &.{"release/darwin_src/komira/src/b:b"}, &.{});
}

test "twelve missing files are counted and the first ten are named, in path order" {
    const many = [_][]const u8{ "komira//src/m:l", "komira//src/m:k", "komira//src/m:j", "komira//src/m:i", "komira//src/m:h", "komira//src/m:g", "komira//src/m:f", "komira//src/m:e", "komira//src/m:d", "komira//src/m:c", "komira//src/m:b", "komira//src/m:a" };
    const first_ten = "release/darwin_src/komira/src/m:a release/darwin_src/komira/src/m:b release/darwin_src/komira/src/m:c release/darwin_src/komira/src/m:d release/darwin_src/komira/src/m:e release/darwin_src/komira/src/m:f release/darwin_src/komira/src/m:g release/darwin_src/komira/src/m:h release/darwin_src/komira/src/m:i release/darwin_src/komira/src/m:j";
    try expectFindings(PRE ++ "12 library target(s) of komira//src/... have no file (first 10), add each as an empty file: " ++ first_ten ++ POST, &many, &.{}, &.{});
}

test "twelve stale files are counted and the first ten are named, in path order" {
    const names = [_][]const u8{ "l", "k", "j", "i", "h", "g", "f", "e", "d", "c", "b", "a" };
    var have: [12][]const u8 = undefined;
    inline for (names, 0..) |n, i| have[i] = "release/darwin_src/komira/src/m:" ++ n;
    var w = World.init();
    defer w.deinit();
    const got = try findingsOf(&w, &.{}, &have, &.{});
    try t.expect(std.mem.indexOf(u8, got, "12 file(s) name no library of the list (first 10), delete each: release/darwin_src/komira/src/m:a release/darwin_src/komira/src/m:b ") != null);
    try t.expect(std.mem.indexOf(u8, got, "m:j" ++ POST) != null);
}

// ---- real_cases ------------------------------------------------------------------------------------

fn failures(w: *World, data: []const u8, libraries: []const u8) ![]const []const u8 {
    var c = try w.ctx(data, libraries);
    return ds.realCases(&c);
}

test "the cases over a current tree and a query that finds every kind hold" {
    var w = World.init();
    defer w.deinit();
    try w.tree();
    try t.expectEqual(@as(usize, 0), (try failures(&w, DATA, LIBRARIES)).len);
}

test "a query that no longer finds a kind is named with that kind's library" {
    var w = World.init();
    defer w.deinit();
    try w.tree();
    const got = try failures(&w, DATA, "[\"komira//src/agg:agg\", \"komira//src/async_rt:komira_async_native\", \"komira//src/async_rt:komira_async_posix\", \"komira//src/atomic_alias:lib\", \"komira//src/awslc:awslc_native\", \"komira//src/awslc:awslc_native_archive\", \"komira//src/compression:syslib_bzip2\", \"komira//src/so:libkomira\", \"komira//src/so:libkomira_x86_64_v2\", \"komira//src/so:libkomira_x86_64_v3\", \"komira//src/tests/conformance/komira_http_conformance:komira_http_conformance\"]");
    try t.expectEqual(@as(usize, 2), got.len);
    try t.expectEqualStrings("darwin_src: the query mojo_library|gated|shared|system|native|cxx_library does not list komira//src/udf_python:komira_udf_python (a _c_shared_lib): it no longer finds that kind", got[0]);
    try t.expectEqualStrings("darwin_src: the real tree: " ++ PRE ++ "1 file(s) name no library of the list (first 1), delete each: release/darwin_src/komira/src/udf_python:komira_udf_python" ++ POST, got[1]);
}

test "a tree that is not the query's is named, and the other cases stop there" {
    var w = World.init();
    defer w.deinit();
    try w.tree();
    try w.write("release/darwin_src/komira/src/gone:gone");
    const got = try failures(&w, DATA, LIBRARIES);
    try t.expectEqual(@as(usize, 1), got.len);
    try t.expectEqualStrings("darwin_src: the real tree: " ++ PRE ++ "1 file(s) name no library of the list (first 1), delete each: release/darwin_src/komira/src/gone:gone" ++ POST, got[0]);
}

test "a query and a tree that both hold nothing prove nothing" {
    var w = World.init();
    defer w.deinit();
    const got = try failures(&w, SCOPE_ROW ++ KINDS_ROW ++ PATH_ROW ++ REGENERATE_ROW, "[]");
    try t.expectEqual(@as(usize, 1), got.len);
    try t.expectEqualStrings("darwin_src: the real tree holds no file, so these cases prove nothing", got[0]);
}

fn passesAnything(_: *tk.Ctx, _: ds.Table, _: []const []const u8, _: []const []const u8) tk.Error![]const u8 {
    return "";
}

test "a guard that passes the tree less its first file, or with a file added, is named" {
    var w = World.init();
    defer w.deinit();
    try w.tree();
    var c = try w.ctx(DATA, LIBRARIES);
    const got = try ds.realCasesBy(&c, passesAnything);
    try t.expectEqual(@as(usize, 2), got.len);
    try t.expectEqualStrings("darwin_src: the guard passed the real tree less release/darwin_src/komira/src/agg:agg", got[0]);
    try t.expectEqualStrings("darwin_src: the guard passed the real tree with release/darwin_src/komira/src/no_such_library:no_such_library added", got[1]);
}

test "a one_of_each row that is not a kind and a label is bad input" {
    var w = World.init();
    defer w.deinit();
    var c = try w.ctx(SCOPE_ROW ++ KINDS_ROW ++ PATH_ROW ++ REGENERATE_ROW ++ "one_of_each\tcxx_library\n", "[]");
    try t.expectError(error.BadInput, ds.realCases(&c));
    try t.expectEqualStrings("a `one_of_each` row of the data is not `<kind><TAB><label>`", c.why);
}

// ---- allocation failures ---------------------------------------------------------------------------

fn answerUnderFailures(failing: std.mem.Allocator, dir: std.fs.Dir, data: []const u8, libraries: []const u8) !void {
    var owning = Owning.init(failing);
    defer owning.deinit();
    const a = owning.allocator();
    const inputs = try a.alloc(tk.Input, 1);
    inputs[0] = .{ .name = ds.LIBRARIES, .text = libraries };
    var c: tk.Ctx = .{ .a = a, .dir = dir, .data = (try tk.Data.parse(a, data)).?, .inputs = inputs };
    _ = try ds.twin.answer(&c);
    _ = try ds.twin.queries(&c);
    _ = try ds.realCases(&c);
    _ = try ds.realCasesBy(&c, passesAnything);
}

fn guardUnderFailures(failing: std.mem.Allocator, libs: []const []const u8, have: []const []const u8, excluded: []const ds.Excluded) !void {
    var owning = Owning.init(failing);
    defer owning.deinit();
    var c: tk.Ctx = .{ .a = owning.allocator(), .dir = std.fs.cwd() };
    _ = try ds.findings(&c, table(excluded), libs, have);
}

test "an allocation that fails at any point ends the list and the guard with OutOfMemory, never an answer" {
    var w = World.init();
    defer w.deinit();
    try w.tree();
    try t.checkAllAllocationFailures(t.allocator, answerUnderFailures, .{ w.tmp.dir, DATA, LIBRARIES });
    try t.checkAllAllocationFailures(t.allocator, answerUnderFailures, .{ w.tmp.dir, DATA, "[]" });
    try w.write("release/darwin_src/komira/src/gone:gone");
    try t.checkAllAllocationFailures(t.allocator, answerUnderFailures, .{ w.tmp.dir, DATA, LIBRARIES });

    const gone = [_]ds.Excluded{ .{ .label = "komira//src/gone:gone", .why = " " }, .{ .label = "komira//src/x:x", .why = "x" } };
    try t.checkAllAllocationFailures(t.allocator, guardUnderFailures, .{ @as([]const []const u8, &LIBS), @as([]const []const u8, &.{ "release/darwin_src/komira/src/old:old", CURRENT[0] }), @as([]const ds.Excluded, &gone) });
    try t.checkAllAllocationFailures(t.allocator, guardUnderFailures, .{ @as([]const []const u8, &LIBS), @as([]const []const u8, &CURRENT), @as([]const ds.Excluded, &EXCL) });
}
