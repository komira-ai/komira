//! The site's output (`:site`, python/site/BUCK) holds the API references,
//! built from source: the Python reference's pages and its names list, which
//! names objects of the package, and the TypeScript reference's index. The
//! first test reads the built `:site` (KOMIRA_TEST_WORK/site); the others hold
//! the check to its exact refusal on trees made here.
const std = @import("std");
const t = std.testing;

/// The files the site's output must hold, at their paths from its root.
pub const required = [_][]const u8{
    "reference/python/index.html",
    "reference/python/genindex.html",
    "reference/python/search.html",
    "reference/python/searchindex.js",
    "reference/python/komira.html",
    "reference/python/komira.pl.html",
    "reference/python/names.tsv",
    "reference/typescript/index.html",
};

/// Lines `names.tsv` must hold: public objects of `komira` and `komira.pl`,
/// each with its URL in the reference. Sphinx writes them only when it read
/// the package's docstrings.
pub const names = [_][]const u8{
    "komira.DataFrame\tkomira.html#komira.DataFrame",
    "komira.pl.col\tkomira.pl.html#komira.pl.col",
    "komira.read_csv\tkomira.html#komira.read_csv",
};

/// The first thing the tree `site` lacks (a required file, or one with no
/// bytes, or a names line), as the line the test fails with,
/// or null when it holds every required file and every names line.
pub fn refusal(a: std.mem.Allocator, site: std.fs.Dir) !?[]u8 {
    for (required) |path| {
        const st = site.statFile(path) catch |err| switch (err) {
            error.FileNotFound => return try std.fmt.allocPrint(a, "site: {s} is missing", .{path}),
            else => return err,
        };
        if (st.size == 0) return try std.fmt.allocPrint(a, "site: {s} is empty", .{path});
    }
    const tsv = try site.readFileAlloc(a, "reference/python/names.tsv", 1 << 24);
    defer a.free(tsv);
    for (names) |want| {
        if (!hasLine(tsv, want)) {
            return try std.fmt.allocPrint(a, "site: reference/python/names.tsv has no line \"{s}\"", .{want});
        }
    }
    return null;
}

fn hasLine(text: []const u8, line: []const u8) bool {
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| {
        if (std.mem.eql(u8, l, line)) return true;
    }
    return false;
}

fn write(dir: std.fs.Dir, path: []const u8, data: []const u8) !void {
    if (std.fs.path.dirname(path)) |parent| try dir.makePath(parent);
    try dir.writeFile(.{ .sub_path = path, .data = data });
}

/// A tree holding every required file, names.tsv with every names line.
fn complete(dir: std.fs.Dir) !void {
    for (required) |path| try write(dir, path, "x");
    try write(dir, "reference/python/names.tsv", "komira\tkomira.html#module-komira\n" ++
        names[0] ++ "\n" ++ names[1] ++ "\n" ++ names[2] ++ "\n");
}

fn expectRefusal(dir: std.fs.Dir, want: ?[]const u8) !void {
    const got = try refusal(t.allocator, dir);
    defer if (got) |g| t.allocator.free(g);
    if (want) |w| {
        try t.expect(got != null);
        try t.expectEqualStrings(w, got.?);
    } else if (got) |g| {
        std.debug.print("{s}\n", .{g});
        return error.SiteRefused;
    }
}

test "the built site output holds both references, the Python one built from the package" {
    const work = try std.process.getEnvVarOwned(t.allocator, "KOMIRA_TEST_WORK");
    defer t.allocator.free(work);
    var root = try std.fs.openDirAbsolute(work, .{});
    defer root.close();
    var site = try root.openDir("site", .{});
    defer site.close();
    try expectRefusal(site, null);
}

test "a complete tree passes" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try complete(tmp.dir);
    try expectRefusal(tmp.dir, null);
}

test "an empty tree is refused at the Python reference's index" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try expectRefusal(tmp.dir, "site: reference/python/index.html is missing");
}

test "each required file is refused by name when it alone is missing" {
    for (required) |path| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        try complete(tmp.dir);
        try tmp.dir.deleteFile(path);
        const want = try std.fmt.allocPrint(t.allocator, "site: {s} is missing", .{path});
        defer t.allocator.free(want);
        try expectRefusal(tmp.dir, want);
    }
}

test "each required file is refused by name when it alone is empty" {
    for (required) |path| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        try complete(tmp.dir);
        try write(tmp.dir, path, "");
        const want = try std.fmt.allocPrint(t.allocator, "site: {s} is empty", .{path});
        defer t.allocator.free(want);
        try expectRefusal(tmp.dir, want);
    }
}

test "a names list without a package object is refused, naming the line" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try complete(tmp.dir);
    try write(tmp.dir, "reference/python/names.tsv", names[0] ++ "\n" ++ names[2] ++ "\n");
    try expectRefusal(tmp.dir, "site: reference/python/names.tsv has no line \"komira.pl.col\tkomira.pl.html#komira.pl.col\"");
}

test "a names line matches whole, not as a prefix of a longer line" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try complete(tmp.dir);
    try write(tmp.dir, "reference/python/names.tsv", names[0] ++ "X\n" ++ names[1] ++ "\n" ++ names[2]);
    try expectRefusal(tmp.dir, "site: reference/python/names.tsv has no line \"komira.DataFrame\tkomira.html#komira.DataFrame\"");
}
