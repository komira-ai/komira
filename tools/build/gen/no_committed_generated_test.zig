//! The cases of //tools/build/gen:no_committed_generated, a `zig_test` run as a build action.
//!
//! Generated sources are build outputs, and the checkout commits none: no file of the cell `komira` is
//! under a directory named `generated` (a path segment `generated` with more after it), whichever
//! library, mopm package or none it would belong to. The one exception is the directory
//! `<package>/generated/<name>/` of a library that tools/build/gen/transition.bzl still lists
//! (`committed.txt`, one label per line), which is built from it until it is converted.
//!
//! `paths.txt` is every path of the cell that contains `generated/` (generated_paths.bzl); which of them
//! is under a generated directory is `refused`'s to say. The first cases run it over made-up paths; the
//! last runs it over the real ones.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;

const DIR = "generated";

pub const Error = error{NotAKomiraLabel} || Allocator.Error;

/// The committed directory of the library `label` of the cell `komira`: `<package>/generated/<name>/`.
fn committedDir(ar: Allocator, label: []const u8) Error![]const u8 {
    const prefix = "komira//";
    if (!std.mem.startsWith(u8, label, prefix)) return error.NotAKomiraLabel;
    const rest = label[prefix.len..];
    const colon = std.mem.lastIndexOfScalar(u8, rest, ':') orelse return error.NotAKomiraLabel;
    const package = rest[0..colon];
    const name = rest[colon + 1 ..];
    if (name.len == 0) return error.NotAKomiraLabel;
    if (package.len == 0) return std.fmt.allocPrint(ar, DIR ++ "/{s}/", .{name});
    return std.fmt.allocPrint(ar, "{s}/" ++ DIR ++ "/{s}/", .{ package, name });
}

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
/// that says so; empty when there is none. `listing` is the labels of transition.bzl, one per line.
pub fn refused(ar: Allocator, paths: []const u8, listing: []const u8) Error![]const []const u8 {
    var allowed = std.ArrayList([]const u8){};
    var labels = std.mem.splitScalar(u8, listing, '\n');
    while (labels.next()) |l| if (l.len != 0) try allowed.append(ar, try committedDir(ar, l));

    var out = std.ArrayList([]const u8){};
    var lines = std.mem.splitScalar(u8, paths, '\n');
    next: while (lines.next()) |p| {
        if (!underGenerated(p)) continue;
        for (allowed.items) |d| if (std.mem.startsWith(u8, p, d)) continue :next;
        try out.append(ar, try refusal(ar, p));
    }
    return out.items;
}

/// The directories of `listing`'s libraries that no path of `paths` is under.
fn listedWithoutFiles(ar: Allocator, paths: []const u8, listing: []const u8) Error![]const []const u8 {
    var out = std.ArrayList([]const u8){};
    var labels = std.mem.splitScalar(u8, listing, '\n');
    while (labels.next()) |l| {
        if (l.len == 0) continue;
        const d = try committedDir(ar, l);
        var lines = std.mem.splitScalar(u8, paths, '\n');
        const found = while (lines.next()) |p| {
            if (std.mem.startsWith(u8, p, d)) break true;
        } else false;
        if (!found) try out.append(ar, d);
    }
    return out.items;
}

fn expectRefused(paths: []const u8, listing: []const u8, want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const got = try refused(ar, paths, listing);
    var wanted = std.ArrayList([]const u8){};
    for (want) |p| try wanted.append(ar, try refusal(ar, p));
    try t.expectEqual(wanted.items.len, got.len);
    for (wanted.items, got) |w, g| try t.expectEqualStrings(w, g);
}

const LISTED = "komira//tools/build/proto-codegen/aws_query:komira_aws_tiny_query\n";

test "nothing under a generated directory, and no list, is accepted" {
    try expectRefused("", "", &.{});
    try expectRefused("src/a/a.mojo\nsrc/a/BUCK\n", "", &.{});
}

test "a committed file of a library built from its generator is refused" {
    try expectRefused("src/aws_logs/generated/aws_logs/aws_logs.mojo\n", "", &.{"src/aws_logs/generated/aws_logs/aws_logs.mojo"});
    try expectRefused("src/aws_logs/generated/aws_logs/_parts/p01.mojo\n", "", &.{"src/aws_logs/generated/aws_logs/_parts/p01.mojo"});
}

test "a committed file in the generated output directory of a mopm package is refused" {
    try expectRefused("src/plan_proto/generated/plan_proto/plan.mojo\n", "", &.{"src/plan_proto/generated/plan_proto/plan.mojo"});
}

test "a file directly in generated/, of a package with no generated library, or of the root package, is refused" {
    try expectRefused("src/x/generated/x.mojo\n", "", &.{"src/x/generated/x.mojo"});
    try expectRefused("src/no_generator/generated/other/notes.txt\n", "", &.{"src/no_generator/generated/other/notes.txt"});
    try expectRefused("generated/a.mojo\ngenerated/lib/a.mojo\n", "", &.{ "generated/a.mojo", "generated/lib/a.mojo" });
}

test "every refused path is named, in order" {
    try expectRefused(
        "src/a/generated/a/a.mojo\nsrc/a/a.mojo\nsrc/b/generated/b/b.mojo\n",
        "",
        &.{ "src/a/generated/a/a.mojo", "src/b/generated/b/b.mojo" },
    );
}

test "a path that only resembles a generated directory is accepted" {
    try expectRefused("src/x/generated_p/y.mojo\nsrc/x/pregenerated/y.mojo\nsrc/x/generated\nsrc/x/not_generated/y\n", "", &.{});
}

test "the directory of a library transition.bzl lists is accepted, and nothing beside it" {
    const listed = "tools/build/proto-codegen/aws_query/generated/komira_aws_tiny_query/";
    try expectRefused(listed ++ "__init__.mojo\n" ++ listed ++ "_parts/p01.mojo\n", LISTED, &.{});
    // A sibling directory, a file directly in generated/, the same name in another package, and a
    // directory whose name only starts like the library's are not the listed library's.
    const others = "tools/build/proto-codegen/aws_query/generated/komira_aws_tiny_ec2/a.mojo\n" ++
        "tools/build/proto-codegen/aws_query/generated/a.mojo\n" ++
        "tools/build/proto-codegen/aws_rest_json/generated/komira_aws_tiny_query/a.mojo\n" ++
        "tools/build/proto-codegen/aws_query/generated/komira_aws_tiny_query_client/a.mojo\n";
    try expectRefused(others, LISTED, &.{
        "tools/build/proto-codegen/aws_query/generated/komira_aws_tiny_ec2/a.mojo",
        "tools/build/proto-codegen/aws_query/generated/a.mojo",
        "tools/build/proto-codegen/aws_rest_json/generated/komira_aws_tiny_query/a.mojo",
        "tools/build/proto-codegen/aws_query/generated/komira_aws_tiny_query_client/a.mojo",
    });
}

test "a listed library of the root package commits generated/<name>/" {
    try expectRefused("generated/top/a.mojo\ngenerated/other/a.mojo\n", "komira//:top\n", &.{"generated/other/a.mojo"});
}

test "a list that names something other than a library of the cell komira is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    try t.expectError(error.NotAKomiraLabel, refused(ar, "", "tests//functional/x:x\n"));
    try t.expectError(error.NotAKomiraLabel, refused(ar, "", "komira//src/a\n"));
    try t.expectError(error.NotAKomiraLabel, refused(ar, "", "komira//src/a:\n"));
}

test "a listed library with no file in the paths is found" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const listed = "tools/build/proto-codegen/aws_query/generated/komira_aws_tiny_query/";
    try t.expectEqual(@as(usize, 0), (try listedWithoutFiles(ar, listed ++ "a.mojo\n", LISTED)).len);
    const missing = try listedWithoutFiles(ar, "src/a/a.mojo\n", LISTED);
    try t.expectEqual(@as(usize, 1), missing.len);
    try t.expectEqualStrings(listed, missing[0]);
}

fn read(ar: Allocator, name: []const u8) ![]const u8 {
    const work = try std.process.getEnvVarOwned(ar, "KOMIRA_TEST_WORK");
    return std.fs.cwd().readFileAlloc(ar, try std.fs.path.join(ar, &.{ work, name }), 64 << 20);
}

test "the checkout commits no generated source but the directories transition.bzl lists" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const paths = try read(ar, "paths.txt");
    const listing = try read(ar, "committed.txt");
    // The paths are read for real: every directory the list names is among them (a listed library
    // with no directory fails its own build, so this holds), so an empty paths file is never a pass.
    const missing = try listedWithoutFiles(ar, paths, listing);
    for (missing) |d| std.debug.print("{s}: listed in tools/build/gen/transition.bzl, and paths.txt has no file of it\n", .{d});
    try t.expectEqual(@as(usize, 0), missing.len);
    const got = try refused(ar, paths, listing);
    for (got) |m| std.debug.print("{s}\n", .{m});
    try t.expectEqual(@as(usize, 0), got.len);
}
