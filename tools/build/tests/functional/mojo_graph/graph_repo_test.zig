//! The snapshot of a repository's graph (`graph_repo`, tools/build/mojo/graph.md), read from the output the
//! build made (BUCK, `graph_repo_layout`) for two libraries: `//functional/mojo_graph:graphreal`, which has
//! welded tests, and `//functional/mojo_graph/t21b/a:dep`, in a subpackage.
//! What the case catches:
//!   - index.tsv is its header and one `<label>\t<directory>` line per graph, sorted by label, the welded
//!     tests as `<label>[tests]` in the library's `tests/` directory;
//!   - a library's directory is its package's path and its name, and holds exactly `files/`, `public.syms`
//!     and `graph.key`, each the bytes of the library's own `[graph]` output;
//!   - the tests' directory holds the tests' outputs, not the library's;
//!   - the snapshot holds nothing else.
const std = @import("std");
const t = std.testing;

fn read(a: std.mem.Allocator, dir: []const u8, name: []const u8) ![]const u8 {
    const path = try std.fs.path.join(a, &.{ dir, name });
    return std.fs.cwd().readFileAlloc(a, path, 1 << 26);
}

/// The sorted paths of every file under `root`, relative to it.
fn walk(a: std.mem.Allocator, root: []const u8) ![]const []const u8 {
    var dir = try std.fs.cwd().openDir(root, .{ .iterate = true });
    defer dir.close();
    var it = try dir.walk(a);
    defer it.deinit();
    var out = std.ArrayList([]const u8).empty;
    while (try it.next()) |e| {
        if (e.kind == .directory) continue;
        try out.append(a, try a.dupe(u8, e.path));
    }
    std.mem.sort([]const u8, out.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    return out.items;
}

test "the snapshot's index and directories hold each graph under its label" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.process.getEnvVarOwned(a, "KOMIRA_TEST_WORK");
    const snap = try std.fs.path.join(a, &.{ work, "snapshot" });

    try t.expectEqualStrings(
        "graph_repo 1\n" ++
            "tests//functional/mojo_graph/t21b/a:dep\tfunctional/mojo_graph/t21b/a/dep\n" ++
            "tests//functional/mojo_graph:graphreal\tfunctional/mojo_graph/graphreal\n" ++
            "tests//functional/mojo_graph:graphreal[tests]\tfunctional/mojo_graph/graphreal/tests\n",
        try read(a, snap, "index.tsv"),
    );

    for ([_][3][]const u8{
        .{ "functional/mojo_graph/t21b/a/dep", "a.syms", "a.key" },
        .{ "functional/mojo_graph/graphreal", "real.syms", "real.key" },
        .{ "functional/mojo_graph/graphreal/tests", "real_tests.syms", "real_tests.key" },
    }) |unit| {
        const d = try std.fs.path.join(a, &.{ snap, unit[0] });
        try t.expectEqualStrings(try read(a, work, unit[1]), try read(a, d, "public.syms"));
        try t.expectEqualStrings(try read(a, work, unit[2]), try read(a, d, "graph.key"));
    }

    // Every file of the snapshot, so a misplaced or extra output fails by name.
    const want = [_][]const u8{
        "functional/mojo_graph/graphreal/files/functional/mojo_graph/real/graphreal/__init__.mojo.kgfi",
        "functional/mojo_graph/graphreal/files/functional/mojo_graph/real/graphreal/shapes.mojo.kgfi",
        "functional/mojo_graph/graphreal/graph.key",
        "functional/mojo_graph/graphreal/public.syms",
        "functional/mojo_graph/graphreal/tests/files/functional/mojo_graph/real/tests/test_graphreal.mojo.kgfi",
        "functional/mojo_graph/graphreal/tests/graph.key",
        "functional/mojo_graph/graphreal/tests/public.syms",
        "functional/mojo_graph/t21b/a/dep/files/functional/mojo_graph/t21b/a/dep/__init__.mojo.kgfi",
        "functional/mojo_graph/t21b/a/dep/graph.key",
        "functional/mojo_graph/t21b/a/dep/public.syms",
        "index.tsv",
    };
    const got = try walk(a, snap);
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}
