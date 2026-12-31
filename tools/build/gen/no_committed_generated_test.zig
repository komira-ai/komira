//! The cases of //tools/build/gen:no_committed_generated, a `zig_test` run as a build action.
//!
//! Generated sources are build outputs, and the checkout commits none: no file of the cell `komira`,
//! nor of the cell `tests` (tools/build/tests), is under a directory named `generated` (a path segment
//! `generated` with more after it), whichever library, mopm package or none it would belong to, and
//! whether or not tools/build/gen/transition.bzl still lists the library. The one exception is a
//! directory of FORM_FIXTURES (transition.bzl; `form_fixtures.txt`, one per line), a fixture that tests
//! the committed form itself.
//!
//! `paths.txt` is every path of both cells that contains `generated/`, at its path in the checkout
//! (generated_paths.bzl); which of them is under a generated directory is `refused`'s to say. The first
//! cases run it over made-up paths; the last runs it over the real ones.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;

const DIR = "generated";

const Error = error{NotAGeneratedDir} || Allocator.Error;

/// `dir` itself when it is a directory `<path>/generated/<name>/` (or `generated/<name>/`): ends in a
/// slash, its last segment a name and the one before it `generated`.
fn generatedDir(dir: []const u8) error{NotAGeneratedDir}![]const u8 {
    if (dir.len == 0 or dir[dir.len - 1] != '/') return error.NotAGeneratedDir;
    const body = dir[0 .. dir.len - 1];
    const slash = std.mem.lastIndexOfScalar(u8, body, '/') orelse return error.NotAGeneratedDir;
    const name = body[slash + 1 ..];
    const parent = body[0..slash];
    const parent_name = parent[(if (std.mem.lastIndexOfScalar(u8, parent, '/')) |i| i + 1 else 0)..];
    if (name.len == 0 or !std.mem.eql(u8, parent_name, DIR)) return error.NotAGeneratedDir;
    return dir;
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
/// that says so; empty when there is none. `fixtures` is FORM_FIXTURES, one directory per line.
fn refused(ar: Allocator, paths: []const u8, fixtures: []const u8) Error![]const []const u8 {
    var allowed = std.ArrayList([]const u8){};
    var dirs = std.mem.splitScalar(u8, fixtures, '\n');
    while (dirs.next()) |d| if (d.len != 0) try allowed.append(ar, try generatedDir(d));

    var out = std.ArrayList([]const u8){};
    var lines = std.mem.splitScalar(u8, paths, '\n');
    next: while (lines.next()) |p| {
        if (!underGenerated(p)) continue;
        for (allowed.items) |d| if (std.mem.startsWith(u8, p, d)) continue :next;
        try out.append(ar, try refusal(ar, p));
    }
    return out.items;
}

/// The directories of `fixtures` that no path of `paths` is under.
fn fixturesWithoutFiles(ar: Allocator, paths: []const u8, fixtures: []const u8) Error![]const []const u8 {
    var out = std.ArrayList([]const u8){};
    var dirs = std.mem.splitScalar(u8, fixtures, '\n');
    while (dirs.next()) |l| {
        if (l.len == 0) continue;
        const d = try generatedDir(l);
        var lines = std.mem.splitScalar(u8, paths, '\n');
        const found = while (lines.next()) |p| {
            if (std.mem.startsWith(u8, p, d)) break true;
        } else false;
        if (!found) try out.append(ar, d);
    }
    return out.items;
}

fn expectRefused(paths: []const u8, fixtures: []const u8, want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const got = try refused(ar, paths, fixtures);
    var wanted = std.ArrayList([]const u8){};
    for (want) |p| try wanted.append(ar, try refusal(ar, p));
    try t.expectEqual(wanted.items.len, got.len);
    for (wanted.items, got) |w, g| try t.expectEqualStrings(w, g);
}

const FIXTURE = "tools/build/tests/functional/gen_tools/generated/nested_fixture/";

test "nothing under a generated directory, and no fixture, is accepted" {
    try expectRefused("", "", &.{});
    try expectRefused("src/a/a.mojo\nsrc/a/BUCK\n", "", &.{});
}

test "a committed file of a library built from its generator is refused" {
    try expectRefused("src/aws_logs/generated/aws_logs/aws_logs.mojo\n", "", &.{"src/aws_logs/generated/aws_logs/aws_logs.mojo"});
    try expectRefused("src/aws_logs/generated/aws_logs/_parts/p01.mojo\n", "", &.{"src/aws_logs/generated/aws_logs/_parts/p01.mojo"});
}

test "a committed file of a generator's own fixture is refused, whether or not transition.bzl lists it" {
    // transition.bzl is not read: a listed library's directory is refused like any other.
    const listed = "tools/build/proto-codegen/aws_query/generated/komira_aws_tiny_query/";
    try expectRefused(listed ++ "__init__.mojo\n" ++ listed ++ "_parts/p01.mojo\n", FIXTURE, &.{ listed ++ "__init__.mojo", listed ++ "_parts/p01.mojo" });
}

test "a committed file of a fixture of the tests cell is refused" {
    try expectRefused("tools/build/tests/functional/proto/generated/person_proto/person.mojo\n", FIXTURE, &.{"tools/build/tests/functional/proto/generated/person_proto/person.mojo"});
    try expectRefused("tools/build/tests/negative/mojo_aws_client/generated/env_read_cr/env_cr.mojo\n", FIXTURE, &.{"tools/build/tests/negative/mojo_aws_client/generated/env_read_cr/env_cr.mojo"});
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

test "the directory of a fixture of the committed form is accepted, and nothing beside it" {
    try expectRefused(FIXTURE ++ "a.mojo\n" ++ FIXTURE ++ "sub/b.txt\n", FIXTURE, &.{});
    // A sibling directory, a file directly in generated/, the same name in another package, and a
    // directory whose name only starts like the fixture's are not the fixture's.
    const others = "tools/build/tests/functional/gen_tools/generated/other/a.mojo\n" ++
        "tools/build/tests/functional/gen_tools/generated/a.mojo\n" ++
        "tools/build/tests/functional/proto/generated/nested_fixture/a.mojo\n" ++
        "tools/build/tests/functional/gen_tools/generated/nested_fixture_2/a.mojo\n";
    try expectRefused(others, FIXTURE, &.{
        "tools/build/tests/functional/gen_tools/generated/other/a.mojo",
        "tools/build/tests/functional/gen_tools/generated/a.mojo",
        "tools/build/tests/functional/proto/generated/nested_fixture/a.mojo",
        "tools/build/tests/functional/gen_tools/generated/nested_fixture_2/a.mojo",
    });
}

test "a fixture of the root package is generated/<name>/" {
    try expectRefused("generated/top/a.mojo\ngenerated/other/a.mojo\n", "generated/top/\n", &.{"generated/other/a.mojo"});
}

test "a fixture that is not a directory generated/<name>/ is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    // A label, no trailing slash, a directory that is not in generated/, generated/ itself, and a
    // directory deeper than generated/<name>/.
    for ([_][]const u8{
        "tests//functional/gen_tools:nested_fixture\n",
        "tools/build/tests/functional/gen_tools/generated/nested_fixture\n",
        "tools/build/tests/functional/gen_tools/nested_fixture/\n",
        "tools/build/tests/functional/gen_tools/generated/\n",
        "generated/\n",
        "/\n",
        "tools/build/tests/functional/gen_tools/generated/nested_fixture/sub/\n",
        "tools/build/tests/functional/gen_tools/pregenerated/nested_fixture/\n",
    }) |bad| try t.expectError(error.NotAGeneratedDir, refused(ar, "", bad));
}

test "a fixture with no file in the paths is found" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    try t.expectEqual(@as(usize, 0), (try fixturesWithoutFiles(ar, FIXTURE ++ "a.mojo\n", FIXTURE)).len);
    const missing = try fixturesWithoutFiles(ar, "src/a/a.mojo\n", "\n" ++ FIXTURE);
    try t.expectEqual(@as(usize, 1), missing.len);
    try t.expectEqualStrings(FIXTURE, missing[0]);
    try t.expectError(error.NotAGeneratedDir, fixturesWithoutFiles(ar, "", "nested_fixture/\n"));
}

fn read(ar: Allocator, name: []const u8) ![]const u8 {
    const work = try std.process.getEnvVarOwned(ar, "KOMIRA_TEST_WORK");
    return std.fs.cwd().readFileAlloc(ar, try std.fs.path.join(ar, &.{ work, name }), 64 << 20);
}

test "the checkout commits no generated source but the directories of FORM_FIXTURES" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const paths = try read(ar, "paths.txt");
    const fixtures = try read(ar, "form_fixtures.txt");
    // The paths are read for real, the tests cell's with them: every directory of FORM_FIXTURES, all
    // of the tests cell, is among them, so an empty paths file, or one without the tests cell, is
    // never a pass.
    try t.expect(fixtures.len != 0);
    const missing = try fixturesWithoutFiles(ar, paths, fixtures);
    for (missing) |d| std.debug.print("{s}: in FORM_FIXTURES (tools/build/gen/transition.bzl), and paths.txt has no file of it\n", .{d});
    try t.expectEqual(@as(usize, 0), missing.len);
    const got = try refused(ar, paths, fixtures);
    for (got) |m| std.debug.print("{s}\n", .{m});
    try t.expectEqual(@as(usize, 0), got.len);
}
