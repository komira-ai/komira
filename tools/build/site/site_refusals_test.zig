//! What the generator refuses, each with its exact message, and that a
//! refused build writes no file.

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

fn withPage(a: std.mem.Allocator, folder: []const u8, page: []const u8) ![]const site.TaskDir {
    const tasks = try a.dupe(site.TaskDir, &fixture.TASKS);
    for (tasks) |*task| {
        if (!std.mem.eql(u8, task.folder, folder)) continue;
        const files = try a.dupe(sub.File, task.files);
        for (files) |*f| {
            if (std.mem.eql(u8, f.name, "page.md")) f.data = page;
        }
        task.files = files;
    }
    return tasks;
}

test "a task folder that no catalogue entry names is refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tasks = std.ArrayList(site.TaskDir).empty;
    try tasks.appendSlice(a, &fixture.TASKS);
    try tasks.append(a, .{ .folder = "9-unknown-task", .files = fixture.TASKS[0].files });
    var in = fixture.input();
    in.tasks = tasks.items;
    try expectRefusals(a, in, &.{"9-unknown-task: no entry of catalogue.json has the slug unknown-task"});
}

test "a works or partial entry with no folder is refused, naming its rank, status and folder" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var in = fixture.input();
    in.tasks = fixture.TASKS[0..2];
    try expectRefusals(a, in, &.{"catalogue.json: rank 3: write-table-csv-file is partial and has no task folder 3-write-table-csv-file"});
}

test "a missing folder of the see-it-work task is one refusal, not a cascade" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var in = fixture.input();
    in.tasks = fixture.TASKS[1..];
    try expectRefusals(a, in, &.{
        "catalogue.json: rank 1: read-csv-file is works and has no task folder 1-read-csv-file",
    });
}

test "a link from a page to a task with no folder is refused at the page's line" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var in = fixture.input();
    in.tasks = fixture.TASKS[0..1];
    try expectRefusals(a, in, &.{
        "catalogue.json: rank 2: group-by-column-and-sum is works and has no task folder 2-group-by-column-and-sum",
        "catalogue.json: rank 3: write-table-csv-file is partial and has no task folder 3-write-table-csv-file",
        "1-read-csv-file/page.md:3: link ../2-group-by-column-and-sum/page.md: no task folder 2-group-by-column-and-sum has a page",
    });
}

test "a folder named for a gap, a folder not named rank-slug, and a folder missing one of its three files are refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const empty = [_]sub.File{.{ .name = "page.md", .data = fixture.GROUP_PAGE }};
    const no_page = [_]sub.File{ .{ .name = "example.py", .data = "print(2)\n" }, .{ .name = "expected_output.txt", .data = "2\n" } };
    var tasks = std.ArrayList(site.TaskDir).empty;
    try tasks.append(a, fixture.TASKS[0]);
    try tasks.append(a, .{ .folder = "2-group-by-column-and-sum", .files = &empty });
    try tasks.append(a, .{ .folder = "3-write-table-csv-file", .files = &no_page });
    try tasks.append(a, .{ .folder = "4-read-nested-json", .files = fixture.TASKS[0].files });
    try tasks.append(a, .{ .folder = "notafolder", .files = &.{} });
    try tasks.append(a, .{ .folder = "-x", .files = &.{} });
    try tasks.append(a, .{ .folder = "12-", .files = &.{} });
    try tasks.append(a, .{ .folder = "a1-x", .files = &.{} });
    var in = fixture.input();
    in.tasks = tasks.items;
    try expectRefusals(a, in, &.{
        "2-group-by-column-and-sum: no example.py",
        "2-group-by-column-and-sum: no expected_output.txt",
        "3-write-table-csv-file: no page.md",
        "4-read-nested-json: the catalogue entry read-nested-json is a gap, and a gap has no page",
        "notafolder: a task folder is named <rank>-<slug>",
        "-x: a task folder is named <rank>-<slug>",
        "12-: a task folder is named <rank>-<slug>",
        "a1-x: a task folder is named <rank>-<slug>",
        "1-read-csv-file/page.md:3: link ../2-group-by-column-and-sum/page.md: no task folder 2-group-by-column-and-sum has a page",
    });
}

test "a see-it-work line that names no works task is refused at its line" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const slugs = [_][]const u8{ "write-table-csv-file", "read-nested-json", "nope", "" };
    for (slugs) |slug| {
        var in = fixture.input();
        in.home = try std.fmt.allocPrint(a, "# Hero\n\nText.\n\nsee-it-work: {s}\n", .{slug});
        in.install = "# Install\n";
        try expectRefusals(a, in, &.{try std.fmt.allocPrint(a, "home.md:5: see-it-work: {s} is not the slug of a task with status works", .{slug})});
    }
    var in = fixture.input();
    in.install = "# Install\n\nsee-it-work: nope\n";
    try expectRefusals(a, in, &.{"install.md:3: see-it-work: nope is not the slug of a task with status works"});
}

test "a home page needs one see-it-work line outside a fence, and a hero heading before it" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var in = fixture.input();
    in.home = "# Hero\n\nNo example here.\n";
    try expectRefusals(a, in, &.{"home.md:1: no see-it-work: <slug> line, which names the task of the \"See it work\" section"});
    in.home = fixture.HOME ++ "\nsee-it-work: group-by-column-and-sum\n";
    try expectRefusals(a, in, &.{"home.md:9: a second see-it-work: line; the first is line 5"});
    in.home = "Just text.\n\nsee-it-work: read-csv-file\n";
    try expectRefusals(a, in, &.{"home.md:1: the first block is not a # heading, the hero sentence"});
    in.home = "see-it-work: read-csv-file\n\nText.\n";
    try expectRefusals(a, in, &.{"home.md:1: the first block is not a # heading, the hero sentence"});
    in.home = "# Hero\n\n```text\nsee-it-work: nope\n```\n\nsee-it-work: read-csv-file\n";
    const r = try fixture.built(a, in);
    try fixture.has(fixture.fileOf(r, "index.md"), "```text\nsee-it-work: nope\n```\n");
}

test "Markdown outside the subset in a page is refused with the page's file and line" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var in = fixture.input();
    in.tasks = try withPage(a, "2-group-by-column-and-sum", "# How do I group by a column and sum another column?\n\n<div>raw</div>\n");
    try expectRefusals(a, in, &.{"2-group-by-column-and-sum/page.md:3: raw HTML is outside the Markdown subset"});
    in = fixture.input();
    in.changelog = "# Changelog\n\n> quote\n";
    try expectRefusals(a, in, &.{"CHANGELOG.md:3: a block quote is outside the Markdown subset"});
    in = fixture.input();
    in.install = "# Install\n\nSee [the guide](../install.md).\n";
    try expectRefusals(a, in, &.{"install.md:3: link ../install.md: a link is an https URL, an absolute path, an #anchor or ../<folder>/page.md of a task"});
    in = fixture.input();
    in.home = "# Hero\n\n<b>x</b>\n\nsee-it-work: read-csv-file\n";
    try expectRefusals(a, in, &.{"home.md:3: raw HTML is outside the Markdown subset"});
}

test "a task page needs a question heading first and an included file, and its includes must exist" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var in = fixture.input();
    in.tasks = try withPage(a, "2-group-by-column-and-sum", "Just text.\n");
    try expectRefusals(a, in, &.{"2-group-by-column-and-sum/page.md:1: the first block is not a # heading, the task's question"});
    in.tasks = try withPage(a, "2-group-by-column-and-sum", "");
    try expectRefusals(a, in, &.{"2-group-by-column-and-sum/page.md:1: the first block is not a # heading, the task's question"});
    in.tasks = try withPage(a, "2-group-by-column-and-sum", "# Q?\n\nNo include here.\n");
    try expectRefusals(a, in, &.{"2-group-by-column-and-sum/page.md:1: the page includes no file: put <!-- include example.py --> before a fence"});
    in.tasks = try withPage(a, "2-group-by-column-and-sum", "# Q?\n\n<!-- include nope.py -->\n```python\n```\n");
    try expectRefusals(a, in, &.{"2-group-by-column-and-sum/page.md:3: include nope.py: the task directory has no such file"});
}

test "a names.tsv line that is malformed, or whose file is not in the reference, is refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var in = fixture.input();
    in.names = fixture.NAMES ++ "bad line\n";
    try expectRefusals(a, in, &.{"names.tsv:7: bad line: not a qualified name, a tab and a relative URL"});
    in.names = fixture.NAMES ++ "komira.missing\tapi/missing.html#komira.missing\n";
    try expectRefusals(a, in, &.{"names.tsv:7: api/missing.html#komira.missing: no such file in the reference"});
    in.names = fixture.NAMES ++ "komira.whole\tapi/io.html\n";
    const r = try fixture.built(a, in);
    try fixture.has(fixture.fileOf(r, "search.json"), "{\"name\":\"komira.whole\",\"url\":\"/reference/api/io.html\"}");
}

test "a reference with no index.html is refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var in = fixture.input();
    in.reference = fixture.REFERENCE[1..];
    in.names = "";
    try expectRefusals(a, in, &.{"reference: the Sphinx HTML has no index.html"});
}

test "a catalogue that cannot be read is the only refusal" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var in = fixture.input();
    in.catalogue = "[{\"rank\": 1, \"slug\": \"a\", \"category\": \"c\", \"question\": \"q\", \"status\": \"soon\"}]";
    try expectRefusals(a, in, &.{"catalogue.json: rank 1: status soon is not works, partial or gap"});
}

test "a page whose code the Markdown twin cannot hold is refused: a carriage return in an example" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tasks = try a.dupe(site.TaskDir, &fixture.TASKS);
    const files = try a.dupe(sub.File, tasks[1].files);
    for (files) |*f| {
        if (std.mem.eql(u8, f.name, "example.py")) f.data = "print(1)\rprint(2)\n";
    }
    tasks[1].files = files;
    var in = fixture.input();
    in.tasks = tasks;
    try expectRefusals(a, in, &.{"/tasks/group-by-column-and-sum/: code block 1 differs between index.md and index.html"});
}
