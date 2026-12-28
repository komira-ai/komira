//! The cases of //release:unpublished_cases, a `zig_test` run as a build action.
//!
//! Every Mojo library under src/ is either published (a member of PACKAGES in
//! release/readme_e2e/packages.bzl) or has a row in release/UNPUBLISHED.md that says why it is not, so
//! the ledger cannot go stale. A Mojo library is a directory `src/<name>` with a `BUCK` file and either a
//! `.mojo` file outside its `tests/` or, in that BUCK file, a call of a macro that generates its sources
//! (GENERATORS): a library built from its generator's output commits no source of its own. The paths come
//! from `src_library_paths` and the BUCK files from `src_library_bucks` (unpublished.bzl).
//! What it refuses, each with a message naming the library and the fix:
//!  - a library that is neither a member nor in the ledger;
//!  - a ledger row for a member (published: delete the row), or for a directory that is no library;
//!  - a member of PACKAGES that is no library (so a path list that reads as empty is never vacuous);
//!  - a row that does not parse: its name, its link `../src/<name>/`, a reason outside REASONS, an
//!    empty detail; rows out of sorted order or listed twice;
//!  - a row whose reason is "depends on an unpublished library" whose detail names no library in
//!    backticks (in such a detail only library names are in backticks), or names one that is published or is no library: that reason goes stale the day the
//!    dependency is published, and this is the day it is refused;
//!  - a line that counts the rows of a reason (`| <reason> | <number> |`): every change that adds a
//!    row would edit that line, so two such changes would conflict; the ledger's prose gives the
//!    command that counts them.
//! The cases take the real files and change one thing each, or take small texts, and expect the exact
//! message.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;

const LEDGER = "release/UNPUBLISHED.md";
const PACKAGES = "PACKAGES in release/readme_e2e/packages.bzl";

/// The reasons a library is not published, as the ledger spells them.
const REASONS = [_][]const u8{
    "no README example",
    "test-only",
    "internal",
    "native dependency pending",
    "renamed or superseded",
    "depends on an unpublished library",
    "none",
};
const DEPENDS = "depends on an unpublished library";

/// The macros that generate a Mojo library's sources in the build (tools/build/gen/README.md).
const GENERATORS = [_][]const u8{
    "mojo_aws_client",
    "mojo_db_proto_library",
    "mojo_gcp_client",
    "mojo_proto_library",
};

/// Whether a line of the BUCK file `text` starts a call of one of GENERATORS. A `load` or a comment that
/// names one is no call.
fn generates(text: []const u8) bool {
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trimLeft(u8, raw, " \t");
        for (GENERATORS) |g| {
            if (std.mem.startsWith(u8, line, g) and line.len > g.len and line[g.len] == '(') return true;
        }
    }
    return false;
}

/// What marks, after the path of a `src/<n>/BUCK`, that the file calls one of GENERATORS.
const GENERATED = "\tgenerated";

/// `paths` with GENERATED after each `src/<n>/BUCK` whose file `bucks` holds at `<n>/BUCK` generates its sources.
fn markGenerated(ar: Allocator, paths: []const u8, bucks: std.fs.Dir) ![]const u8 {
    var out = std.ArrayList(u8){};
    var it = std.mem.splitScalar(u8, paths, '\n');
    while (it.next()) |p| {
        if (p.len == 0) continue;
        try out.appendSlice(ar, p);
        if (std.mem.startsWith(u8, p, "src/") and std.mem.endsWith(u8, p, "/BUCK") and std.mem.count(u8, p, "/") == 2) {
            if (generates(try bucks.readFileAlloc(ar, p["src/".len..], 1 << 20))) try out.appendSlice(ar, GENERATED);
        }
        try out.append(ar, '\n');
    }
    return out.toOwnedSlice(ar);
}

/// The names `n` that have `src/<n>/BUCK` and either a `src/<n>/...mojo` outside `src/<n>/tests/` or the mark
/// GENERATED after their BUCK, sorted.
fn libraries(ar: Allocator, paths: []const u8) ![]const []const u8 {
    var bucks = std.StringHashMap(void).init(ar);
    var mojo = std.StringHashMap(void).init(ar);
    var it = std.mem.splitScalar(u8, paths, '\n');
    while (it.next()) |raw| {
        const p = std.mem.trim(u8, raw, " \t\r");
        if (!std.mem.startsWith(u8, p, "src/")) continue;
        const rest = p["src/".len..];
        const slash = std.mem.indexOfScalar(u8, rest, '/') orelse continue;
        const name = rest[0..slash];
        const inner = rest[slash + 1 ..];
        if (name.len == 0) continue;
        if (std.mem.eql(u8, inner, "BUCK")) try bucks.put(name, {});
        if (std.mem.eql(u8, inner, "BUCK" ++ GENERATED)) {
            try bucks.put(name, {});
            try mojo.put(name, {});
        }
        if (std.mem.endsWith(u8, inner, ".mojo") and !std.mem.startsWith(u8, inner, "tests/")) try mojo.put(name, {});
    }
    var out = std.ArrayList([]const u8){};
    var keys = bucks.keyIterator();
    while (keys.next()) |k| if (mojo.contains(k.*)) try out.append(ar, k.*);
    std.mem.sort([]const u8, out.items, {}, lessThan);
    return out.toOwnedSlice(ar);
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

/// The package names of `PACKAGES = { ... }` in packages.bzl.
fn members(ar: Allocator, bzl: []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8){};
    var inside = false;
    var it = std.mem.splitScalar(u8, bzl, '\n');
    while (it.next()) |line| {
        if (std.mem.startsWith(u8, line, "PACKAGES = {")) {
            inside = true;
            continue;
        }
        if (!inside) continue;
        if (std.mem.startsWith(u8, line, "}")) break;
        const s = std.mem.trim(u8, line, " \t");
        if (s.len < 2 or s[0] != '"') continue;
        const end = std.mem.indexOfScalarPos(u8, s, 1, '"') orelse continue;
        try out.append(ar, s[1..end]);
    }
    return out.toOwnedSlice(ar);
}

const Row = struct { name: []const u8, reason: []const u8, detail: []const u8, line: usize };

const Ledger = struct { rows: []const Row };

const Parsed = union(enum) { ok: Ledger, refused: []const u8 };

/// The cells of a table line `| a | b | c |`, trimmed, or null when the line is no table row.
fn cells(ar: Allocator, line: []const u8) !?[]const []const u8 {
    const s = std.mem.trim(u8, line, " \t\r");
    if (s.len < 2 or s[0] != '|' or s[s.len - 1] != '|') return null;
    var out = std.ArrayList([]const u8){};
    var it = std.mem.splitScalar(u8, s[1 .. s.len - 1], '|');
    while (it.next()) |c| try out.append(ar, std.mem.trim(u8, c, " \t"));
    return try out.toOwnedSlice(ar);
}

fn isReason(s: []const u8) bool {
    for (REASONS) |r| if (std.mem.eql(u8, r, s)) return true;
    return false;
}

fn isNumber(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

/// The library rows (first cell a link `[`<name>`](../src/<name>/)`) of the ledger. A line whose
/// first cell is a reason and whose second is a number is a count, which the ledger does not hold.
fn parse(ar: Allocator, md: []const u8) !Parsed {
    var rows = std.ArrayList(Row){};
    var it = std.mem.splitScalar(u8, md, '\n');
    var n: usize = 0;
    while (it.next()) |line| {
        n += 1;
        const cs = (try cells(ar, line)) orelse continue;
        if (cs.len == 2 and isReason(cs[0]) and isNumber(cs[1])) return .{ .refused = try std.fmt.allocPrint(ar, "{s}:{d}: the line counts the rows of \"{s}\"; every change that adds a row would edit it, so delete it (the ledger's prose gives the command that counts them)", .{ LEDGER, n, cs[0] }) };
        if (cs.len == 0 or !std.mem.startsWith(u8, cs[0], "[`")) continue;
        if (cs.len != 3) return .{ .refused = try std.fmt.allocPrint(ar, "{s}:{d}: a library row has three cells (library, reason, detail), this one has {d} (a `|` in the detail splits it: write it another way)", .{ LEDGER, n, cs.len }) };
        const close = std.mem.indexOf(u8, cs[0], "`]") orelse
            return .{ .refused = try std.fmt.allocPrint(ar, "{s}:{d}: the library cell is not [`<name>`](../src/<name>/)", .{ LEDGER, n }) };
        const name = cs[0][2..close];
        const want = try std.fmt.allocPrint(ar, "[`{s}`](../src/{s}/)", .{ name, name });
        if (!std.mem.eql(u8, cs[0], want)) return .{ .refused = try std.fmt.allocPrint(ar, "{s}:{d}: the library cell of {s} is not {s}", .{ LEDGER, n, name, want }) };
        if (!isReason(cs[1])) return .{ .refused = try std.fmt.allocPrint(ar, "{s}:{d}: {s} gives the reason \"{s}\", which is not one of the reasons the ledger lists", .{ LEDGER, n, name, cs[1] }) };
        if (cs[2].len == 0) return .{ .refused = try std.fmt.allocPrint(ar, "{s}:{d}: {s} has no detail: say what the reason is, in this library", .{ LEDGER, n, name }) };
        try rows.append(ar, .{ .name = name, .reason = cs[1], .detail = cs[2], .line = n });
    }
    return .{ .ok = .{ .rows = try rows.toOwnedSlice(ar) } };
}

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |x| if (std.mem.eql(u8, x, name)) return true;
    return false;
}

fn rowOf(rows: []const Row, name: []const u8) ?Row {
    for (rows) |r| if (std.mem.eql(u8, r.name, name)) return r;
    return null;
}

/// The names in backticks of a detail cell.
fn ticked(ar: Allocator, detail: []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8){};
    var i: usize = 0;
    while (std.mem.indexOfScalarPos(u8, detail, i, '`')) |open| {
        const close = std.mem.indexOfScalarPos(u8, detail, open + 1, '`') orelse break;
        try out.append(ar, detail[open + 1 .. close]);
        i = close + 1;
    }
    return out.toOwnedSlice(ar);
}

/// Null when every library is a member or has a well-formed row, and the ledger holds nothing else;
/// else the refusal.
fn check(ar: Allocator, paths: []const u8, bzl: []const u8, md: []const u8) !?[]const u8 {
    const libs = try libraries(ar, paths);
    const published = try members(ar, bzl);
    const ledger = switch (try parse(ar, md)) {
        .ok => |l| l,
        .refused => |why| return why,
    };
    const rows = ledger.rows;
    for (published) |name| {
        if (!contains(libs, name)) return try std.fmt.allocPrint(ar, "{s} is in {s} and src/{s} is no Mojo library (no BUCK, or neither a .mojo outside tests/ nor a call of a macro that generates its sources)", .{ name, PACKAGES, name });
    }
    for (rows, 0..) |r, i| {
        if (i > 0) {
            const prev = rows[i - 1].name;
            if (std.mem.eql(u8, prev, r.name)) return try std.fmt.allocPrint(ar, "{s}:{d}: {s} is listed twice", .{ LEDGER, r.line, r.name });
            if (std.mem.order(u8, prev, r.name) != .lt) return try std.fmt.allocPrint(ar, "{s}:{d}: {s} is not in sorted order (it follows {s})", .{ LEDGER, r.line, r.name, prev });
        }
        if (contains(published, r.name)) return try std.fmt.allocPrint(ar, "{s}:{d}: {s} is published (it is in {s}): delete its row", .{ LEDGER, r.line, r.name, PACKAGES });
        if (!contains(libs, r.name)) return try std.fmt.allocPrint(ar, "{s}:{d}: src/{s} is no Mojo library (no BUCK, or neither a .mojo outside tests/ nor a call of a macro that generates its sources): delete its row", .{ LEDGER, r.line, r.name });
    }
    for (libs) |name| {
        if (!contains(published, name) and rowOf(rows, name) == null) return try std.fmt.allocPrint(
            ar,
            "src/{s} is a Mojo library that is neither in {s} nor in {s}: publish it, or add its row with the reason it is not published",
            .{ name, PACKAGES, LEDGER },
        );
    }
    for (rows) |r| {
        if (!std.mem.eql(u8, r.reason, DEPENDS)) continue;
        const deps = try ticked(ar, r.detail);
        if (deps.len == 0) return try std.fmt.allocPrint(ar, "{s}:{d}: {s} says it depends on an unpublished library and names none in backticks", .{ LEDGER, r.line, r.name });
        for (deps) |d| {
            if (contains(published, d)) return try std.fmt.allocPrint(ar, "{s}:{d}: {s} names `{s}` as an unpublished dependency, and {s} is published: drop it from the detail, and give the reason that is left", .{ LEDGER, r.line, r.name, d, d });
            if (rowOf(rows, d) == null) return try std.fmt.allocPrint(ar, "{s}:{d}: {s} names `{s}` as an unpublished dependency, and the ledger has no row for {s}", .{ LEDGER, r.line, r.name, d, d });
        }
    }
    return null;
}

// ---- the cases ----------------------------------------------------------------

fn read(ar: Allocator, name: []const u8) ![]const u8 {
    const work = try std.process.getEnvVarOwned(ar, "KOMIRA_TEST_WORK");
    return std.fs.cwd().readFileAlloc(ar, try std.fs.path.join(ar, &.{ work, name }), 64 << 20);
}

const Real = struct { paths: []const u8, bzl: []const u8, md: []const u8 };

fn real(ar: Allocator) !Real {
    const work = try std.process.getEnvVarOwned(ar, "KOMIRA_TEST_WORK");
    var bucks = try std.fs.cwd().openDir(try std.fs.path.join(ar, &.{ work, "src_library_bucks" }), .{});
    defer bucks.close();
    return .{
        .paths = try markGenerated(ar, try read(ar, "src_library_paths.txt"), bucks),
        .bzl = try read(ar, "packages.bzl"),
        .md = try read(ar, "UNPUBLISHED.md"),
    };
}

fn expectRefusal(ar: Allocator, paths: []const u8, bzl: []const u8, md: []const u8, want: []const u8) !void {
    const got = (try check(ar, paths, bzl, md)) orelse {
        std.debug.print("accepted; wanted the refusal: {s}\n", .{want});
        return error.Accepted;
    };
    try t.expectEqualStrings(want, got);
}

/// `s` with its one occurrence of `from` replaced by `to`; fails the case when `from` is absent.
fn edit(ar: Allocator, s: []const u8, from: []const u8, to: []const u8) ![]const u8 {
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, s, from));
    return std.mem.replaceOwned(u8, ar, s, from, to);
}

/// The ledger line of `name`, with its newline.
fn lineOf(ar: Allocator, md: []const u8, name: []const u8) ![]const u8 {
    const start = std.mem.indexOf(u8, md, try std.fmt.allocPrint(ar, "| [`{s}`]", .{name})) orelse return error.NoRow;
    const end = std.mem.indexOfScalarPos(u8, md, start, '\n') orelse return error.NoRow;
    return md[start .. end + 1];
}

/// The 1-based line number of the ledger row of `name`.
fn lineNo(ar: Allocator, md: []const u8, name: []const u8) !usize {
    const start = std.mem.indexOf(u8, md, try std.fmt.allocPrint(ar, "| [`{s}`]", .{name})) orelse return error.NoRow;
    return std.mem.count(u8, md[0..start], "\n") + 1;
}

test "every Mojo library under src/ is published or in the ledger (the real files)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const r = try real(ar);
    if (try check(ar, r.paths, r.bzl, r.md)) |why| {
        std.debug.print("{s}\n", .{why});
        return error.Refused;
    }
    // The real tree is not vacuous: it has libraries, members and rows.
    try t.expect((try libraries(ar, r.paths)).len > 0);
    try t.expect((try members(ar, r.bzl)).len > 0);
    try t.expect((try parse(ar, r.md)).ok.rows.len > 0);
}

test "a library whose row is deleted is refused, naming it and the fix" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const r = try real(ar);
    const first = (try parse(ar, r.md)).ok.rows[0];
    const dropped = try edit(ar, r.md, try lineOf(ar, r.md, first.name), "");
    try expectRefusal(ar, r.paths, r.bzl, dropped, try std.fmt.allocPrint(
        ar,
        "src/{s} is a Mojo library that is neither in PACKAGES in release/readme_e2e/packages.bzl nor in release/UNPUBLISHED.md: publish it, or add its row with the reason it is not published",
        .{first.name},
    ));
}

test "a new library directory with no row is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const r = try real(ar);
    const paths = try std.mem.concat(ar, u8, &.{ r.paths, "src/zz_new_lib/BUCK\nsrc/zz_new_lib/zz_new_lib.mojo\n" });
    try expectRefusal(ar, paths, r.bzl, r.md, "src/zz_new_lib is a Mojo library that is neither in PACKAGES in release/readme_e2e/packages.bzl nor in release/UNPUBLISHED.md: publish it, or add its row with the reason it is not published");
}

test "a library published while its row stays is refused: delete the row" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const r = try real(ar);
    const first = (try parse(ar, r.md)).ok.rows[0];
    const bzl = try edit(ar, r.bzl, "PACKAGES = {\n", try std.fmt.allocPrint(ar, "PACKAGES = {{\n    \"{s}\": \"0.1.0\",\n", .{first.name}));
    try expectRefusal(ar, r.paths, bzl, r.md, try std.fmt.allocPrint(
        ar,
        "release/UNPUBLISHED.md:{d}: {s} is published (it is in PACKAGES in release/readme_e2e/packages.bzl): delete its row",
        .{ try lineNo(ar, r.md, first.name), first.name },
    ));
}

test "a row whose library directory is gone is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const paths = "src/a_lib/BUCK\nsrc/a_lib/a.mojo\n";
    const bzl = "PACKAGES = {\n}\n";
    const md = "| [`a_lib`](../src/a_lib/) | none | every import is published |\n" ++
        "| [`b_gone`](../src/b_gone/) | none | x |\n";
    try expectRefusal(ar, paths, bzl, md, "release/UNPUBLISHED.md:2: src/b_gone is no Mojo library (no BUCK, or neither a .mojo outside tests/ nor a call of a macro that generates its sources): delete its row");
}

test "what makes a directory a Mojo library: a BUCK and a .mojo outside tests/, directly under src/" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const paths =
        \\src/both/BUCK
        \\src/both/src/both/x.mojo
        \\src/no_buck/x.mojo
        \\src/no_mojo/BUCK
        \\src/no_mojo/README.md
        \\src/tests_only/BUCK
        \\src/tests_only/tests/test_x.mojo
        \\src/tests/e2e/deep/BUCK
        \\src/tests/e2e/deep/deep.mojo
        \\docs/x.mojo
        \\
    ;
    const libs = try libraries(ar, paths);
    try t.expectEqual(@as(usize, 1), libs.len);
    try t.expectEqualStrings("both", libs[0]);
}

test "a library that commits no source is one when its BUCK calls a macro that generates its sources, not when it only names the macro" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const files = [_][2][]const u8{
        .{ "aws", "load(\"x.bzl\", \"mojo_aws_client\")\n\nmojo_aws_client(\n    name = \"aws\",\n)\n" },
        .{ "db", "mojo_db_proto_library(name = \"db\")\n" },
        .{ "gcp", "[\n    mojo_gcp_client(\n        name = n,\n    )\n    for n in [\"gcp\"]\n]\n" },
        .{ "named", "load(\"x.bzl\", \"mojo_aws_client\")\n# mojo_aws_client( is not called here\nmojo_aws_client_docs(name = \"d\")\n" },
        .{ "proto", "mojo_proto_library(name = \"proto\")\n" },
    };
    var paths = std.ArrayList(u8){};
    for (files) |f| {
        try tmp.dir.makeDir(f[0]);
        try tmp.dir.writeFile(.{ .sub_path = try std.fmt.allocPrint(ar, "{s}/BUCK", .{f[0]}), .data = f[1] });
        try paths.appendSlice(ar, try std.fmt.allocPrint(ar, "src/{s}/BUCK\nsrc/{s}/tests/test_x.mojo\n", .{ f[0], f[0] }));
    }
    // A BUCK deeper than src/<name>/ is no library's and is not read.
    try paths.appendSlice(ar, "src/tests/e2e/deep/BUCK\n");
    const libs = try libraries(ar, try markGenerated(ar, paths.items, tmp.dir));
    try t.expectEqualStrings("aws db gcp proto", try std.mem.join(ar, " ", libs));
}

test "aws_logs, which commits no source, is a library of the real tree" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    // By its paths alone it is none; the mark its BUCK file gives it makes it one.
    try t.expect(!contains(try libraries(ar, try read(ar, "src_library_paths.txt")), "aws_logs"));
    try t.expect(contains(try libraries(ar, (try real(ar)).paths), "aws_logs"));
}

test "a member of PACKAGES that is no library is refused, so an empty path list is never vacuous" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const r = try real(ar);
    const first = (try members(ar, r.bzl))[0];
    try expectRefusal(ar, "", r.bzl, r.md, try std.fmt.allocPrint(
        ar,
        "{s} is in PACKAGES in release/readme_e2e/packages.bzl and src/{s} is no Mojo library (no BUCK, or neither a .mojo outside tests/ nor a call of a macro that generates its sources)",
        .{ first, first },
    ));
}

test "rows out of order, listed twice, or that do not parse are refused, naming the line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const paths = "src/a/BUCK\nsrc/a/a.mojo\nsrc/b/BUCK\nsrc/b/b.mojo\n";
    const bzl = "PACKAGES = {\n}\n";
    const a = "| [`a`](../src/a/) | none | d |\n";
    const b = "| [`b`](../src/b/) | none | d |\n";
    try t.expect((try check(ar, paths, bzl, a ++ b)) == null);
    try expectRefusal(ar, paths, bzl, b ++ a, "release/UNPUBLISHED.md:2: a is not in sorted order (it follows b)");
    try expectRefusal(ar, paths, bzl, a ++ a ++ b, "release/UNPUBLISHED.md:2: a is listed twice");
    try expectRefusal(ar, paths, bzl, a ++ "| [`b`](../src/c/) | none | d |\n", "release/UNPUBLISHED.md:2: the library cell of b is not [`b`](../src/b/)");
    try expectRefusal(ar, paths, bzl, a ++ "| [`b`](../src/b/) | lazy | d |\n", "release/UNPUBLISHED.md:2: b gives the reason \"lazy\", which is not one of the reasons the ledger lists");
    try expectRefusal(ar, paths, bzl, a ++ "| [`b`](../src/b/) | none | |\n", "release/UNPUBLISHED.md:2: b has no detail: say what the reason is, in this library");
    try expectRefusal(ar, paths, bzl, a ++ "| [`b`](../src/b/) | none |\n", "release/UNPUBLISHED.md:2: a library row has three cells (library, reason, detail), this one has 2 (a `|` in the detail splits it: write it another way)");
    try expectRefusal(ar, paths, bzl, a ++ "| [`b`](../src/b/) | none | x | y |\n", "release/UNPUBLISHED.md:2: a library row has three cells (library, reason, detail), this one has 4 (a `|` in the detail splits it: write it another way)");
    // A row ending in a carriage return or trailing blanks reads as the same row.
    try t.expect((try check(ar, paths, bzl, "| [`a`](../src/a/) | none | d |  \r\n" ++ b)) == null);
    try expectRefusal(ar, paths, bzl, a ++ "| [`b](../src/b/) | none | d |\n", "release/UNPUBLISHED.md:2: the library cell is not [`<name>`](../src/<name>/)");
}

test "an unpublished-dependency reason must name unpublished libraries, so publishing the dependency makes it stale and refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const paths = "src/a/BUCK\nsrc/a/a.mojo\nsrc/b/BUCK\nsrc/b/b.mojo\nsrc/p/BUCK\nsrc/p/p.mojo\n";
    const bzl = "PACKAGES = {\n    \"p\": \"0.1.0\",\n}\n";
    const b = "| [`b`](../src/b/) | no README example | its README has no example |\n";
    try t.expect((try check(ar, paths, bzl, "| [`a`](../src/a/) | depends on an unpublished library | imports `b` |\n" ++ b)) == null);
    try expectRefusal(ar, paths, bzl, "| [`a`](../src/a/) | depends on an unpublished library | imports b |\n" ++ b, "release/UNPUBLISHED.md:1: a says it depends on an unpublished library and names none in backticks");
    try expectRefusal(ar, paths, bzl, "| [`a`](../src/a/) | depends on an unpublished library | imports `b`, `p` |\n" ++ b, "release/UNPUBLISHED.md:1: a names `p` as an unpublished dependency, and p is published: drop it from the detail, and give the reason that is left");
    try expectRefusal(ar, paths, bzl, "| [`a`](../src/a/) | depends on an unpublished library | imports `zz` |\n" ++ b, "release/UNPUBLISHED.md:1: a names `zz` as an unpublished dependency, and the ledger has no row for zz");
}

test "a line that counts the rows of a reason is refused, naming its line and the reason" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const paths = "src/a/BUCK\nsrc/a/a.mojo\n";
    const bzl = "PACKAGES = {\n}\n";
    const a = "| [`a`](../src/a/) | none | d |\n";
    try t.expect((try check(ar, paths, bzl, a)) == null);
    // A count that is right is refused too: what is refused is the line, not its number.
    try expectRefusal(ar, paths, bzl, a ++ "\n| Reason | Libraries |\n|---|---|\n| none | 1 |\n", "release/UNPUBLISHED.md:5: the line counts the rows of \"none\"; every change that adds a row would edit it, so delete it (the ledger's prose gives the command that counts them)");
    try expectRefusal(ar, paths, bzl, "| test-only | 0 |\n" ++ a, "release/UNPUBLISHED.md:1: the line counts the rows of \"test-only\"; every change that adds a row would edit it, so delete it (the ledger's prose gives the command that counts them)");
    try expectRefusal(ar, paths, bzl, a ++ "|  depends on an unpublished library | 12  |\r\n", "release/UNPUBLISHED.md:2: the line counts the rows of \"depends on an unpublished library\"; every change that adds a row would edit it, so delete it (the ledger's prose gives the command that counts them)");
    // A two-cell line that is not a reason and a number is prose, not a count.
    try t.expect((try check(ar, paths, bzl, a ++ "| none | some |\n| lazy | 3 |\n| none | |\n")) == null);
}

test "the real ledger with a count of a reason put back is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const r = try real(ar);
    const at = std.mem.indexOf(u8, r.md, "## The libraries\n").?;
    const md = try std.mem.concat(ar, u8, &.{ r.md[0..at], "## Counts\n\n| Reason | Libraries |\n|---|---|\n| none | 7 |\n\n", r.md[at..] });
    try expectRefusal(ar, r.paths, r.bzl, md, try std.fmt.allocPrint(
        ar,
        "release/UNPUBLISHED.md:{d}: the line counts the rows of \"none\"; every change that adds a row would edit it, so delete it (the ledger's prose gives the command that counts them)",
        .{std.mem.count(u8, r.md[0..at], "\n") + 5},
    ));
}
