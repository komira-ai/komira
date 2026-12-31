//! docblocks_agrees_with_readme_examples: `docs_readmes page` end to end, with the real docblocks the build pins and the Mojo
//! program set up as the build sets it up, over fixture READMEs. Each case makes the README gate's programs as the gate does
//! (tools/build/mojo/defs.bzl, `_readme_test`): the README examples tool the build pins writes the program of each example,
//! and a stand-in for the gate's build (fake_compile.zig) builds it. So the test holds what the comparison does with what
//! docblocks really finds, runs and reports, and holds docblocks' program of each block to the README examples tool's
//! program of the example, which the Mojo program runs the gate's build of: a README both read the same way agrees and
//! writes the agreement; the disagreement fixture, an example the README examples tool passed and docblocks fails, is red
//! naming the README and the line; a block whose program the gate did not build is red at its line; a fence docblocks
//! refuses is red at its line; a waiver of the --allow-file waives its line and one that waives nothing is red.
//!
//! The tools are `exec_tools` of the test (BUCK): DOCBLOCKS, DOCS_READMES, FAKE_COMPILE and README_EXAMPLES; the fixtures
//! are in KOMIRA_TEST_WORK/fixtures.

const std = @import("std");
const t = std.testing;

const Result = struct { code: u8, stdout: []const u8, stderr: []const u8 };

const Case = struct {
    arena: std.heap.ArenaAllocator,
    dir: []const u8,

    /// A directory of its own for case `name`: the fixture docs.toml, `readme` (a fixture file) at src/x/README.md, the
    /// gate's programs of that README in `programs/`, and the Mojo program's arguments file naming them.
    fn init(name: []const u8, readme: []const u8) !Case {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        errdefer arena.deinit();
        const a = arena.allocator();
        const work = try std.process.getEnvVarOwned(a, "KOMIRA_TEST_WORK");
        const fixtures = try std.fs.path.join(a, &.{ work, "fixtures" });
        const dir = try std.fs.path.join(a, &.{ work, "cases", name });
        std.fs.cwd().deleteTree(dir) catch {};
        try std.fs.cwd().makePath(try std.fs.path.join(a, &.{ dir, "src/x" }));
        var d = try std.fs.cwd().openDir(dir, .{});
        defer d.close();
        var f = try std.fs.cwd().openDir(fixtures, .{});
        defer f.close();
        try f.copyFile("docs.toml", d, "docs.toml", .{});
        try f.copyFile(readme, d, "src/x/README.md", .{});
        try gatePrograms(a, dir, d);
        try d.writeFile(.{ .sub_path = "mojo.args", .data = "@programs\n@KOMIRA_ACTION_DIR@/programs\n@runtime-lib\n@KOMIRA_ACTION_DIR@/lib\n@run\n" });
        return .{ .arena = arena, .dir = dir };
    }

    /// The README gate's programs of src/x/README.md in `programs/`, made as `_readme_test` makes them: `generate` of the
    /// README examples tool writes each example's program, `readme_x_<line>.mojo`, and the stand-in build builds each one
    /// into `readme_x_<line>` beside it.
    fn gatePrograms(a: std.mem.Allocator, dir: []const u8, d: std.fs.Dir) !void {
        try run(a, dir, &.{
            try std.process.getEnvVarOwned(a, "README_EXAMPLES"), "generate",
            "--readme",                                           "src/x/README.md",
            "--display",                                          "src/x/README.md",
            "--package",                                          "x",
            "--links",                                            "allow",
            "--out-dir",                                          "generated",
            "--examples",                                         "examples.txt",
        });
        try d.makePath("programs");
        const compile = try std.process.getEnvVarOwned(a, "FAKE_COMPILE");
        var lines = std.mem.tokenizeScalar(u8, try d.readFileAlloc(a, "examples.txt", 1 << 20), '\n');
        while (lines.next()) |line| {
            const program = try std.fmt.allocPrint(a, "readme_x_{s}.mojo", .{line});
            try d.copyFile(try std.fs.path.join(a, &.{ "generated", program }), d, try std.fs.path.join(a, &.{ "programs", program }), .{});
            try run(a, dir, &.{ compile, try std.fs.path.join(a, &.{ "programs", program }), "-o", try std.fmt.allocPrint(a, "programs/readme_x_{s}", .{line}) });
        }
    }

    /// Runs `argv` in `dir`, which must exit 0.
    fn run(a: std.mem.Allocator, dir: []const u8, argv: []const []const u8) !void {
        const r = try std.process.Child.run(.{ .allocator = a, .argv = argv, .cwd = dir, .max_output_bytes = 1 << 22 });
        switch (r.term) {
            .Exited => |x| if (x == 0) return,
            else => {},
        }
        std.debug.print("{s} ended {any}\n{s}{s}\n", .{ argv[0], r.term, r.stdout, r.stderr });
        return error.TestUnexpectedResult;
    }

    fn deinit(c: *Case) void {
        c.arena.deinit();
    }

    /// `docs_readmes page` over src/x/README.md in this case's directory, with `extra` flags after the others.
    fn page(c: *Case, extra: []const []const u8) !Result {
        const a = c.arena.allocator();
        var argv = std.ArrayList([]const u8).empty;
        try argv.appendSlice(a, &.{
            try std.process.getEnvVarOwned(a, "DOCS_READMES"), "page",
            "--docblocks",                                        try std.process.getEnvVarOwned(a, "DOCBLOCKS"),
            "--docs",                                             "docs.toml",
            "--page",                                             "src/x/README.md",
            "--shim-args",                                        "mojo.args",
            "--work",                                             "work",
            "--report",                                           "report.json",
            "--out",                                              "agree.txt",
        });
        try argv.appendSlice(a, extra);
        const r = try std.process.Child.run(.{ .allocator = a, .argv = argv.items, .cwd = c.dir, .max_output_bytes = 1 << 22 });
        return .{ .code = switch (r.term) {
            .Exited => |x| x,
            else => 255,
        }, .stdout = r.stdout, .stderr = r.stderr };
    }

    /// Writes `data` to `name` in this case's directory.
    fn write(c: *Case, name: []const u8, data: []const u8) !void {
        var d = try std.fs.cwd().openDir(c.dir, .{});
        defer d.close();
        try d.writeFile(.{ .sub_path = name, .data = data });
    }

    fn read(c: *Case, name: []const u8) ![]const u8 {
        var d = try std.fs.cwd().openDir(c.dir, .{});
        defer d.close();
        return d.readFileAlloc(c.arena.allocator(), name, 1 << 22);
    }

    fn exists(c: *Case, name: []const u8) bool {
        var d = std.fs.cwd().openDir(c.dir, .{}) catch return false;
        defer d.close();
        d.access(name, .{}) catch return false;
        return true;
    }
};

fn show(r: Result) void {
    std.debug.print("[docs_readmes exit {d}]\n{s}\n[stderr]\n{s}\n", .{ r.code, r.stdout, r.stderr });
}

fn startsWith(hay: []const u8, prefix: []const u8) bool {
    return std.mem.startsWith(u8, hay, prefix);
}

test "a README both tools read the same way agrees: every block, the two Mojo examples run by both, the agreement written" {
    var c = try Case.init("agree", "agree.md");
    defer c.deinit();
    const r = try c.page(&.{});
    if (r.code != 0) show(r);
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings("src/x/README.md: 4 blocks, 2 run by both, agree\n", try c.read("agree.txt"));
    try t.expect(c.exists("report.json"));
    try t.expect(!c.exists("work/run"));
    try t.expect(!c.exists("work/shim"));
}

test "the disagreement fixture is red, naming the README and the line of the block docblocks fails, and writes no agreement" {
    var c = try Case.init("disagree", "disagree.md");
    defer c.deinit();
    const r = try c.page(&.{});
    if (r.code != 1) show(r);
    try t.expectEqual(@as(u8, 1), r.code);
    const want = "src/x/README.md:9: the `mojo` block: the README examples tool ran it and it passed; docblocks ran it and it failed (ran)";
    if (!startsWith(r.stdout, want)) show(r);
    try t.expect(startsWith(r.stdout, want));
    try t.expect(std.mem.indexOf(u8, r.stdout, "docblocks and the README examples tool disagree on src/x/README.md; docblocks run printed:\n") != null);
    try t.expect(!c.exists("agree.txt"));
}

test "a block whose program the README gate did not build is red at its line, saying so, and writes no agreement" {
    var c = try Case.init("unbuilt", "agree.md");
    defer c.deinit();
    var d = try std.fs.cwd().openDir(c.dir, .{});
    defer d.close();
    // The gate's program of the example at line 5, but for one line: docblocks' program of the block is not it.
    const program = try c.read("programs/readme_x_5.mojo");
    try d.writeFile(.{ .sub_path = "programs/readme_x_5.mojo", .data = try std.mem.replaceOwned(u8, c.arena.allocator(), program, "print(\"one\")", "print(\"other\")") });
    const r = try c.page(&.{});
    if (r.code != 1) show(r);
    try t.expectEqual(@as(u8, 1), r.code);
    const want = "src/x/README.md:5: the `mojo` block: the README examples tool ran it and it passed; docblocks ran it and it failed (ran)";
    if (!startsWith(r.stdout, want)) show(r);
    try t.expect(startsWith(r.stdout, want));
    try t.expect(std.mem.indexOf(u8, r.stdout, "is none of the programs the README gate built") != null);
    try t.expect(!c.exists("agree.txt"));
}

test "an allow entry waives its line and writes why with the agreement" {
    var c = try Case.init("allowed", "disagree.md");
    defer c.deinit();
    try c.write("src/x/docs_readmes_allow.tsv", "9\tthe fixture's block fails under docblocks alone\n");
    const r = try c.page(&.{ "--allow-file", "src/x/docs_readmes_allow.tsv" });
    if (r.code != 0) show(r);
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings("src/x/README.md: 3 blocks, 1 run by both, agree\nsrc/x/README.md:9: allowed: the fixture's block fails under docblocks alone\n", try c.read("agree.txt"));
}

test "an allow entry for a line the two agree on is red: the list holds only what still differs" {
    var c = try Case.init("stale", "agree.md");
    defer c.deinit();
    try c.write("src/x/docs_readmes_allow.tsv", "5\ta reason that no longer holds\n");
    const r = try c.page(&.{ "--allow-file", "src/x/docs_readmes_allow.tsv" });
    if (r.code != 1) show(r);
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expect(startsWith(r.stdout, "src/x/README.md:5: the allow list waives this line, and nothing here disagrees: delete its entry\n"));
    try t.expect(!c.exists("agree.txt"));
}

test "a fence docblocks refuses is red at its line, and nothing of the page is compared" {
    var c = try Case.init("nolang", "nolang.md");
    defer c.deinit();
    const r = try c.page(&.{});
    if (r.code != 1) show(r);
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expect(startsWith(r.stdout, "src/x/README.md:9: docblocks refuses the page (fence-no-lang: "));
    try t.expect(std.mem.indexOf(u8, r.stdout, "README examples tool reads a") == null);
}

test "a docblocks that cannot run the page is an error, not a disagreement" {
    var c = try Case.init("missing", "agree.md");
    defer c.deinit();
    const a = c.arena.allocator();
    var d = try std.fs.cwd().openDir(c.dir, .{});
    defer d.close();
    try d.deleteFile("docs.toml");
    const r = try c.page(&.{});
    if (r.code != 2) show(r);
    try t.expectEqual(@as(u8, 2), r.code);
    try t.expect(startsWith(r.stdout, try std.fmt.allocPrint(a, "docs_readmes: docblocks exited 2 and wrote no report of src/x/README.md; it printed:\n", .{})));
}
