//! A library built from its generator's output (BUCK stages the pieces): `compiled/`
//! is the source directory its `.mojoc` is compiled from, `gen/` the generator's
//! output, `platforms/<platform>/` that output for each release platform, and
//! `model`, `endpoint-ruleset` and `partitions` the generator's inputs.
const std = @import("std");
const t = std.testing;

const probe = "_layout_probe.mojo";

fn workDir() !std.fs.Dir {
    const work = try std.process.getEnvVarOwned(t.allocator, "KOMIRA_TEST_WORK");
    defer t.allocator.free(work);
    return std.fs.openDirAbsolute(work, .{});
}

/// The files under `path` (relative path to bytes), links followed.
fn readTree(a: std.mem.Allocator, root: std.fs.Dir, path: []const u8) !std.StringArrayHashMap([]const u8) {
    var files = std.StringArrayHashMap([]const u8).init(a);
    try collect(a, root, path, "", &files);
    return files;
}

fn collect(a: std.mem.Allocator, root: std.fs.Dir, path: []const u8, rel: []const u8, files: *std.StringArrayHashMap([]const u8)) !void {
    var dir = try root.openDir(path, .{ .iterate = true });
    defer dir.close();
    var it = dir.iterate();
    while (try it.next()) |e| {
        const sub = try std.fs.path.join(a, &.{ path, e.name });
        const name = if (rel.len == 0) try a.dupe(u8, e.name) else try std.fs.path.join(a, &.{ rel, e.name });
        if ((try root.statFile(sub)).kind == .directory) {
            try collect(a, root, sub, name, files);
        } else {
            try files.put(name, try root.readFileAlloc(a, sub, 1 << 26));
        }
    }
}

/// Holds `got` to exactly the files of `want`, byte for byte.
fn expectSame(want: std.StringArrayHashMap([]const u8), got: std.StringArrayHashMap([]const u8)) !void {
    for (want.keys(), want.values()) |name, bytes| {
        const other = got.get(name) orelse {
            std.debug.print("missing: {s}\n", .{name});
            return error.Missing;
        };
        if (!std.mem.eql(u8, bytes, other)) {
            std.debug.print("differs: {s}\n", .{name});
            return error.Differs;
        }
    }
    try t.expectEqual(want.count(), got.count());
}

/// Whether the header of `module` (its leading comment lines) pins the input
/// `name` at the sha256 of `bytes`.
fn pins(a: std.mem.Allocator, module: []const u8, name: []const u8, bytes: []const u8) !bool {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    const want = try std.fmt.allocPrint(a, "# input {s} sha256:{s}", .{ name, std.fmt.bytesToHex(digest, .lower) });
    var lines = std.mem.splitScalar(u8, module, '\n');
    while (lines.next()) |l| {
        if (!std.mem.startsWith(u8, l, "#")) return false;
        if (std.mem.eql(u8, l, want)) return true;
    }
    return false;
}

test "the library is compiled from its generator's output: every file but the layout probe, which is its first test, and no other" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var root = try workDir();
    defer root.close();
    var gen = try readTree(a, root, "gen");
    try t.expect(gen.orderedRemove(probe));
    try t.expect(gen.contains("aws_logs.mojo"));
    try expectSame(gen, try readTree(a, root, "compiled"));
}

test "the generated module pins the bytes of the model, the ruleset and the partitions the build has now, so it is no copy of an older generation" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var root = try workDir();
    defer root.close();
    const module = try root.readFileAlloc(a, "gen/aws_logs.mojo", 1 << 26);
    const inputs = [_][2][]const u8{
        .{ "logs/2014-03-28", "model" },
        .{ "endpoint-ruleset", "endpoint-ruleset" },
        .{ "partitions", "partitions" },
    };
    for (inputs) |input| {
        const bytes = try root.readFileAlloc(a, input[1], 1 << 26);
        try t.expect(try pins(a, module, input[0], bytes));
        // An input that changed by one byte is not the one pinned.
        const changed = try std.mem.concat(a, u8, &.{ bytes, "\n" });
        try t.expect(!try pins(a, module, input[0], changed));
    }
}

test "the generator, which runs on Linux for every target platform, writes the same files byte for byte for a Linux and for a macOS build" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var root = try workDir();
    defer root.close();
    const gen = try readTree(a, root, "gen");
    try t.expect(gen.count() > 0);
    for ([_][]const u8{ "darwin-arm64", "linux-arm64", "linux-x86_64" }) |platform| {
        try expectSame(gen, try readTree(a, root, try std.fs.path.join(a, &.{ "platforms", platform })));
    }
}

test "expectSame refuses a file that differs, one that is missing and one too many" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var want = std.StringArrayHashMap([]const u8).init(a);
    try want.put("a.mojo", "a\n");
    var got = std.StringArrayHashMap([]const u8).init(a);
    try t.expectError(error.Missing, expectSame(want, got));
    try got.put("a.mojo", "b\n");
    try t.expectError(error.Differs, expectSame(want, got));
    try got.put("a.mojo", "a\n");
    try expectSame(want, got);
    try got.put("b.mojo", "b\n");
    try t.expectError(error.TestExpectedEqual, expectSame(want, got));
}
