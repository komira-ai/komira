//! The commands as the build runs them: the files each writes, what it
//! prints, and its exit status (0, 1 refused, 2 usage or I/O).

const std = @import("std");
const cli = @import("cli.zig");
const answers = @import("answers.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

/// A directory of its own under the test run's TMPDIR (the zig_test rule
/// gives each run one), removed by `done`.
const Scratch = struct {
    parent: std.fs.Dir,
    name: []const u8,
    dir: std.fs.Dir,

    fn init(a: std.mem.Allocator, name: []const u8) !Scratch {
        const tmp = std.process.getEnvVarOwned(a, "TMPDIR") catch try a.dupe(u8, "/tmp");
        var parent = try std.fs.cwd().openDir(tmp, .{});
        const sub = try std.fmt.allocPrint(a, "llms_{s}_{d}", .{ name, std.os.linux.getpid() });
        try parent.makePath(sub);
        return .{ .parent = parent, .name = sub, .dir = try parent.openDir(sub, .{}) };
    }

    fn done(self: *Scratch) void {
        self.dir.close();
        self.parent.deleteTree(self.name) catch {};
        self.parent.close();
    }
};

const CATALOGUE =
    \\[{"rank": 1, "slug": "read-csv", "question": "How do I read a CSV file?", "status": "works", "forms": {"python": {"status": "works"}}}]
;

fn writeTree(d: std.fs.Dir, page: []const u8) !void {
    try d.writeFile(.{ .sub_path = "head.md", .data = "# komira\n\n> Summary.\n" });
    try d.writeFile(.{ .sub_path = "catalogue.json", .data = CATALOGUE });
    try d.makePath("tree/1-read-csv/sub");
    try d.writeFile(.{ .sub_path = "tree/1-read-csv/page.md", .data = page });
    try d.writeFile(.{ .sub_path = "tree/1-read-csv/example.py", .data = "print(1)\n" });
    try d.writeFile(.{ .sub_path = "tree/1-read-csv/sub/ignored.md", .data = "not read" });
    // A file at the top of the root is not a task directory.
    try d.writeFile(.{ .sub_path = "tree/BUCK", .data = "" });
}

const SITE_ARGS = [_][]const u8{ "tool", "site-text", "--base", "https://komira.dev", "--head", "head.md", "--head-display", "python/docs/tasks/llms_head.md", "--catalogue", "catalogue.json", "--catalogue-display=docs/tasks/catalogue.json", "--root", "tree", "--tree-display", "python/docs/tasks", "--out-dir", "out/site", "--page", "/", "--page=/install/" };

test "site-text writes the site's text for machines into --out-dir" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try Scratch.init(a, "site");
    defer tmp.done();
    try writeTree(tmp.dir, "# How do I read a CSV file?\n\nRead it.\n");
    const o = cli.run(a, tmp.dir, &SITE_ARGS);
    try t.expectEqualStrings("", o.stdout);
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectEqualStrings("# How do I read a CSV file?\n\nRead it.\n", try tmp.dir.readFileAlloc(a, "out/site/tasks/read-csv/index.md", 1 << 20));
    try t.expectEqualStrings("# komira\n\n> Summary.\n\n## Tasks\n\n- [How do I read a CSV file?](https://komira.dev/tasks/read-csv/index.md): Read it.\n", try tmp.dir.readFileAlloc(a, "out/site/llms.txt", 1 << 20));
    try t.expectEqualStrings("# komira\n\n> Summary.\n\n## How do I read a CSV file?\n\nPage: https://komira.dev/tasks/read-csv/\n\nRead it.\n", try tmp.dir.readFileAlloc(a, "out/site/llms-full.txt", 1 << 20));
    try t.expect(std.mem.indexOf(u8, try tmp.dir.readFileAlloc(a, "out/site/sitemap.xml", 1 << 20), "<loc>https://komira.dev/install/</loc>") != null);
    try t.expectEqualStrings("User-agent: *\nAllow: /\n\nSitemap: https://komira.dev/sitemap.xml\n", try tmp.dir.readFileAlloc(a, "out/site/robots.txt", 1 << 20));
    // Exactly those files.
    var top = try tmp.dir.openDir("out/site", .{ .iterate = true });
    defer top.close();
    var walker = try top.walk(a);
    var n: usize = 0;
    while (try walker.next()) |e| {
        if (e.kind == .file) n += 1;
    }
    try t.expectEqual(@as(usize, 5), n);
}

test "site-text writes each file a page links beside its copy, byte for byte, and links it by its URL" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try Scratch.init(a, "site_linked");
    defer tmp.done();
    try writeTree(tmp.dir, "# How do I read a CSV file?\n\nRead it.\n\nThe program is [example.py](example.py); it prints [expected_output.txt](expected_output.txt).\n");
    try tmp.dir.writeFile(.{ .sub_path = "tree/1-read-csv/expected_output.txt", .data = "1\n" });
    const o = cli.run(a, tmp.dir, &SITE_ARGS);
    try t.expectEqualStrings("", o.stdout);
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectEqualStrings("print(1)\n", try tmp.dir.readFileAlloc(a, "out/site/tasks/read-csv/example.py", 1 << 20));
    try t.expectEqualStrings("1\n", try tmp.dir.readFileAlloc(a, "out/site/tasks/read-csv/expected_output.txt", 1 << 20));
    try t.expectEqualStrings(
        "# How do I read a CSV file?\n\nRead it.\n\n" ++
            "The program is [example.py](https://komira.dev/tasks/read-csv/example.py); it prints [expected_output.txt](https://komira.dev/tasks/read-csv/expected_output.txt).\n" ++
            "\n```python\nprint(1)\n```\n\n```text\n1\n```\n",
        try tmp.dir.readFileAlloc(a, "out/site/tasks/read-csv/index.md", 1 << 20),
    );
    // The five files of a page that links none, and the two it links.
    var top = try tmp.dir.openDir("out/site", .{ .iterate = true });
    defer top.close();
    var walker = try top.walk(a);
    var n: usize = 0;
    while (try walker.next()) |e| {
        if (e.kind == .file) n += 1;
    }
    try t.expectEqual(@as(usize, 7), n);
}

test "site-text refused prints every refusal, exits 1 and writes nothing" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try Scratch.init(a, "site_refused");
    defer tmp.done();
    try writeTree(tmp.dir, "# Another question?\n\nRead it.\n");
    const o = cli.run(a, tmp.dir, &SITE_ARGS);
    try t.expectEqual(@as(u8, 1), o.code);
    try t.expectEqualStrings("python/docs/tasks/1-read-csv/page.md:1: the title is not \"# How do I read a CSV file?\", the catalogue's question\n", o.stdout);
    try t.expectError(error.FileNotFound, tmp.dir.access("out", .{}));
}

test "site-text cannot read its files or write its output: exit 2" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try Scratch.init(a, "site_io");
    defer tmp.done();
    // Nothing written yet: the head is the first file read.
    var o = cli.run(a, tmp.dir, &SITE_ARGS);
    try t.expectEqual(@as(u8, 2), o.code);
    try t.expectEqualStrings("llms: cannot read head.md: FileNotFound\n", o.stdout);
    try tmp.dir.writeFile(.{ .sub_path = "head.md", .data = "# komira\n\n> Summary.\n" });
    o = cli.run(a, tmp.dir, &SITE_ARGS);
    try t.expectEqualStrings("llms: cannot read catalogue.json: FileNotFound\n", o.stdout);
    try tmp.dir.writeFile(.{ .sub_path = "catalogue.json", .data = CATALOGUE });
    o = cli.run(a, tmp.dir, &SITE_ARGS);
    try t.expectEqual(@as(u8, 2), o.code);
    try t.expectEqualStrings("llms: cannot read the task directories of tree: FileNotFound\n", o.stdout);
    try writeTree(tmp.dir, "# How do I read a CSV file?\n\nRead it.\n");
    // --out-dir under a file cannot be made.
    try tmp.dir.writeFile(.{ .sub_path = "out", .data = "a file" });
    o = cli.run(a, tmp.dir, &SITE_ARGS);
    try t.expectEqual(@as(u8, 2), o.code);
    try t.expect(std.mem.startsWith(u8, o.stdout, "llms: cannot write out/site/tasks/read-csv/index.md: "));
}

const QUESTIONS_CATALOGUE =
    \\[{"slug": "a", "forms": {"python": {"status": "works"}}}]
;

fn questions(a: std.mem.Allocator, n: usize) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    try out.print(a, "{s}\n", .{answers.QUESTIONS_HEADER});
    for (1..n + 1) |i| try out.print(a, "q{d:0>2}\t{s}\tHow?\tkomira?\n", .{ i, if (i == 1) "a" else "none" });
    return out.items;
}

test "answers-check writes the summary, or prints the refusals and exits 1" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try Scratch.init(a, "answers");
    defer tmp.done();
    try tmp.dir.writeFile(.{ .sub_path = "catalogue.json", .data = QUESTIONS_CATALOGUE });
    // One row only: the slug a; the summary of no round.
    var one = std.ArrayList(u8).empty;
    try one.print(a, "{s}\nq01\ta\tHow?\tkomira?\n", .{answers.QUESTIONS_HEADER});
    try tmp.dir.writeFile(.{ .sub_path = "questions.tsv", .data = one.items });
    const args = [_][]const u8{ "tool", "answers-check", "--questions", "questions.tsv", "--questions-display", "docs/llm_answers/questions.tsv", "--catalogue", "catalogue.json", "--catalogue-display", "docs/tasks/catalogue.json", "--out", "summary.md" };
    var o = cli.run(a, tmp.dir, &args);
    try t.expectEqual(@as(u8, 1), o.code);
    try t.expectEqualStrings("docs/llm_answers/questions.tsv: 1 questions, not 20\n", o.stdout);
    try t.expectError(error.FileNotFound, tmp.dir.access("summary.md", .{}));
    // Twenty rows naming slugs that are not shown: one refusal per row but the first.
    try tmp.dir.writeFile(.{ .sub_path = "questions.tsv", .data = try questions(a, 20) });
    o = cli.run(a, tmp.dir, &args);
    try t.expectEqual(@as(u8, 1), o.code);
    try t.expectEqual(@as(usize, 19), std.mem.count(u8, o.stdout, "none is not a catalogue entry"));
}

test "answers-check reads each --round NAME=F" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try Scratch.init(a, "answers_rounds");
    defer tmp.done();
    var cat = std.ArrayList(u8).empty;
    try cat.appendSlice(a, "[");
    for (1..21) |i| try cat.print(a, "{s}{{\"slug\": \"s{d}\", \"forms\": {{\"python\": {{\"status\": \"works\"}}}}}}", .{ if (i == 1) "" else ",", i });
    try cat.appendSlice(a, "]");
    try tmp.dir.writeFile(.{ .sub_path = "catalogue.json", .data = cat.items });
    var q = std.ArrayList(u8).empty;
    try q.print(a, "{s}\n", .{answers.QUESTIONS_HEADER});
    for (1..21) |i| try q.print(a, "q{d:0>2}\ts{d}\tHow?\tkomira?\n", .{ i, i });
    try tmp.dir.writeFile(.{ .sub_path = "questions.tsv", .data = q.items });
    try tmp.dir.writeFile(.{ .sub_path = "r.tsv", .data = answers.ROUND_HEADER ++ "\nq01\topen\tChatGPT\tm\ton\t1\tno\tno\tno-code\t-\t\n" });
    const args = [_][]const u8{ "tool", "answers-check", "--questions", "questions.tsv", "--questions-display", "q.tsv", "--catalogue", "catalogue.json", "--catalogue-display", "c.json", "--out", "summary.md", "--round", "rounds/2026-12-01.tsv=r.tsv" };
    var o = cli.run(a, tmp.dir, &args);
    try t.expectEqualStrings("", o.stdout);
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expect(std.mem.indexOf(u8, try tmp.dir.readFileAlloc(a, "summary.md", 1 << 20), "## 2026-12-01\n") != null);
    // A round that cannot be read, and one that is not NAME=F.
    var bad = args;
    bad[bad.len - 1] = "rounds/2026-12-01.tsv=missing.tsv";
    o = cli.run(a, tmp.dir, &bad);
    try t.expectEqual(@as(u8, 2), o.code);
    try t.expectEqualStrings("llms: cannot read missing.tsv: FileNotFound\n", o.stdout);
    for ([_][]const u8{ "r.tsv", "=r.tsv", "name=" }) |r| {
        bad[bad.len - 1] = r;
        o = cli.run(a, tmp.dir, &bad);
        try t.expectEqual(@as(u8, 2), o.code);
        try t.expect(std.mem.startsWith(u8, o.stdout, try std.fmt.allocPrint(a, "llms: --round {s} is not NAME=F\n", .{r})));
    }
    // The questions or the catalogue cannot be read, the summary cannot be written.
    var io = args;
    io[3] = "missing.tsv";
    try t.expectEqualStrings("llms: cannot read missing.tsv: FileNotFound\n", cli.run(a, tmp.dir, &io).stdout);
    io = args;
    io[7] = "missing.json";
    try t.expectEqualStrings("llms: cannot read missing.json: FileNotFound\n", cli.run(a, tmp.dir, &io).stdout);
    io = args;
    io[11] = "nowhere/summary.md";
    try tmp.dir.writeFile(.{ .sub_path = "nowhere", .data = "a file" });
    o = cli.run(a, tmp.dir, &io);
    try t.expectEqual(@as(u8, 2), o.code);
    try t.expect(std.mem.startsWith(u8, o.stdout, "llms: cannot write nowhere/summary.md: "));
}

test "bad usage: exit 2 with the reason and the usage" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try Scratch.init(a, "usage");
    defer tmp.done();
    const cases = [_]struct { argv: []const []const u8, why: []const u8 }{
        .{ .argv = &.{"tool"}, .why = "no command" },
        .{ .argv = &.{ "tool", "publish" }, .why = "unknown command publish" },
        .{ .argv = &.{ "tool", "site-text", "base" }, .why = "base is not a flag" },
        .{ .argv = &.{ "tool", "site-text", "--base" }, .why = "--base needs a value" },
        .{ .argv = &.{ "tool", "site-text", "--base=" }, .why = "--base has an empty value" },
        .{ .argv = &.{ "tool", "site-text", "--colour", "x" }, .why = "unknown flag --colour" },
        .{ .argv = &.{ "tool", "site-text", "--base", "x", "--base", "y" }, .why = "--base given twice" },
        .{ .argv = &.{ "tool", "site-text", "--base", "x" }, .why = "--head is required" },
        .{ .argv = &.{ "tool", "answers-check", "--page", "/" }, .why = "unknown flag --page" },
        .{ .argv = &.{ "tool", "answers-check" }, .why = "--questions is required" },
    };
    for (cases) |c| {
        const o = cli.run(a, tmp.dir, c.argv);
        try t.expectEqual(@as(u8, 2), o.code);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "llms: {s}\n{s}", .{ c.why, cli.USAGE }), o.stdout);
    }
}
