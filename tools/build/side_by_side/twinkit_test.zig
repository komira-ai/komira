//! The cases of twinkit (twinkit.zig): the command line every twin shares, its data file, the JSON
//! of the queries, and the files `--out` writes. The twin here is a stand-in whose verdict the data
//! file chooses, so each path of `run` is taken on purpose.
const std = @import("std");
const t = std.testing;
const tk = @import("twinkit.zig");
const Owning = @import("testkit").Owning;

/// The stand-in twin: `queries` prints the `query` rows of the data (name, cell, attrs, expr), or
/// refuses the data when it holds a `bad` row; `answer` reads the data's `mode`: `accept` prints the
/// labels of the query `q` (a JSON list) one per line, `refuse` refuses with two lines, `bad` asks
/// for a query no one gave.
fn standinQueries(c: *tk.Ctx) tk.Error![]const tk.Query {
    if ((try c.all("bad")).len > 0) return c.bad("a bad row", .{});
    const rows = try c.all("query");
    const out = try c.a.alloc(tk.Query, rows.len);
    for (rows, out) |r, *o| o.* = .{ .name = r[0], .cell = r[1], .attrs = r[2], .expr = r[3] };
    return out;
}

fn standinAnswer(c: *tk.Ctx) tk.Error!tk.Verdict {
    const mode = try c.one("mode");
    if (std.mem.eql(u8, mode, "refuse")) return .{ .refused = "2 case(s) failed:\n  one" };
    if (std.mem.eql(u8, mode, "bad")) _ = try c.text("missing");
    const labels = try c.labels("q");
    var out: std.ArrayList(u8) = .empty;
    for (labels) |l| {
        try out.appendSlice(c.a, l);
        try out.append(c.a, '\n');
    }
    return .{ .accepted = out.items };
}

const STANDIN: tk.Twin = .{ .name = "standin", .queries = standinQueries, .answer = standinAnswer };

const World = struct {
    arena: std.heap.ArenaAllocator,
    tmp: std.testing.TmpDir,

    fn init() World {
        return .{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{ .iterate = true }) };
    }
    fn deinit(w: *World) void {
        w.tmp.cleanup();
        w.arena.deinit();
    }
    fn write(w: *World, path: []const u8, data: []const u8) !void {
        if (std.fs.path.dirname(path)) |d| try w.tmp.dir.makePath(d);
        try w.tmp.dir.writeFile(.{ .sub_path = path, .data = data });
    }
    /// The exit code, stdout and stderr of `run`.
    fn run(w: *World, args: []const []const u8) !struct { u8, []const u8, []const u8 } {
        const a = w.arena.allocator();
        var out = std.Io.Writer.Allocating.init(a);
        var err = std.Io.Writer.Allocating.init(a);
        const code = try tk.run(a, w.tmp.dir, STANDIN, args, &out.writer, &err.writer);
        return .{ code, out.written(), err.written() };
    }
    fn ctx(w: *World, data: []const u8, inputs: []const tk.Input) !tk.Ctx {
        const a = w.arena.allocator();
        return .{ .a = a, .dir = w.tmp.dir, .data = (try tk.Data.parse(a, data)).?, .inputs = inputs };
    }
};

test "the data file: rows in order with every field, blank lines and comments skipped" {
    var w = World.init();
    defer w.deinit();
    const d = (try tk.Data.parse(w.arena.allocator(), "# a comment\n\nk\ta\tb\nother\t\nk\tc\n")).?;
    try t.expectEqual(@as(usize, 3), d.rows.len);
    try t.expectEqualStrings("k", d.rows[0].key);
    try t.expectEqual(@as(usize, 2), d.rows[0].fields.len);
    try t.expectEqualStrings("b", d.rows[0].fields[1]);
    try t.expectEqualStrings("", d.rows[1].fields[0]);
    try t.expectEqualStrings("c", d.rows[2].fields[0]);
}

test "the data file: a line with no tab or an empty key is refused" {
    var w = World.init();
    defer w.deinit();
    try t.expect((try tk.Data.parse(w.arena.allocator(), "k\tv\nno tab here\n")) == null);
    try t.expect((try tk.Data.parse(w.arena.allocator(), "\tv\n")) == null);
}

test "the data's rows by key: all, the first fields, and the one row a key must have" {
    var w = World.init();
    defer w.deinit();
    var c = try w.ctx("k\ta\tx\nk\tb\nsolo\tv\n", &.{});
    try t.expectEqual(@as(usize, 2), (try c.all("k")).len);
    const vs = try c.values("k");
    try t.expectEqualStrings("a", vs[0]);
    try t.expectEqualStrings("b", vs[1]);
    try t.expectEqual(@as(usize, 0), (try c.values("none")).len);
    try t.expectEqualStrings("v", try c.one("solo"));
    try t.expectError(error.BadInput, c.one("k"));
    try t.expectEqualStrings("the data holds 2 `k` rows, not one", c.why);
    try t.expectError(error.BadInput, c.one("none"));
    try t.expectEqualStrings("the data holds 0 `none` rows, not one", c.why);
}

test "a query's JSON: targets sorted by label, labels sorted, and each shape it refuses, named" {
    var w = World.init();
    defer w.deinit();
    var c = try w.ctx("", &.{
        .{ .name = "t", .text = "{\"k//b:y\": {\"buck.type\": \"r\", \"n\": 1, \"l\": [\"x\", \"y\"]}, \"k//a:x\": {}}" },
        .{ .name = "l", .text = "[\"k//b:y\", \"k//a:x\"]" },
        .{ .name = "notjson", .text = "{" },
        .{ .name = "list", .text = "[]" },
        .{ .name = "obj", .text = "{}" },
        .{ .name = "attrs", .text = "{\"k//a:x\": 1}" },
        .{ .name = "nonstring", .text = "[\"k//a:x\", 1]" },
    });
    const ts = try c.targets("t");
    try t.expectEqualStrings("k//a:x", ts[0].label);
    try t.expectEqualStrings("k//b:y", ts[1].label);
    try t.expectEqualStrings("r", tk.stringAttr(ts[1], "buck.type").?);
    try t.expect(tk.stringAttr(ts[1], "n") == null);
    try t.expect(tk.stringAttr(ts[0], "buck.type") == null);
    try t.expectEqualStrings("k//b:y", tk.find(ts, "k//b:y").?.label);
    try t.expectEqualStrings("k//a:x", tk.find(ts, "k//a:x").?.label);
    try t.expect(tk.find(ts, "k//a:w") == null);
    try t.expect(tk.find(ts, "k//c:z") == null);
    try t.expect(tk.find(&.{}, "k//c:z") == null);
    const ls = try c.labels("l");
    try t.expectEqualStrings("k//a:x", ls[0]);
    try t.expectEqualStrings("k//b:y", ls[1]);

    const refusals = [_]struct { []const u8, bool, []const u8 }{
        .{ "absent", true, "no --query absent=<file> was given" },
        .{ "notjson", true, "the query notjson is not JSON" },
        .{ "list", true, "the query list is not a JSON object of targets" },
        .{ "attrs", true, "the attributes of k//a:x in the query attrs are not an object" },
        .{ "obj", false, "the query obj is not a JSON list of labels" },
        .{ "nonstring", false, "the query nonstring is not a JSON list of labels" },
        .{ "notjson", false, "the query notjson is not JSON" },
    };
    for (refusals) |r| {
        if (r[1]) {
            try t.expectError(error.BadInput, c.targets(r[0]));
        } else {
            try t.expectError(error.BadInput, c.labels(r[0]));
        }
        try t.expectEqualStrings(r[2], c.why);
    }
}

test "a list attribute: absent is null, a list of strings is read, anything else is refused, named" {
    var w = World.init();
    defer w.deinit();
    var c = try w.ctx("", &.{.{ .name = "t", .text = "{\"k//a:x\": {\"l\": [\"x\", \"y\"], \"n\": 1, \"m\": [1]}}" }});
    const x = (try c.targets("t"))[0];
    try t.expect((try c.strings(x, "absent")) == null);
    const l = (try c.strings(x, "l")).?;
    try t.expectEqualStrings("y", l[1]);
    try t.expectError(error.BadInput, c.strings(x, "n"));
    try t.expectEqualStrings("the n of k//a:x is not a list of strings", c.why);
    try t.expectError(error.BadInput, c.strings(x, "m"));
    try t.expectEqualStrings("the m of k//a:x is not a list of strings", c.why);
}

test "the files under a directory of the checkout: nested, sorted, none when it is absent, refused when it is a file" {
    var w = World.init();
    defer w.deinit();
    try w.write("tree/k/src/b:b", "");
    try w.write("tree/k/src/a:a", "");
    try w.write("tree/k/:top", "");
    try w.tmp.dir.makePath("tree/k/empty");
    var c = try w.ctx("", &.{});
    const fs = try c.files("tree");
    try t.expectEqual(@as(usize, 3), fs.len);
    try t.expectEqualStrings("tree/k/:top", fs[0]);
    try t.expectEqualStrings("tree/k/src/a:a", fs[1]);
    try t.expectEqualStrings("tree/k/src/b:b", fs[2]);
    try t.expectEqual(@as(usize, 0), (try c.files("absent")).len);
    try t.expectError(error.BadInput, c.files("tree/k/:top"));
    try t.expectEqualStrings("cannot list tree/k/:top: NotDir", c.why);
}

test "the command line: the two forms, and every other form refused" {
    var w = World.init();
    defer w.deinit();
    const a = w.arena.allocator();
    const q = (try tk.parseArgs(a, &.{ "queries", "--data", "d" })).?;
    try t.expect(!q.answer);
    try t.expectEqualStrings("d", q.data);
    const ans = (try tk.parseArgs(a, &.{ "answer", "--query", "x=f", "--data", "d", "--out", "o", "--query", "y=g=h" })).?;
    try t.expect(ans.answer);
    try t.expectEqualStrings("o", ans.out.?);
    try t.expectEqual(@as(usize, 2), ans.queries.len);
    try t.expectEqualStrings("x", ans.queries[0][0]);
    try t.expectEqualStrings("g=h", ans.queries[1][1]);
    try t.expect((try tk.parseArgs(a, &.{ "answer", "--data", "d" })).?.out == null);
    const refused = [_][]const []const u8{
        &.{},
        &.{"other"},
        &.{"queries"},
        &.{ "queries", "--data" },
        &.{ "queries", "--data", "d", "--data", "e" },
        &.{ "queries", "--data", "d", "--out", "o" },
        &.{ "queries", "--data", "d", "--query", "x=f" },
        &.{ "answer", "--out", "o" },
        &.{ "answer", "--data", "d", "--out", "o", "--out", "p" },
        &.{ "answer", "--data", "d", "--query", "xf" },
        &.{ "answer", "--data", "d", "--query", "=f" },
        &.{ "answer", "--data", "d", "--query", "x=" },
        &.{ "answer", "--data", "d", "--query", "x=f", "--query", "x=g" },
        &.{ "answer", "--data", "d", "--other", "x" },
    };
    for (refused) |args| try t.expect((try tk.parseArgs(a, args)) == null);
}

test "queries: prints each query as a tab-separated line; a refused data file is a bad input, named" {
    var w = World.init();
    defer w.deinit();
    try w.write("d.tsv", "query\tscope\tkomira\t^(buck\\.type)$\tkomira//...\nquery\tl\ttests\t\tset(tests//a:b)\n");
    var r = try w.run(&.{ "queries", "--data", "d.tsv" });
    try t.expectEqual(@as(u8, tk.EXIT_OK), r[0]);
    try t.expectEqualStrings("scope\tkomira\t^(buck\\.type)$\tkomira//...\nl\ttests\t\tset(tests//a:b)\n", r[1]);
    try t.expectEqualStrings("", r[2]);

    try w.write("d.tsv", "bad\tx\n");
    r = try w.run(&.{ "queries", "--data", "d.tsv" });
    try t.expectEqual(@as(u8, tk.EXIT_INPUT), r[0]);
    try t.expectEqualStrings("standin: d.tsv: a bad row\n", r[2]);
}

test "answer: the verdict on stdout with exit 0, the refusal on stderr with exit 3, a bad input with exit 1" {
    var w = World.init();
    defer w.deinit();
    try w.write("q.json", "[\"k//b:y\", \"k//a:x\"]");
    try w.write("accept.tsv", "mode\taccept\n");
    try w.write("refuse.tsv", "mode\trefuse\n");
    try w.write("bad.tsv", "mode\tbad\n");
    var r = try w.run(&.{ "answer", "--data", "accept.tsv", "--query", "q=q.json" });
    try t.expectEqual(@as(u8, tk.EXIT_OK), r[0]);
    try t.expectEqualStrings("k//a:x\nk//b:y\n", r[1]);
    try t.expectEqualStrings("", r[2]);

    r = try w.run(&.{ "answer", "--data", "refuse.tsv", "--query", "q=q.json" });
    try t.expectEqual(@as(u8, tk.EXIT_REFUSED), r[0]);
    try t.expectEqualStrings("", r[1]);
    try t.expectEqualStrings("2 case(s) failed:\n  one\n", r[2]);

    r = try w.run(&.{ "answer", "--data", "bad.tsv", "--query", "q=q.json" });
    try t.expectEqual(@as(u8, tk.EXIT_INPUT), r[0]);
    try t.expectEqualStrings("standin: no --query missing=<file> was given\n", r[2]);
}

test "answer --out: each line of the verdict is an empty file under the directory, made with its parents" {
    var w = World.init();
    defer w.deinit();
    try w.write("q.json", "[\"roots/k/src/a:a\", \"test_roots/k/:t\", \"roots/k/src/b:b\", \"top\"]");
    try w.write("accept.tsv", "mode\taccept\n");
    const r = try w.run(&.{ "answer", "--data", "accept.tsv", "--query", "q=q.json", "--out", "out/dir" });
    try t.expectEqual(@as(u8, tk.EXIT_OK), r[0]);
    try t.expectEqualStrings("roots/k/src/a:a\nroots/k/src/b:b\ntest_roots/k/:t\ntop\n", r[1]);
    var c = try w.ctx("", &.{});
    const fs = try c.files("out/dir");
    try t.expectEqual(@as(usize, 4), fs.len);
    try t.expectEqualStrings("out/dir/test_roots/k/:t", fs[2]);
    // A line with no directory: a file at the top.
    try t.expectEqualStrings("out/dir/top", fs[3]);
    try t.expectEqualStrings("", try w.tmp.dir.readFileAlloc(w.arena.allocator(), "out/dir/roots/k/src/a:a", 10));
}

test "answer --out: a line that would leave the directory is refused and nothing is written" {
    var w = World.init();
    defer w.deinit();
    try w.write("accept.tsv", "mode\taccept\n");
    for ([_][]const u8{ "/abs", "a//b", "a/../b", "./a", "a/.", ".." }) |line| {
        const json = try std.fmt.allocPrint(w.arena.allocator(), "[\"ok/x\", \"{s}\"]", .{line});
        try w.write("q.json", json);
        const r = try w.run(&.{ "answer", "--data", "accept.tsv", "--query", "q=q.json", "--out", "out" });
        try t.expectEqual(@as(u8, tk.EXIT_INPUT), r[0]);
        try t.expectEqualStrings("", r[1]);
        const want = try std.fmt.allocPrint(w.arena.allocator(), "standin: will not write `{s}`: a path under --out is relative, with no empty, `.` or `..` part\n", .{line});
        try t.expectEqualStrings(want, r[2]);
        var c = try w.ctx("", &.{});
        try t.expectEqual(@as(usize, 0), (try c.files("out")).len);
    }
}

test "answer --out: a directory that cannot be made ends the run with that error, no verdict" {
    var w = World.init();
    defer w.deinit();
    try w.write("q.json", "[\"a/b/c\"]");
    try w.write("accept.tsv", "mode\taccept\n");
    try w.write("taken", "a file");
    try t.expectError(error.NotDir, w.run(&.{ "answer", "--data", "accept.tsv", "--query", "q=q.json", "--out", "taken/out" }));
    // A file where a line's parent directory must go.
    try w.write("out/a", "a file");
    try t.expectError(error.NotDir, w.run(&.{ "answer", "--data", "accept.tsv", "--query", "q=q.json", "--out", "out" }));
}

test "the inputs: usage, a data file or a query that cannot be read, a malformed data file" {
    var w = World.init();
    defer w.deinit();
    var r = try w.run(&.{"nope"});
    try t.expectEqual(@as(u8, tk.EXIT_USAGE), r[0]);
    try t.expectEqualStrings("usage: standin queries --data <file>\n       standin answer --data <file> [--query <name>=<file>]... [--out <dir>]\n", r[2]);

    r = try w.run(&.{ "queries", "--data", "absent.tsv" });
    try t.expectEqual(@as(u8, tk.EXIT_INPUT), r[0]);
    try t.expectEqualStrings("standin: cannot read absent.tsv: FileNotFound\n", r[2]);

    try w.write("d.tsv", "no tab\n");
    r = try w.run(&.{ "queries", "--data", "d.tsv" });
    try t.expectEqual(@as(u8, tk.EXIT_INPUT), r[0]);
    try t.expectEqualStrings("standin: d.tsv: each line is `<key><TAB><field>...`\n", r[2]);

    try w.write("d.tsv", "mode\taccept\n");
    r = try w.run(&.{ "answer", "--data", "d.tsv", "--query", "q=absent.json" });
    try t.expectEqual(@as(u8, tk.EXIT_INPUT), r[0]);
    try t.expectEqualStrings("standin: cannot read absent.json: FileNotFound\n", r[2]);
}

test "a stdout or stderr that cannot be written is an error, never a verdict" {
    var w = World.init();
    defer w.deinit();
    const a = w.arena.allocator();
    try w.write("q.json", "[\"k//a:x\"]");
    try w.write("accept.tsv", "mode\taccept\nquery\tn\tc\t\te\n");
    try w.write("refuse.tsv", "mode\trefuse\n");
    try w.write("badq.tsv", "bad\tx\n");
    try w.write("bad.tsv", "mode\tbad\n");
    try w.write("malformed.tsv", "x\n");
    const cases = [_]struct { []const []const u8, bool }{
        .{ &.{ "answer", "--data", "accept.tsv", "--query", "q=q.json" }, true },
        .{ &.{ "queries", "--data", "accept.tsv" }, true },
        .{ &.{ "answer", "--data", "refuse.tsv", "--query", "q=q.json" }, false },
        .{ &.{ "answer", "--data", "bad.tsv" }, false },
        .{ &.{ "answer", "--data", "accept.tsv", "--query", "q=q.json", "--out", "/" }, false },
        .{ &.{ "queries", "--data", "badq.tsv" }, false },
        .{ &.{ "queries", "--data", "malformed.tsv" }, false },
        .{ &.{ "queries", "--data", "absent.tsv" }, false },
        .{ &.{"usage"}, false },
    };
    for (cases) |c| {
        var none: [0]u8 = .{};
        var full = std.Io.Writer.Allocating.init(a);
        var fixed = std.Io.Writer.fixed(&none);
        if (c[1]) {
            try t.expectError(error.WriteFailed, tk.run(a, w.tmp.dir, STANDIN, c[0], &fixed, &full.writer));
        } else {
            try t.expectError(error.WriteFailed, tk.run(a, w.tmp.dir, STANDIN, c[0], &full.writer, &fixed));
        }
    }
}

fn runUnderFailures(failing: std.mem.Allocator, dir: std.fs.Dir, args: []const []const u8) !void {
    var owning = Owning.init(failing);
    defer owning.deinit();
    const a = owning.allocator();
    var out = std.Io.Writer.Allocating.init(t.allocator);
    defer out.deinit();
    var err = std.Io.Writer.Allocating.init(t.allocator);
    defer err.deinit();
    _ = try tk.run(a, dir, STANDIN, args, &out.writer, &err.writer);
}

fn ctxUnderFailures(failing: std.mem.Allocator, dir: std.fs.Dir) !void {
    var owning = Owning.init(failing);
    defer owning.deinit();
    const a = owning.allocator();
    var c: tk.Ctx = .{ .a = a, .dir = dir, .data = (try tk.Data.parse(a, "k\ta\n")).?, .inputs = &.{
        .{ .name = "t", .text = "{\"k//a:x\": {\"l\": [\"x\"], \"n\": 1}}" },
        .{ .name = "notobj", .text = "{\"k//a:x\": 1}" },
        .{ .name = "notjson", .text = "{" },
        .{ .name = "list", .text = "[]" },
    } };
    _ = try c.values("k");
    const x = (try c.targets("t"))[0];
    _ = try c.strings(x, "l");
    _ = try c.files("tree");
    // A refusal's message is allocated too: OutOfMemory there, BadInput otherwise.
    _ = c.one("none") catch |e| switch (e) {
        error.OutOfMemory => return e,
        error.BadInput => "",
    };
    _ = c.targets("notobj") catch |e| switch (e) {
        error.OutOfMemory => return e,
        error.BadInput => @as([]const tk.Target, &.{}),
    };
    // Each other refusal, each with a message of its own form.
    const refusals = [_]*const fn (*tk.Ctx) tk.Error!void{
        struct {
            fn f(cx: *tk.Ctx) tk.Error!void {
                _ = try cx.text("missing");
            }
        }.f,
        struct {
            fn f(cx: *tk.Ctx) tk.Error!void {
                _ = try cx.labels("notjson");
            }
        }.f,
        struct {
            fn f(cx: *tk.Ctx) tk.Error!void {
                _ = try cx.targets("list");
            }
        }.f,
        struct {
            fn f(cx: *tk.Ctx) tk.Error!void {
                _ = try cx.labels("notobj");
            }
        }.f,
        struct {
            fn f(cx: *tk.Ctx) tk.Error!void {
                _ = try cx.files("afile");
            }
        }.f,
        struct {
            fn f(cx: *tk.Ctx) tk.Error!void {
                _ = try cx.strings((try cx.targets("t"))[0], "n");
            }
        }.f,
    };
    for (refusals) |f| f(&c) catch |e| switch (e) {
        error.OutOfMemory => return e,
        error.BadInput => {},
    };
}

test "an allocation that fails at any point ends with OutOfMemory, never a verdict" {
    var w = World.init();
    defer w.deinit();
    try w.write("q.json", "[\"k//b:y\", \"k//a:x\"]");
    try w.write("accept.tsv", "mode\taccept\nquery\tn\tc\t\te\n");
    try w.write("refuse.tsv", "mode\trefuse\n");
    try w.write("bad.tsv", "mode\tbad\n");
    try w.write("badq.tsv", "bad\tx\n");
    try w.write("tree/k/src/a:a", "");
    try w.write("afile", "a file");
    const cases = [_][]const []const u8{
        &.{ "answer", "--data", "accept.tsv", "--query", "q=q.json", "--out", "out" },
        &.{ "answer", "--data", "refuse.tsv", "--query", "q=q.json" },
        &.{ "answer", "--data", "bad.tsv" },
        &.{ "queries", "--data", "accept.tsv" },
        &.{ "queries", "--data", "badq.tsv" },
        &.{"usage"},
    };
    for (cases) |args| try t.checkAllAllocationFailures(t.allocator, runUnderFailures, .{ w.tmp.dir, args });
    try t.checkAllAllocationFailures(t.allocator, ctxUnderFailures, .{w.tmp.dir});
}
