//! The cases of //tools/build/gen:no_committed_generated, a `zig_test` run as a build action.
//!
//! Generated sources are build outputs, and the checkout commits none: no file of the cell `komira`,
//! nor of the cell `tests` (tools/build/tests), is under a directory named `generated` (a path segment
//! `generated` with more after it), whichever library, mopm package or none it would belong to. There
//! is no exception.
//!
//! `paths.txt` is every path of both cells that contains `generated/`, at its path in the checkout, and
//! `read.txt` how many paths each cell's tree holds (generated_paths.bzl); which of the paths is under
//! a generated directory is `refused`'s to say. The first cases run it over made-up paths; the last runs
//! it over the real ones.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;

const DIR = "generated";

/// Whether `path` is under a directory named `generated`: one of its segments but the last is `generated`.
fn underGenerated(path: []const u8) bool {
    var segments = std.mem.splitScalar(u8, path, '/');
    while (segments.next()) |s| {
        if (segments.peek() == null) return false;
        if (std.mem.eql(u8, s, DIR)) return true;
    }
    return false;
}

/// What is said of `path`, a committed file under a generated directory.
fn refusal(ar: Allocator, path: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(ar, "{s}: a committed file under a generated directory; generated sources are build outputs and are not committed: delete it (tools/build/gen/README.md)", .{path});
}

/// The paths of `paths` (one per line) that are committed generated sources, each as the message
/// that says so; empty when there is none.
fn refused(ar: Allocator, paths: []const u8) Allocator.Error![]const []const u8 {
    var out = std.ArrayList([]const u8){};
    var lines = std.mem.splitScalar(u8, paths, '\n');
    while (lines.next()) |p| {
        if (underGenerated(p)) try out.append(ar, try refusal(ar, p));
    }
    return out.items;
}

/// The trees `read.txt` must say were read, by their directory in the checkout: the cell `komira`'s
/// (`.`) and the cell `tests`'s.
const TREES = [_][]const u8{ ".", "tools/build/tests" };

const ReadError = error{ Malformed, TreeNotRead, EmptyTree };

/// Holds `counts` (lines `<directory> <count>`) to name every tree of TREES with at least one path.
fn expectRead(counts: []const u8) ReadError!void {
    for (TREES) |tree| {
        var lines = std.mem.splitScalar(u8, counts, '\n');
        const count = while (lines.next()) |l| {
            if (l.len == 0) continue;
            const sp = std.mem.lastIndexOfScalar(u8, l, ' ') orelse return error.Malformed;
            if (!std.mem.eql(u8, l[0..sp], tree)) continue;
            break std.fmt.parseInt(usize, l[sp + 1 ..], 10) catch return error.Malformed;
        } else return error.TreeNotRead;
        if (count == 0) return error.EmptyTree;
    }
}

fn expectRefused(paths: []const u8, want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const got = try refused(ar, paths);
    var wanted = std.ArrayList([]const u8){};
    for (want) |p| try wanted.append(ar, try refusal(ar, p));
    try t.expectEqual(wanted.items.len, got.len);
    for (wanted.items, got) |w, g| try t.expectEqualStrings(w, g);
}

test "a checkout with nothing under a generated directory is accepted" {
    try expectRefused("", &.{});
    try expectRefused("src/a/a.mojo\nsrc/a/BUCK\n", &.{});
}

test "a committed file of a library built from its generator is refused" {
    try expectRefused("src/aws_logs/generated/aws_logs/aws_logs.mojo\n", &.{"src/aws_logs/generated/aws_logs/aws_logs.mojo"});
    try expectRefused("src/aws_logs/generated/aws_logs/_parts/p01.mojo\n", &.{"src/aws_logs/generated/aws_logs/_parts/p01.mojo"});
}

test "a committed file of a generator's own fixture is refused" {
    const fixture = "tools/build/proto-codegen/aws_query/generated/komira_aws_tiny_query/";
    try expectRefused(fixture ++ "__init__.mojo\n" ++ fixture ++ "_parts/p01.mojo\n", &.{ fixture ++ "__init__.mojo", fixture ++ "_parts/p01.mojo" });
}

test "a committed file of a fixture of the tests cell is refused" {
    try expectRefused("tools/build/tests/functional/proto/generated/person_proto/person.mojo\n", &.{"tools/build/tests/functional/proto/generated/person_proto/person.mojo"});
    try expectRefused("tools/build/tests/negative/mojo_aws_client/generated/env_read_cr/env_cr.mojo\n", &.{"tools/build/tests/negative/mojo_aws_client/generated/env_read_cr/env_cr.mojo"});
}

test "a committed file in the generated output directory of a mopm package is refused" {
    try expectRefused("src/plan_proto/generated/plan_proto/plan.mojo\n", &.{"src/plan_proto/generated/plan_proto/plan.mojo"});
}

test "a file directly in generated/, of a package with no generated library, or of the root package, is refused" {
    try expectRefused("src/x/generated/x.mojo\n", &.{"src/x/generated/x.mojo"});
    try expectRefused("src/no_generator/generated/other/notes.txt\n", &.{"src/no_generator/generated/other/notes.txt"});
    try expectRefused("generated/a.mojo\ngenerated/lib/a.mojo\n", &.{ "generated/a.mojo", "generated/lib/a.mojo" });
}

test "every refused path is named, in order" {
    try expectRefused(
        "src/a/generated/a/a.mojo\nsrc/a/a.mojo\nsrc/b/generated/b/b.mojo\n",
        &.{ "src/a/generated/a/a.mojo", "src/b/generated/b/b.mojo" },
    );
}

test "a path that only resembles a generated directory is accepted" {
    try expectRefused("src/x/generated_p/y.mojo\nsrc/x/pregenerated/y.mojo\nsrc/x/generated\nsrc/x/not_generated/y\n", &.{});
}

test "a committed generated directory is refused wherever it is, a test fixture of the tests cell included" {
    const dir = "tools/build/tests/functional/gen_tools/generated/nested_fixture/";
    try expectRefused(dir ++ "a.mojo\n" ++ dir ++ "_parts/b.mojo\n" ++ dir ++ "notes.txt\n", &.{ dir ++ "a.mojo", dir ++ "_parts/b.mojo", dir ++ "notes.txt" });
}

test "a read of both cells, each with paths, is accepted" {
    try expectRead(". 12\ntools/build/tests 3\n");
    // In any order, with no trailing newline.
    try expectRead("tools/build/tests 3\n. 12");
}

test "a read that misses a cell, finds a cell empty, or cannot be parsed is refused" {
    try t.expectError(error.TreeNotRead, expectRead(""));
    try t.expectError(error.TreeNotRead, expectRead(". 12\n"));
    try t.expectError(error.TreeNotRead, expectRead("tools/build/tests 3\n"));
    // A directory that only resembles the tests cell's is not it.
    try t.expectError(error.TreeNotRead, expectRead(". 12\ntools/build/tests/x 3\n"));
    try t.expectError(error.EmptyTree, expectRead(". 0\ntools/build/tests 3\n"));
    try t.expectError(error.EmptyTree, expectRead(". 12\ntools/build/tests 0\n"));
    try t.expectError(error.Malformed, expectRead(".12\ntools/build/tests 3\n"));
    try t.expectError(error.Malformed, expectRead(". many\ntools/build/tests 3\n"));
}

fn read(ar: Allocator, name: []const u8) ![]const u8 {
    const work = try std.process.getEnvVarOwned(ar, "KOMIRA_TEST_WORK");
    return std.fs.cwd().readFileAlloc(ar, try std.fs.path.join(ar, &.{ work, name }), 64 << 20);
}

test "the checkout commits no generated source" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    // The paths are read for real, the tests cell's with them: an empty read, or one without the
    // tests cell, is never a pass.
    expectRead(try read(ar, "read.txt")) catch |e| {
        std.debug.print("read.txt does not show both cells read, each with paths: {s}\n", .{@errorName(e)});
        return e;
    };
    const got = try refused(ar, try read(ar, "paths.txt"));
    for (got) |m| std.debug.print("{s}\n", .{m});
    try t.expectEqual(@as(usize, 0), got.len);
}
