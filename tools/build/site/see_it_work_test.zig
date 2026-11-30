//! The three "See it work" programs: what the generator needs of their
//! folders, and what it refuses.

const std = @import("std");
const site = @import("site.zig");
const sub = @import("subset.zig");
const fixture = @import("fixture.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

fn expectRefusals(a: std.mem.Allocator, in: site.Input, want: []const []const u8) !void {
    const r = try site.build(a, in);
    var same = r.files.len == 0 and r.refusals.len == want.len;
    if (same) {
        for (want, r.refusals) |w, got| same = same and std.mem.eql(u8, w, got);
    }
    if (same) return;
    for (r.refusals) |m| std.debug.print("refused: {s}\n", .{m});
    for (want) |m| std.debug.print("wanted:  {s}\n", .{m});
    return error.TestUnexpectedRefusals;
}

test "a missing folder is refused by name, and a build with no see-it-work folder names all three" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var in = fixture.input();
    in.see_it_work = fixture.SEE[0..2];
    try expectRefusals(a, in, &.{"see-it-work/polars: no such folder, with example.py and expected_output.txt"});
    in.see_it_work = fixture.SEE[1..];
    try expectRefusals(a, in, &.{"see-it-work/sql: no such folder, with example.py and expected_output.txt"});
    in.see_it_work = &.{};
    try expectRefusals(a, in, &.{
        "see-it-work/sql: no such folder, with example.py and expected_output.txt",
        "see-it-work/pandas: no such folder, with example.py and expected_output.txt",
        "see-it-work/polars: no such folder, with example.py and expected_output.txt",
    });
}

test "a folder that lacks example.py or expected_output.txt is refused, and one that is not a syntax is refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const only_output = [_]sub.File{.{ .name = "expected_output.txt", .data = "1\n" }};
    const only_example = [_]sub.File{.{ .name = "example.py", .data = "print(1)\n" }};
    var dirs = std.ArrayList(site.TaskDir).empty;
    try dirs.append(a, .{ .folder = "sql", .files = &only_output });
    try dirs.append(a, .{ .folder = "pandas", .files = &only_example });
    try dirs.append(a, .{ .folder = "polars", .files = &.{} });
    try dirs.append(a, .{ .folder = "duckdb", .files = fixture.SEE[0].files });
    var in = fixture.input();
    in.see_it_work = dirs.items;
    try expectRefusals(a, in, &.{
        "see-it-work/duckdb: not one of sql, pandas, polars",
        "see-it-work/sql: no example.py",
        "see-it-work/pandas: no expected_output.txt",
        "see-it-work/polars: no example.py",
        "see-it-work/polars: no expected_output.txt",
    });
}

test "the folders in any order give the tabs in the order SQL, pandas, polars" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var in = fixture.input();
    const reversed = [_]site.TaskDir{ fixture.SEE[2], fixture.SEE[0], fixture.SEE[1] };
    in.see_it_work = &reversed;
    const r = try fixture.built(a, in);
    const plain = try fixture.built(a, fixture.input());
    try t.expectEqualStrings(fixture.fileOf(plain, "index.html"), fixture.fileOf(r, "index.html"));
}

test "an example that does not end in a line feed is shown as whole lines" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_]sub.File{ .{ .name = "example.py", .data = "print(1)" }, .{ .name = "expected_output.txt", .data = "1" } };
    const dirs = [_]site.TaskDir{ .{ .folder = "sql", .files = &files }, fixture.SEE[1], fixture.SEE[2] };
    var in = fixture.input();
    in.see_it_work = &dirs;
    const r = try fixture.built(a, in);
    try fixture.has(fixture.fileOf(r, "index.html"), "<code class=\"language-python\">print(1)\n</code>");
    try fixture.has(fixture.fileOf(r, "index.html"), "<code class=\"language-text\">1\n</code>");
}

test "the install page shows the program the marker names, and the pandas and polars markers show theirs" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var in = fixture.input();
    in.install = "# Install\n\nsee-it-work: pandas\n";
    var r = try fixture.built(a, in);
    try t.expectEqualStrings("# Install\n\n```python\n" ++ fixture.PANDAS_EXAMPLE ++ "```\n\nOutput:\n\n```text\npandas 2\n```\n\nRun on Linux x86_64 and macOS arm64 by the build of this page.\n", fixture.fileOf(r, "install/index.md"));
    in.install = "# Install\n\nsee-it-work: polars\n";
    r = try fixture.built(a, in);
    try fixture.has(fixture.fileOf(r, "install/index.md"), "```text\npolars 3\n```\n");
}
