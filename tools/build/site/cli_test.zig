//! The command as the build runs it: the files it reads, the files it writes,
//! what it prints and its exit status.

const std = @import("std");
const cli = @import("cli.zig");
const site = @import("site.zig");
const fixture = @import("fixture.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

/// A directory of its own, made and removed by `std.testing.tmpDir`.
const Scratch = struct {
    tmp: t.TmpDir,
    dir: std.fs.Dir,

    fn init(a: std.mem.Allocator, name: []const u8) !Scratch {
        _ = a;
        _ = name;
        const tmp = t.tmpDir(.{});
        return .{ .tmp = tmp, .dir = tmp.dir };
    }

    fn done(self: *Scratch) void {
        self.tmp.cleanup();
    }
};

fn put(a: std.mem.Allocator, dir: std.fs.Dir, path: []const u8, data: []const u8) !void {
    _ = a;
    if (std.fs.path.dirname(path)) |d| try dir.makePath(d);
    try dir.writeFile(.{ .sub_path = path, .data = data });
}

/// The fixture's inputs as files under `dir`.
fn writeInputs(a: std.mem.Allocator, dir: std.fs.Dir) !void {
    const in = fixture.input();
    try put(a, dir, "in/catalogue.json", in.catalogue);
    for (in.tasks) |task| {
        for (task.files) |f| try put(a, dir, try std.fmt.allocPrint(a, "in/tasks/{s}/{s}", .{ task.folder, f.name }), f.data);
    }
    // A subdirectory of a task folder and a file beside the folders are not read.
    try put(a, dir, "in/tasks/1-read-csv-file/probe/deep.txt", "deep\n");
    try put(a, dir, "in/tasks/README.md", "# not a task\n");
    for (in.see_it_work) |program| {
        for (program.files) |f| try put(a, dir, try std.fmt.allocPrint(a, "in/see_it_work/{s}/{s}", .{ program.folder, f.name }), f.data);
    }
    try put(a, dir, "in/home.md", in.home);
    try put(a, dir, "in/install.md", in.install);
    try put(a, dir, "in/performance.md", in.performance);
    try put(a, dir, "in/results.tsv", in.results.?);
    try put(a, dir, "in/CHANGELOG.md", in.changelog);
    try put(a, dir, "in/names.tsv", in.names);
    try put(a, dir, "in/site.js", in.script);
    for (in.reference) |f| try put(a, dir, try std.fmt.allocPrint(a, "in/reference/{s}", .{f.path}), f.data);
}

fn args(out: []const u8) [29][]const u8 {
    return .{
        "generate",
        "--catalogue",
        "in/catalogue.json",
        "--tasks",
        "in/tasks",
        "--see-it-work",
        "in/see_it_work",
        "--home",
        "in/home.md",
        "--install",
        "in/install.md",
        "--performance",
        "in/performance.md",
        "--results",
        "in/results.tsv",
        "--changelog",
        "in/CHANGELOG.md",
        "--reference",
        "in/reference",
        "--names",
        "in/names.tsv",
        "--script",
        "in/site.js",
        "--base-url",
        "https://example.test",
        "--cname",
        "example.test",
        "--out",
        out,
    };
}

test "generate writes every file of the site, byte for byte what the build gives, and prints nothing" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try Scratch.init(a, "generate");
    defer tmp.done();
    try writeInputs(a, tmp.dir);
    const argv = args("out/site");
    const o = cli.run(a, tmp.dir, &argv);
    try t.expectEqualStrings("", o.stdout);
    try t.expectEqual(@as(u8, 0), o.code);
    const want = try site.build(a, fixture.input());
    try t.expectEqual(@as(usize, 0), want.refusals.len);
    for (want.files) |f| {
        const path = try std.fmt.allocPrint(a, "out/site/{s}", .{f.path});
        try t.expectEqualStrings(f.data, try tmp.dir.readFileAlloc(a, path, 1 << 24));
    }
    var count: usize = 0;
    var outdir = try tmp.dir.openDir("out/site", .{ .iterate = true });
    defer outdir.close();
    var walker = try outdir.walk(a);
    while (try walker.next()) |e| {
        if (e.kind == .file) count += 1;
    }
    try t.expectEqual(want.files.len, count);
}

test "the flags may be written --name=value, after the word generate" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try Scratch.init(a, "equals");
    defer tmp.done();
    try writeInputs(a, tmp.dir);
    const words = [_][]const u8{
        "tool",
        "generate",
        "--catalogue=in/catalogue.json",
        "--tasks=in/tasks",
        "--see-it-work=in/see_it_work",
        "--home=in/home.md",
        "--install=in/install.md",
        "--performance=in/performance.md",
        "--results=in/results.tsv",
        "--changelog=in/CHANGELOG.md",
        "--reference=in/reference",
        "--names=in/names.tsv",
        "--script=in/site.js",
        "--base-url=https://example.test",
        "--cname=example.test",
        "--out=out",
    };
    const o = cli.run(a, tmp.dir, &words);
    try t.expectEqualStrings("", o.stdout);
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectEqualStrings("example.test\n", try tmp.dir.readFileAlloc(a, "out/CNAME", 1 << 20));
}

test "inputs that are refused exit 1 with each refusal on its own line, and write nothing" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try Scratch.init(a, "refused");
    defer tmp.done();
    try writeInputs(a, tmp.dir);
    try put(a, tmp.dir, "in/names.tsv", "bad one\nbad two\n");
    const argv = args("out/site");
    const o = cli.run(a, tmp.dir, &argv);
    try t.expectEqual(@as(u8, 1), o.code);
    try t.expectEqualStrings(
        "names.tsv:1: bad one: not a qualified name, a tab and a relative URL\nnames.tsv:2: bad two: not a qualified name, a tab and a relative URL\n",
        o.stdout,
    );
    try t.expectError(error.FileNotFound, tmp.dir.access("out", .{}));
}

test "a flag that is missing, unknown, given twice, without a value, or a base URL that is not https is a usage error, exit 2" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const usage = "usage: generate --catalogue F --tasks D --see-it-work D --home F --install F --performance F --changelog F --reference D --names F --script F [--results F] --base-url URL --cname HOST --out D\n";
    var o = cli.run(a, std.fs.cwd(), &.{"generate"});
    try t.expectEqual(@as(u8, 2), o.code);
    try t.expectEqualStrings("generate: --catalogue is required\n" ++ usage, o.stdout);
    o = cli.run(a, std.fs.cwd(), &.{ "generate", "--nope", "x" });
    try t.expectEqualStrings("generate: unknown flag --nope\n" ++ usage, o.stdout);
    o = cli.run(a, std.fs.cwd(), &.{ "generate", "nope", "x" });
    try t.expectEqualStrings("generate: unknown flag nope\n" ++ usage, o.stdout);
    o = cli.run(a, std.fs.cwd(), &.{ "generate", "--out", "a", "--out", "b" });
    try t.expectEqualStrings("generate: --out given twice\n" ++ usage, o.stdout);
    o = cli.run(a, std.fs.cwd(), &.{ "generate", "--out" });
    try t.expectEqualStrings("generate: --out needs a value\n" ++ usage, o.stdout);
    var argv = args("out");
    argv[24] = "http://example.test";
    o = cli.run(a, std.fs.cwd(), &argv);
    try t.expectEqual(@as(u8, 2), o.code);
    try t.expectEqualStrings("generate: --base-url is an https:// URL\n" ++ usage, o.stdout);
}

test "an input that cannot be read is exit 2 naming the reason" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try Scratch.init(a, "unreadable");
    defer tmp.done();
    const argv = args("out");
    const o = cli.run(a, tmp.dir, &argv);
    try t.expectEqual(@as(u8, 2), o.code);
    try t.expectEqualStrings("generate: cannot read the inputs: FileNotFound\n", o.stdout);
}

test "an output directory that cannot be made, or a file that cannot be written, is exit 2 and names the directory" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try Scratch.init(a, "unwritable");
    defer tmp.done();
    try writeInputs(a, tmp.dir);
    try put(a, tmp.dir, "plain", "a file\n");
    var argv = args("plain/inside");
    var o = cli.run(a, tmp.dir, &argv);
    try t.expectEqual(@as(u8, 2), o.code);
    try t.expect(std.mem.startsWith(u8, o.stdout, "generate: cannot write plain/inside: "));
    // A directory where CNAME is to be written.
    try tmp.dir.makePath("out/CNAME");
    argv = args("out");
    o = cli.run(a, tmp.dir, &argv);
    try t.expectEqual(@as(u8, 2), o.code);
    try t.expect(std.mem.startsWith(u8, o.stdout, "generate: cannot write out: "));
}

test "without --results the site says that no run is recorded, and a refused results file is printed by its lines" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try Scratch.init(a, "results");
    defer tmp.done();
    try writeInputs(a, tmp.dir);
    const full = args("out/full");
    var without: [27][]const u8 = undefined;
    var n: usize = 0;
    var i: usize = 0;
    while (i < full.len) : (i += 1) {
        if (std.mem.eql(u8, full[i], "--results")) {
            i += 1;
            continue;
        }
        without[n] = full[i];
        n += 1;
    }
    var o = cli.run(a, tmp.dir, &without);
    try t.expectEqual(@as(u8, 0), o.code);
    const performance = try tmp.dir.readFileAlloc(a, "out/full/performance/index.html", 1 << 24);
    try fixture.has(performance, "<p>No run is recorded yet, so no numbers are shown.</p>");

    try put(a, tmp.dir, "in/results.tsv", "# cpu: x\n");
    o = cli.run(a, tmp.dir, &full);
    try t.expectEqual(@as(u8, 1), o.code);
    try t.expectEqualStrings(
        "results.tsv:2: the header has no cores\nresults.tsv:2: the header has no memory\nresults.tsv:2: the header has no os\nresults.tsv:2: the header has no python\n" ++
            "results.tsv:2: the header has no komira\nresults.tsv:2: the header has no pandas\nresults.tsv:2: the header has no polars\nresults.tsv:2: the header has no rows\n" ++
            "results.tsv:2: the header has no date\nresults.tsv:2: no header row task<TAB>library<TAB>median_ms<TAB>min_ms<TAB>max_ms<TAB>runs\n",
        o.stdout,
    );
}

test "a results file or a see-it-work folder that cannot be read is exit 2" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try Scratch.init(a, "unreadable_results");
    defer tmp.done();
    try writeInputs(a, tmp.dir);
    var argv = args("out");
    argv[14] = "in/nothing.tsv";
    var o = cli.run(a, tmp.dir, &argv);
    try t.expectEqual(@as(u8, 2), o.code);
    try t.expectEqualStrings("generate: cannot read the inputs: FileNotFound\n", o.stdout);
    argv = args("out");
    argv[6] = "in/no_such_folder";
    o = cli.run(a, tmp.dir, &argv);
    try t.expectEqual(@as(u8, 2), o.code);
    try t.expectEqualStrings("generate: cannot read the inputs: FileNotFound\n", o.stdout);
}
