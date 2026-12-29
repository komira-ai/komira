//! The cases of skill_links (skill_links.zig): what a page links, the refusals of a skill's text
//! against its tested examples, the refusals of a site's skills/ against the bundle, and the command.
const std = @import("std");
const t = std.testing;
const sl = @import("skill_links.zig");
const Owning = @import("testkit").Owning;

const REPO = "https://github.com/komira-ai/komira/blob/main/";

fn dests(a: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    const s = try sl.scan(a, text);
    const out = try a.alloc([]const u8, s.links.len);
    for (s.links, out) |l, *o| {
        // The offset names the destination's bytes in the text.
        try t.expectEqualStrings(l.dest, text[l.offset .. l.offset + l.dest.len]);
        o.* = try std.fmt.allocPrint(a, "{d}:{s}", .{ l.line, l.dest });
    }
    return out;
}

fn expectLines(want: []const []const u8, got: []const []const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "scan: inline links, images, autolinks and reference definitions, in page order with their lines" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\# Title
        \\See [one](a.md) and ![two](b.png "title"), then [three](<c d.md>).
        \\An autolink <https://example.com/x> and a [ref].
        \\   [ref]: https://example.com/ref
        \\    [code]: not-a-definition
        \\[empty]:
        \\[anchor](#top)
        \\
        \\a <not-a-url> here
        \\[bad](<never closed
        \\ends with a backtick `
        \\[x](
        \\[t]: https://example.com/t "title"
        \\```
    ;
    try expectLines(&.{
        "2:a.md",
        "2:b.png",
        "2:c d.md",
        "3:https://example.com/x",
        "4:https://example.com/ref",
        "7:#top",
        "13:https://example.com/t",
    }, try dests(a, text));
    try t.expectEqual(@as(usize, 0), (try sl.scan(a, text)).bare.len);
}

test "scan: nothing in a fenced block or a code span is a link, and a fence closes only on its own kind" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\```sh
        \\[in](fence.md) https://example.com/in-fence
        \\~~~
        \\```~~~
        \\```` not a close: text after it
        \\still in [it](fence.md)
        \\`````
        \\after [out](out.md) and `[span](span.md) https://example.com/span` and ``a ` [b](b.md)``
        \\~~~~
        \\[tilde](t.md)
        \\~~~
        \\~~~~~
        \\an unclosed `` span [x](x.md)
        \\
        \\``not a fence`` [y](y.md)
    ;
    try expectLines(&.{ "8:out.md", "13:x.md", "15:y.md" }, try dests(a, text));
    try t.expectEqual(@as(usize, 0), (try sl.scan(a, text)).bare.len);
}

test "scan: a URL outside a link is bare, once per line; one inside a link is held" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\held [x](https://example.com/a) and <http://example.com/b>
        \\bare https://example.com/c and http://example.com/d
        \\[open](https://example.com/never-closed
        \\[text https://example.com/e](https://example.com/e)
    ;
    const s = try sl.scan(a, text);
    try expectLines(&.{ "1:https://example.com/a", "1:http://example.com/b", "4:https://example.com/e" }, try dests(a, text));
    try t.expectEqualSlices(usize, &.{ 2, 3, 4 }, s.bare);
}

const EXAMPLES = [_]sl.Example{
    .{ .name = "doc_examples_1-read-csv-file", .files = &.{
        "python/docs/tasks/1-read-csv-file/example.py",
        "python/docs/tasks/1-read-csv-file/expected_output.txt",
    } },
    .{ .name = "doc_examples_15-read-parquet-file", .files = &.{"python/docs/tasks/15-read-parquet-file/example.py"} },
};

test "checkLinks: every link a file of a tested example or an anchor, every example linked, is no refusal" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const text =
        \\# komira
        \\[read](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/1-read-csv-file/example.py),
        \\[output](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/1-read-csv-file/expected_output.txt),
        \\[parquet](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/15-read-parquet-file/example.py),
        \\[up](#komira)
    ;
    try expectLines(&.{}, try sl.checkLinks(arena.allocator(), "skills/x/skill.md", text, REPO, &EXAMPLES));
}

test "checkLinks: an untested path, another link, a bare URL and an unlinked example are each refused by line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const text =
        \\[read](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/1-read-csv-file/exampl.py)
        \\[csv](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/1-read-csv-file/example.py)
        \\[page](page.md) and [site](https://komira.dev/) and [empty]()
        \\see https://github.com/komira-ai/komira/blob/main/python/docs/tasks/15-read-parquet-file/example.py
    ;
    try expectLines(&.{
        "skills/x/skill.md:1: `https://github.com/komira-ai/komira/blob/main/python/docs/tasks/1-read-csv-file/exampl.py` names no file of a tested example",
        "skills/x/skill.md:3: `page.md` is neither a file of a tested example under https://github.com/komira-ai/komira/blob/main/ nor an anchor of the page",
        "skills/x/skill.md:3: `https://komira.dev/` is neither a file of a tested example under https://github.com/komira-ai/komira/blob/main/ nor an anchor of the page",
        "skills/x/skill.md:3: `` is neither a file of a tested example under https://github.com/komira-ai/komira/blob/main/ nor an anchor of the page",
        "skills/x/skill.md:4: a URL outside a link: write it as a link to a file of a tested example",
        "skills/x/skill.md: no link names a file of the tested example doc_examples_15-read-parquet-file: link one, or take it out of the list",
    }, try sl.checkLinks(arena.allocator(), "skills/x/skill.md", text, REPO, &EXAMPLES));
}

/// A bundle and a site's skills/ that agree: the tree `x/` and the tarball `x.tar.gz`.
fn writeSkill(dir: std.fs.Dir) !void {
    try dir.makePath("x/references");
    try dir.writeFile(.{ .sub_path = "x/SKILL.md", .data = "---\nname: x\n---\n# x\n" });
    try dir.writeFile(.{ .sub_path = "x/references/a.md", .data = "# a\n" });
    try dir.writeFile(.{ .sub_path = "x.tar.gz", .data = "tarball" });
}

fn distRefusals(a: std.mem.Allocator, site: std.fs.Dir, bundle: std.fs.Dir) ![]const []const u8 {
    return (try sl.checkDist(a, site, bundle, "x")).refusals;
}

test "checkDist: the same paths, kinds and bytes is no refusal, and lists the files by path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var site = t.tmpDir(.{ .iterate = true });
    defer site.cleanup();
    var bundle = t.tmpDir(.{ .iterate = true });
    defer bundle.cleanup();
    try writeSkill(site.dir);
    try writeSkill(bundle.dir);
    const r = try sl.checkDist(arena.allocator(), site.dir, bundle.dir, "x");
    try expectLines(&.{}, r.refusals);
    try expectLines(&.{ "x.tar.gz", "x/SKILL.md", "x/references/a.md" }, r.files);
}

test "checkDist: bytes that differ, a path of one side only and a path of two kinds are each refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var site = t.tmpDir(.{ .iterate = true });
    defer site.cleanup();
    var bundle = t.tmpDir(.{ .iterate = true });
    defer bundle.cleanup();
    try writeSkill(site.dir);
    try writeSkill(bundle.dir);
    // One byte of SKILL.md edited in the site.
    try site.dir.writeFile(.{ .sub_path = "x/SKILL.md", .data = "---\nname: y\n---\n# x\n" });
    try bundle.dir.writeFile(.{ .sub_path = "x/references/b.md", .data = "# b\n" });
    try site.dir.writeFile(.{ .sub_path = "x/references/c.md", .data = "# c\n" });
    try bundle.dir.writeFile(.{ .sub_path = "x/examples", .data = "a file" });
    try site.dir.makePath("x/examples");
    try expectLines(&.{
        "x/SKILL.md: the bytes differ (20 in the bundle, 20 in the site)",
        "x/examples: a file in the bundle and a directory in the site",
        "x/references/b.md: in the bundle only",
        "x/references/c.md: in the site only",
    }, try distRefusals(arena.allocator(), site.dir, bundle.dir));
}

test "checkDist: a bundle without the skill's SKILL.md or tarball is refused though the site agrees" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var site = t.tmpDir(.{ .iterate = true });
    defer site.cleanup();
    var bundle = t.tmpDir(.{ .iterate = true });
    defer bundle.cleanup();
    try expectLines(&.{
        "x/SKILL.md: not a file of the bundle",
        "x.tar.gz: not a file of the bundle",
    }, try distRefusals(arena.allocator(), site.dir, bundle.dir));
    // A directory where the tarball should be is no file either.
    try bundle.dir.makePath("x.tar.gz");
    try site.dir.makePath("x.tar.gz");
    try expectLines(&.{
        "x/SKILL.md: not a file of the bundle",
        "x.tar.gz: not a file of the bundle",
    }, try distRefusals(arena.allocator(), site.dir, bundle.dir));
}

test "checkDist: a symbolic link on either side is neither a file nor a directory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var site = t.tmpDir(.{ .iterate = true });
    defer site.cleanup();
    var bundle = t.tmpDir(.{ .iterate = true });
    defer bundle.cleanup();
    try writeSkill(site.dir);
    try writeSkill(bundle.dir);
    try bundle.dir.symLink("SKILL.md", "x/link", .{});
    try site.dir.writeFile(.{ .sub_path = "x/link", .data = "a file" });
    try expectLines(&.{"x/link: neither a file nor a directory"}, try distRefusals(arena.allocator(), site.dir, bundle.dir));
}

fn runOf(a: std.mem.Allocator, dir: std.fs.Dir, args: []const []const u8, buf: []u8) !struct { u8, []const u8 } {
    var w = std.Io.Writer.fixed(buf);
    const code = try sl.run(a, dir, args, &w);
    return .{ code, w.buffered() };
}

const SKILL =
    \\# x
    \\[csv](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/1-read-csv-file/example.py)
    \\
;

test "the command links: exit 0 and the examples written; 1 with the refusals and nothing written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "skill.md", .data = SKILL });
    var buf: [4096]u8 = undefined;
    const ok = [_][]const u8{
        "links",                                                            "--text",    "skill.md", "--display", "skills/x/skill.md", "--repo", REPO,
        "--example", "e1=python/docs/tasks/1-read-csv-file/example.py", "--example", "e1=python/docs/tasks/1-read-csv-file/expected_output.txt",
        "--out",     "ok.txt",
    };
    var r = try runOf(a, tmp.dir, &ok, &buf);
    try t.expectEqual(@as(u8, sl.EXIT_OK), r[0]);
    try t.expectEqualStrings("", r[1]);
    try t.expectEqualStrings("e1\n", try tmp.dir.readFileAlloc(a, "ok.txt", 1024));

    const unlinked = [_][]const u8{
        "links",     "--text", "skill.md", "--display", "skills/x/skill.md", "--repo", REPO, "--out", "no.txt",
        "--example", "e1=python/docs/tasks/1-read-csv-file/example.py", "--example", "e2=python/docs/tasks/2-x/example.py",
    };
    r = try runOf(a, tmp.dir, &unlinked, &buf);
    try t.expectEqual(@as(u8, sl.EXIT_REFUSED), r[0]);
    try t.expectEqualStrings("skills/x/skill.md: no link names a file of the tested example e2: link one, or take it out of the list\n", r[1]);
    try t.expectError(error.FileNotFound, tmp.dir.access("no.txt", .{}));
}

test "the command: usage, a text that cannot be read and an out that cannot be written are exit 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "skill.md", .data = SKILL });
    var buf: [4096]u8 = undefined;
    const E = "e=python/docs/tasks/1-read-csv-file/example.py";
    const usages = [_][]const []const u8{
        &.{},
        &.{"lint"},
        &.{ "links", "--text" },
        &.{ "links", "--text", "skill.md", "--display", "d", "--repo", REPO, "--out", "o" },
        &.{ "links", "--text", "skill.md", "--display", "d", "--repo", REPO, "--example", E },
        &.{ "links", "--text", "skill.md", "--text", "skill.md", "--display", "d", "--repo", REPO, "--out", "o", "--example", E },
        &.{ "links", "--text", "skill.md", "--display", "d", "--repo", REPO, "--out", "o", "--example", E, "--other", "x" },
        &.{ "links", "--text", "skill.md", "--display", "d", "--repo", REPO, "--out", "o", "--example", "no-equals" },
        &.{ "links", "--text", "skill.md", "--display", "d", "--repo", REPO, "--out", "o", "--example", "=path" },
        &.{ "links", "--text", "skill.md", "--display", "d", "--repo", REPO, "--out", "o", "--example", "name=" },
        &.{ "in-dist", "--dist", "d", "--bundle", "b", "--skill", "x" },
        &.{ "in-dist", "--dist", "d", "--bundle", "b", "--skill", "x", "--out", "o", "--example", E },
    };
    for (usages) |args| {
        const r = try runOf(a, tmp.dir, args, &buf);
        try t.expectEqual(@as(u8, sl.EXIT_USAGE), r[0]);
        try t.expectEqualStrings(sl.USAGE, r[1]);
    }
    var r = try runOf(a, tmp.dir, &.{ "links", "--text", "missing.md", "--display", "d", "--repo", REPO, "--out", "o", "--example", E }, &buf);
    try t.expectEqual(@as(u8, sl.EXIT_USAGE), r[0]);
    try t.expectEqualStrings("skill_links: cannot read missing.md: FileNotFound\n", r[1]);
    r = try runOf(a, tmp.dir, &.{ "links", "--text", "skill.md", "--display", "d", "--repo", REPO, "--out", "no/such/dir/o", "--example", E }, &buf);
    try t.expectEqual(@as(u8, sl.EXIT_USAGE), r[0]);
    try t.expectEqualStrings("skill_links: cannot write no/such/dir/o: FileNotFound\n", r[1]);
}

test "the command in-dist: exit 0 with the files written, 1 with the refusals, 2 for a directory it cannot open" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("dist/skills");
    try tmp.dir.makePath("bundle");
    var site = try tmp.dir.openDir("dist/skills", .{});
    defer site.close();
    var bundle = try tmp.dir.openDir("bundle", .{});
    defer bundle.close();
    try writeSkill(site);
    try writeSkill(bundle);
    var buf: [4096]u8 = undefined;
    var r = try runOf(a, tmp.dir, &.{ "in-dist", "--dist", "dist", "--bundle", "bundle", "--skill", "x", "--out", "files.txt" }, &buf);
    try t.expectEqual(@as(u8, sl.EXIT_OK), r[0]);
    try t.expectEqualStrings("x.tar.gz\nx/SKILL.md\nx/references/a.md\n", try tmp.dir.readFileAlloc(a, "files.txt", 1024));

    try site.writeFile(.{ .sub_path = "x.tar.gz", .data = "other" });
    r = try runOf(a, tmp.dir, &.{ "in-dist", "--out", "no.txt", "--dist", "dist", "--bundle", "bundle", "--skill", "x" }, &buf);
    try t.expectEqual(@as(u8, sl.EXIT_REFUSED), r[0]);
    try t.expectEqualStrings("x.tar.gz: the bytes differ (7 in the bundle, 5 in the site)\n", r[1]);
    try t.expectError(error.FileNotFound, tmp.dir.access("no.txt", .{}));

    r = try runOf(a, tmp.dir, &.{ "in-dist", "--dist", "nowhere", "--bundle", "bundle", "--skill", "x", "--out", "o" }, &buf);
    try t.expectEqual(@as(u8, sl.EXIT_USAGE), r[0]);
    try t.expectEqualStrings("skill_links: cannot open nowhere/skills: FileNotFound\n", r[1]);
    r = try runOf(a, tmp.dir, &.{ "in-dist", "--dist", "dist", "--bundle", "nowhere", "--skill", "x", "--out", "o" }, &buf);
    try t.expectEqual(@as(u8, sl.EXIT_USAGE), r[0]);
    try t.expectEqualStrings("skill_links: cannot open nowhere: FileNotFound\n", r[1]);
}

/// Every kind of link and of refusal; its last link names a file of no tested example, and its last line opens a fence.
const RICH =
    \\[read](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/1-read-csv-file/example.py) [up](#top)
    \\[page](page.md) see https://example.com/bare `code` ``a ` b``
    \\   [r]: https://example.com/r "title"
    \\[typo](https://github.com/komira-ai/komira/blob/main/python/docs/tasks/1-read-csv-file/exampl.py)
    \\```
;

fn linksUnderAllocator(a: std.mem.Allocator, text: []const u8) !void {
    // Every allocation reaches the failing allocator, and none is kept past the call.
    var owning = Owning.init(a);
    defer owning.deinit();
    _ = try sl.checkLinks(owning.allocator(), "d", text, REPO, &EXAMPLES);
}

test "checkLinks: every allocation that fails ends it with OutOfMemory" {
    try t.checkAllAllocationFailures(t.allocator, linksUnderAllocator, .{RICH});
    try t.checkAllAllocationFailures(t.allocator, linksUnderAllocator, .{SKILL});
}

fn distUnderAllocator(a: std.mem.Allocator, site: std.fs.Dir, bundle: std.fs.Dir) !void {
    // Every allocation reaches the failing allocator, and none is kept past the call.
    var owning = Owning.init(a);
    defer owning.deinit();
    _ = try sl.checkDist(owning.allocator(), site, bundle, "x");
}

test "checkDist: every allocation that fails ends it with OutOfMemory, with refusals and without" {
    var site = t.tmpDir(.{ .iterate = true });
    defer site.cleanup();
    var bundle = t.tmpDir(.{ .iterate = true });
    defer bundle.cleanup();
    try writeSkill(site.dir);
    try writeSkill(bundle.dir);
    try t.checkAllAllocationFailures(t.allocator, distUnderAllocator, .{ site.dir, bundle.dir });
    try site.dir.writeFile(.{ .sub_path = "x/SKILL.md", .data = "other" });
    try bundle.dir.writeFile(.{ .sub_path = "x/references/b.md", .data = "# b\n" });
    try site.dir.writeFile(.{ .sub_path = "x/references/c.md", .data = "# c\n" });
    try bundle.dir.writeFile(.{ .sub_path = "x/examples", .data = "a file" });
    try site.dir.makePath("x/examples");
    try bundle.dir.symLink("SKILL.md", "x/link", .{});
    try site.dir.writeFile(.{ .sub_path = "x/link", .data = "a file" });
    try bundle.dir.deleteFile("x.tar.gz");
    try t.checkAllAllocationFailures(t.allocator, distUnderAllocator, .{ site.dir, bundle.dir });
}

fn runUnderAllocator(a: std.mem.Allocator, dir: std.fs.Dir, args: []const []const u8) !void {
    // Every allocation reaches the failing allocator, and none is kept past the call.
    var owning = Owning.init(a);
    defer owning.deinit();
    var buf: [4096]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    _ = try sl.run(owning.allocator(), dir, args, &w);
}

/// A directory for the command: skill.md, and a site and a bundle that agree; `differ` holds a site that does not.
fn commandDir(dir: std.fs.Dir) !void {
    try dir.writeFile(.{ .sub_path = "skill.md", .data = SKILL });
    try dir.makePath("dist/skills");
    try dir.makePath("differ/skills");
    try dir.makePath("bundle");
    inline for (.{ "dist/skills", "differ/skills", "bundle" }) |path| {
        var d = try dir.openDir(path, .{});
        defer d.close();
        try writeSkill(d);
    }
    try dir.writeFile(.{ .sub_path = "differ/skills/x.tar.gz", .data = "other" });
}

const E1 = "e1=python/docs/tasks/1-read-csv-file/example.py";

/// Each way the command ends: a verdict, a refusal, usage, an input it cannot read or open, an output it cannot write.
const COMMANDS = [_][]const []const u8{
    &.{"lint"},
    &.{ "links", "--text", "skill.md", "--display", "d", "--repo", REPO, "--out", "o.txt", "--example", E1 },
    &.{ "links", "--text", "skill.md", "--display", "d", "--repo", REPO, "--out", "o.txt", "--example", E1, "--example", "e2=p" },
    &.{ "links", "--text", "skill.md", "--display", "d", "--repo", REPO, "--out", "o.txt" },
    &.{ "links", "--text", "skill.md", "--display", "d", "--repo", REPO, "--out", "o.txt", "--example", "bad" },
    &.{ "links", "--text", "missing.md", "--display", "d", "--repo", REPO, "--out", "o.txt", "--example", E1 },
    &.{ "links", "--text", "skill.md", "--display", "d", "--repo", REPO, "--out", "no/dir/o.txt", "--example", E1 },
    &.{ "in-dist", "--dist", "dist", "--bundle", "bundle", "--skill", "x", "--out", "f.txt" },
    &.{ "in-dist", "--dist", "differ", "--bundle", "bundle", "--skill", "x", "--out", "f.txt" },
    &.{ "in-dist", "--dist", "dist", "--bundle", "bundle", "--skill", "x" },
    &.{ "in-dist", "--dist", "nowhere", "--bundle", "bundle", "--skill", "x", "--out", "f.txt" },
    &.{ "in-dist", "--dist", "dist", "--bundle", "nowhere", "--skill", "x", "--out", "f.txt" },
};

test "the command: every allocation that fails ends it with OutOfMemory, whichever way it ends" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try commandDir(tmp.dir);
    for (COMMANDS) |args| try t.checkAllAllocationFailures(t.allocator, runUnderAllocator, .{ tmp.dir, args });
}

test "the command: a stderr that cannot be written is an error, never a verdict" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try commandDir(tmp.dir);
    for (COMMANDS, 0..) |args, k| {
        var none: [0]u8 = undefined;
        var w = std.Io.Writer.fixed(&none);
        const r = sl.run(arena.allocator(), tmp.dir, args, &w);
        // The two commands that pass (a `links` and an `in-dist`) write nothing to stderr; every other way of
        // ending writes a line, which fails.
        if (k == 1 or k == 7) {
            try t.expectEqual(@as(u8, sl.EXIT_OK), try r);
        } else {
            try t.expectError(error.WriteFailed, r);
        }
    }
}
