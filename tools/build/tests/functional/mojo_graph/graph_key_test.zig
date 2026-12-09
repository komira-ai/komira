//! The key of a Mojo library's `[graph]` and of its tests' `[tests][graph]` (tools/build/mojo/graph.md), read
//! from the outputs the build made (BUCK, `graph_key_stability`):
//!
//!   - the key follows a dependency's public symbols and not its body: the users of two dependencies with
//!     the same public function and different bodies have byte-equal keys, and the user of a dependency with
//!     another function differs from them in exactly its `dep` line and its `key` line;
//!   - each part of the key is the digest it names: the indexer line is the sha256 of the pinned indexer,
//!     each `src` line the sha256 of the source under its repository path, each `dep` line the sha256 of
//!     a dependency's public.syms, and the `key` line the sha256 of every byte above it;
//!   - the default indexer lists a library's public struct and function under the label without its cell
//!     and nothing private, writes one KGFI object per source, and the tests' key follows the library's
//!     public.syms;
//!   - a `mojo_test` whose main file is not one of its `srcs` indexes both: a `src` line, a KGFI object and
//!     public symbols for each, keyed on its dependency's public.syms.
const std = @import("std");
const t = std.testing;

const Work = struct {
    arena: std.heap.ArenaAllocator,
    dir: []const u8,

    fn init() !Work {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        const dir = try std.process.getEnvVarOwned(arena.allocator(), "KOMIRA_TEST_WORK");
        return .{ .arena = arena, .dir = dir };
    }

    fn deinit(self: *Work) void {
        self.arena.deinit();
    }

    fn read(self: *Work, name: []const u8) []const u8 {
        const a = self.arena.allocator();
        const path = std.fs.path.join(a, &.{ self.dir, name }) catch @panic("oom");
        return std.fs.cwd().readFileAlloc(a, path, 1 << 26) catch |e| std.debug.panic("cannot read {s}: {s}", .{ path, @errorName(e) });
    }

    fn sha(self: *Work, bytes: []const u8) []const u8 {
        var d: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &d, .{});
        return self.arena.allocator().dupe(u8, &std.fmt.bytesToHex(d, .lower)) catch @panic("oom");
    }

    fn lines(self: *Work, text: []const u8) []const []const u8 {
        var out = std.ArrayList([]const u8).empty;
        var it = std.mem.splitScalar(u8, text, '\n');
        while (it.next()) |l| {
            if (it.index == null and l.len == 0) break;
            out.append(self.arena.allocator(), l) catch @panic("oom");
        }
        return out.items;
    }

    /// The key file's lines, after checking its form: the header, the indexer line, `doc none` before the
    /// last line, and a last line that is the digest of every byte above it.
    fn key(self: *Work, name: []const u8) []const []const u8 {
        const text = self.read(name);
        const ls = self.lines(text);
        t.expect(ls.len >= 4) catch @panic("a key has at least four lines");
        t.expectEqualStrings("graph.key 1", ls[0]) catch @panic("header");
        t.expect(std.mem.startsWith(u8, ls[1], "indexer ")) catch @panic("indexer line");
        t.expectEqualStrings("doc none", ls[ls.len - 2]) catch @panic("doc line");
        const body = text[0 .. text.len - ls[ls.len - 1].len - 1];
        const want = std.fmt.allocPrint(self.arena.allocator(), "key {s}", .{self.sha(body)}) catch @panic("oom");
        t.expectEqualStrings(want, ls[ls.len - 1]) catch @panic("key line");
        return ls;
    }
};

/// The indexes at which two keys' lines differ; the keys have the same number of lines.
fn differing(a: []const []const u8, b: []const []const u8) ![]const usize {
    try t.expectEqual(a.len, b.len);
    var out = std.ArrayList(usize).empty;
    for (a, b, 0..) |x, y, i| if (!std.mem.eql(u8, x, y)) try out.append(t.allocator, i);
    return out.toOwnedSlice(t.allocator);
}

test "a dependency's body does not move its dependents' key; its public symbols do" {
    var w = try Work.init();
    defer w.deinit();
    const a_syms = w.read("a.syms");
    try t.expectEqualStrings("public.syms 1\nbuildrules . fixture . value().\n", a_syms);
    try t.expectEqualStrings(a_syms, w.read("b.syms"));
    try t.expectEqualStrings("public.syms 1\nbuildrules . fixture . other().\n", w.read("c.syms"));

    // The two dependencies differ in their source and so in their own key.
    const d = try differing(w.key("a.key"), w.key("b.key"));
    defer t.allocator.free(d);
    try t.expectEqualSlices(usize, &.{ 2, 4 }, d);

    // Their users do not.
    const ua = w.key("user_a.key");
    try t.expectEqualStrings(w.read("user_a.key"), w.read("user_b.key"));
    const uc = w.key("user_c.key");
    const dc = try differing(ua, uc);
    defer t.allocator.free(dc);
    try t.expectEqualSlices(usize, &.{ 3, 5 }, dc);

    // The one `dep` line of each user is the digest of its dependency's public.syms.
    for ([_][2][]const u8{ .{ "user_a.key", "a.syms" }, .{ "user_c.key", "c.syms" } }) |pair| {
        const ls = w.key(pair[0]);
        try t.expectEqual(@as(usize, 6), ls.len);
        const want = try std.fmt.allocPrint(w.arena.allocator(), "dep {s}", .{w.sha(w.read(pair[1]))});
        try t.expectEqualStrings(want, ls[3]);
    }
}

test "every line of a key is the digest of what it names" {
    var w = try Work.init();
    defer w.deinit();
    const a = w.arena.allocator();
    const ls = w.key("user_a.key");
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "indexer {s}", .{w.sha(w.read("syntactic"))}), ls[1]);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "src {s} functional/mojo_graph/t21b/user/__init__.mojo", .{w.sha(w.read("user.mojo"))}), ls[2]);

    const real = w.key("real.key");
    try t.expectEqual(@as(usize, 6), real.len);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "src {s} functional/mojo_graph/real/graphreal/__init__.mojo", .{w.sha(w.read("real_init.mojo"))}), real[2]);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "src {s} functional/mojo_graph/real/graphreal/shapes.mojo", .{w.sha(w.read("real_shapes.mojo"))}), real[3]);
}

test "the default indexer lists the public symbols under the label without its cell, and nothing private" {
    var w = try Work.init();
    defer w.deinit();
    try t.expectEqualStrings(
        "public.syms 1\n" ++
            "buildrules . //functional/mojo_graph:graphreal . functional/mojo_graph/real/graphreal/shapes/Square#\n" ++
            "buildrules . //functional/mojo_graph:graphreal . functional/mojo_graph/real/graphreal/shapes/area().\n",
        w.read("real.syms"),
    );
    // One object per source, named by the source's repository path, each a KGFI object.
    for ([_][]const u8{ "real_files/functional/mojo_graph/real/graphreal/__init__.mojo.kgfi", "real_files/functional/mojo_graph/real/graphreal/shapes.mojo.kgfi" }) |f| {
        try t.expect(std.mem.startsWith(u8, w.read(f), "KGFI\x01"));
    }
    const shapes = w.read("real_files/functional/mojo_graph/real/graphreal/shapes.mojo.kgfi");
    try t.expect(std.mem.indexOf(u8, shapes, "_unused") != null);
}

test "the tests' key follows the library's public symbols" {
    var w = try Work.init();
    defer w.deinit();
    const a = w.arena.allocator();
    const ls = w.key("real_tests.key");
    try t.expectEqual(@as(usize, 6), ls.len);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "src {s} functional/mojo_graph/real/tests/test_graphreal.mojo", .{w.sha(w.read("real_test.mojo"))}), ls[2]);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "dep {s}", .{w.sha(w.read("real.syms"))}), ls[3]);
    try t.expectEqualStrings(
        "public.syms 1\nbuildrules . //functional/mojo_graph:graphreal[tests] . functional/mojo_graph/real/tests/test_graphreal/main().\n",
        w.read("real_tests.syms"),
    );
}

test "a mojo_test's graph indexes its main file beside its srcs" {
    var w = try Work.init();
    defer w.deinit();
    const a = w.arena.allocator();
    const ls = w.key("main.key");
    try t.expectEqual(@as(usize, 7), ls.len);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "src {s} functional/mojo_graph/graphmain/shape_check.mojo", .{w.sha(w.read("main_helper.mojo"))}), ls[2]);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "src {s} functional/mojo_graph/graphmain/test_graphmain.mojo", .{w.sha(w.read("main_main.mojo"))}), ls[3]);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "dep {s}", .{w.sha(w.read("real.syms"))}), ls[4]);
    try t.expectEqualStrings(
        "public.syms 1\n" ++
            "buildrules . //functional/mojo_graph:graphmain . functional/mojo_graph/graphmain/shape_check/side().\n" ++
            "buildrules . //functional/mojo_graph:graphmain . functional/mojo_graph/graphmain/test_graphmain/main().\n",
        w.read("main.syms"),
    );
    for ([_][]const u8{ "main_files/functional/mojo_graph/graphmain/shape_check.mojo.kgfi", "main_files/functional/mojo_graph/graphmain/test_graphmain.mojo.kgfi" }) |f| {
        try t.expect(std.mem.startsWith(u8, w.read(f), "KGFI\x01"));
    }
}
