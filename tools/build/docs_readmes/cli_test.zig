//! The commands with a fake machine: `page` runs docblocks with the Mojo program set up beside it and compares its report,
//! refusing bad flags, unreadable files and a docblocks that wrote no report of the page; the Mojo program finds the README
//! gate's build of a block, compiling nothing, and copies it (`build`) or runs it in its place with the gate's environment
//! (`run`), and fails a block that is none of the gate's programs.

const std = @import("std");
const cli = @import("cli.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

const Arena = std.heap.ArenaAllocator;

const README =
    \\# x
    \\
    \\```mojo
    \\print(1)
    \\```
    \\
    \\```text
    \\1
    \\```
    \\
;

const AGREEING = "{\"page\":\"src/x/README.md\",\"rows\":[{\"line\":3,\"lang\":\"mojo\",\"class\":\"ran\",\"exit\":0},{\"line\":7,\"lang\":\"text\",\"class\":\"shown\"}],\"refusals\":[]}";
const FAILING = "{\"page\":\"src/x/README.md\",\"rows\":[{\"line\":3,\"lang\":\"mojo\",\"class\":\"ran\",\"exit\":1,\"diff\":\"exit 1, expected 0\"},{\"line\":7,\"lang\":\"text\",\"class\":\"shown\"}],\"refusals\":[]}";

const ARGS = "@programs\n@KOMIRA_ACTION_DIR@/programs\n@runtime-lib\n@KOMIRA_ACTION_DIR@/lib\n@run\n--env\nA=1\n";

/// The machine of a test: what the program it starts does, and what it was asked to do.
const Fake = struct {
    alloc: Allocator,
    dir: std.fs.Dir,
    term: std.process.Child.Term = .{ .Exited = 0 },
    stdout: []const u8 = "",
    stderr: []const u8 = "",
    /// Written to the --report a `run` names, when not null.
    report: ?[]const u8 = null,
    /// The program cannot be started.
    unstartable: bool = false,
    calls: std.ArrayList([]const []const u8) = .empty,
    /// What `--mojo` was, as docblocks would find it: its arguments file and the target of its link.
    mojo_args: ?[]const u8 = null,
    mojo_link: ?[]const u8 = null,
    exec_argv: ?[]const []const u8 = null,
    exec_env: ?[]const []const u8 = null,
    /// The directory the exec'd program was to start in; null when exec was not asked to change it.
    exec_cwd: ?[]const u8 = null,

    fn after(argv: []const []const u8, flag: []const u8) ?[]const u8 {
        for (argv, 0..) |a, i| {
            if (std.mem.eql(u8, a, flag) and i + 1 < argv.len) return argv[i + 1];
        }
        return null;
    }

    fn spawn(ctx: ?*anyopaque, alloc: Allocator, argv: []const []const u8) anyerror!cli.Ran {
        const f: *Fake = @ptrCast(@alignCast(ctx.?));
        if (f.unstartable) return error.FileNotFound;
        try f.calls.append(f.alloc, try f.alloc.dupe([]const u8, argv));
        if (after(argv, "--mojo")) |m| {
            f.mojo_args = f.dir.readFileAlloc(f.alloc, try std.fmt.allocPrint(alloc, "{s}.args", .{m}), 1 << 20) catch null;
            var buf: [std.fs.max_path_bytes]u8 = undefined;
            f.mojo_link = if (f.dir.readLink(m, &buf)) |l| try f.alloc.dupe(u8, l) else |_| null;
        }
        if (f.report) |r| {
            if (after(argv, "--report")) |path| {
                const file = try f.dir.createFile(path, .{});
                defer file.close();
                try file.writeAll(r);
            }
        }
        return .{ .term = f.term, .stdout = f.stdout, .stderr = f.stderr };
    }

    fn exec(ctx: ?*anyopaque, _: Allocator, argv: []const []const u8, env: []const []const u8, cwd: ?[]const u8) anyerror {
        const f: *Fake = @ptrCast(@alignCast(ctx.?));
        f.exec_argv = f.alloc.dupe([]const u8, argv) catch return error.OutOfMemory;
        f.exec_env = f.alloc.dupe([]const u8, env) catch return error.OutOfMemory;
        f.exec_cwd = cwd;
        return error.AccessDenied;
    }

    fn host(f: *Fake) cli.Host {
        return .{ .ctx = f, .cwd = "/root", .self = "/tools/docs_readmes", .spawn = spawn, .exec = exec };
    }
};

fn setup(dir: std.fs.Dir) !void {
    try dir.makePath("src/x");
    try dir.writeFile(.{ .sub_path = "src/x/README.md", .data = README });
    try dir.writeFile(.{ .sub_path = "docs.toml", .data = "schema = 1\n" });
    try dir.writeFile(.{ .sub_path = "mojo.args", .data = ARGS });
}

const PAGE_ARGV = [_][]const u8{ "docs_readmes", "page", "--docblocks", "bin/docblocks", "--docs", "docs.toml", "--page", "src/x/README.md", "--shim-args", "mojo.args", "--work", "work", "--report", "report.json", "--out", "agree.txt" };

fn withFlags(a: Allocator, extra: []const []const u8) ![]const []const u8 {
    return std.mem.concat(a, []const u8, &.{ &PAGE_ARGV, extra });
}

fn expectStrings(want: []const []const u8, got: []const []const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "page runs docblocks with the Mojo program beside it, and writes the agreement when the two agree" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try setup(tmp.dir);
    var f = Fake{ .alloc = a, .dir = tmp.dir, .report = AGREEING, .term = .{ .Exited = 0 } };
    const o = try cli.run(a, tmp.dir, &PAGE_ARGV, f.host());
    try t.expectEqualStrings("src/x/README.md: 2 blocks, 1 run by both, agree\n", o.stdout);
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectEqualStrings("src/x/README.md: 2 blocks, 1 run by both, agree\n", try tmp.dir.readFileAlloc(a, "agree.txt", 1 << 20));
    try t.expectEqual(@as(usize, 1), f.calls.items.len);
    try expectStrings(&.{ "bin/docblocks", "run", "--docs", "docs.toml", "--page", "src/x/README.md", "--work", "work/run", "--report", "report.json", "--mojo", "work/shim/mojo" }, f.calls.items[0]);
    // The arguments file with the action's directory in place of the token, and the program linked to this one.
    try t.expectEqualStrings("@programs\n/root/programs\n@runtime-lib\n/root/lib\n@run\n--env\nA=1\n", f.mojo_args.?);
    try t.expectEqualStrings("/tools/docs_readmes", f.mojo_link.?);
    // The work directory is left empty; the report stays.
    var work = try tmp.dir.openDir("work", .{ .iterate = true });
    defer work.close();
    var it = work.iterate();
    try t.expect((try it.next()) == null);
    _ = try tmp.dir.statFile("report.json");
}

test "page prints each disagreement and what docblocks printed, exits 1 and writes no agreement" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try setup(tmp.dir);
    var f = Fake{ .alloc = a, .dir = tmp.dir, .report = FAILING, .term = .{ .Exited = 1 }, .stdout = "src/x/README.md:3: exit 1, expected 0\n" };
    const o = try cli.run(a, tmp.dir, &PAGE_ARGV, f.host());
    try t.expectEqual(@as(u8, 1), o.code);
    try t.expectEqualStrings(
        "src/x/README.md:3: the `mojo` block: the README examples tool ran it and it passed; docblocks ran it and it failed (ran): exit 1, expected 0\n" ++
            "docblocks and the README examples tool disagree on src/x/README.md; docblocks run printed:\n" ++
            "src/x/README.md:3: exit 1, expected 0\n",
        o.stdout,
    );
    try t.expectError(error.FileNotFound, tmp.dir.statFile("agree.txt"));
}

test "page waives the lines of its --allow-file and writes each waiver with the agreement" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try setup(tmp.dir);
    try tmp.dir.writeFile(.{ .sub_path = "src/x/docs_readmes_allow.tsv", .data = "3\tneeds a native library the sandbox does not load\n" });
    var f = Fake{ .alloc = a, .dir = tmp.dir, .report = FAILING, .term = .{ .Exited = 1 } };
    const o = try cli.run(a, tmp.dir, try withFlags(a, &.{ "--allow-file", "src/x/docs_readmes_allow.tsv" }), f.host());
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectEqualStrings("src/x/README.md: 2 blocks, 0 run by both, agree\nsrc/x/README.md:3: allowed: needs a native library the sandbox does not load\n", o.stdout);
}

test "page without --allow-file waives nothing: the README's disagreement stays red" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try setup(tmp.dir);
    // A waiver file beside the README that no flag names is not read.
    try tmp.dir.writeFile(.{ .sub_path = "src/x/docs_readmes_allow.tsv", .data = "3\tnot named by a flag\n" });
    var f = Fake{ .alloc = a, .dir = tmp.dir, .report = FAILING, .term = .{ .Exited = 1 } };
    const o = try cli.run(a, tmp.dir, &PAGE_ARGV, f.host());
    try t.expectEqual(@as(u8, 1), o.code);
    try t.expect(std.mem.startsWith(u8, o.stdout, "src/x/README.md:3: the `mojo` block: "));
}

test "page reads a waiver's reason whole: the text after the first tab, `=` and tabs included, and a last line with no newline" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try setup(tmp.dir);
    try tmp.dir.writeFile(.{ .sub_path = "allow.tsv", .data = "3\ta=b\tc" });
    var f = Fake{ .alloc = a, .dir = tmp.dir, .report = FAILING, .term = .{ .Exited = 1 } };
    const o = try cli.run(a, tmp.dir, try withFlags(a, &.{"--allow-file=allow.tsv"}), f.host());
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectEqualStrings("src/x/README.md: 2 blocks, 0 run by both, agree\nsrc/x/README.md:3: allowed: a=b\tc\n", o.stdout);
}

test "page refuses a waiver file it cannot read or that is not one waiver per line in README line order, and runs nothing" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try setup(tmp.dir);
    var f = Fake{ .alloc = a, .dir = tmp.dir, .report = FAILING, .term = .{ .Exited = 1 } };
    const missing = try cli.run(a, tmp.dir, try withFlags(a, &.{ "--allow-file", "no_such.tsv" }), f.host());
    try t.expectEqual(@as(u8, 2), missing.code);
    try t.expectEqualStrings("docs_readmes: cannot read no_such.tsv: FileNotFound\n", missing.stdout);
    const bad = [_]struct { data: []const u8, want: []const u8 }{
        .{ .data = "", .want = "docs_readmes: allow.tsv holds no waiver: a README with none has no waiver file\n" },
        .{ .data = "3 a reason\n", .want = "docs_readmes: allow.tsv:1: not LINE<TAB>REASON\n" },
        .{ .data = "\n", .want = "docs_readmes: allow.tsv:1: a blank line\n" },
        .{ .data = "3\ta\n\n5\tb\n", .want = "docs_readmes: allow.tsv:2: a blank line\n" },
        .{ .data = "0\ta reason\n", .want = "docs_readmes: allow.tsv:1: `0` is not a README line (a decimal number from 1)\n" },
        .{ .data = "+3\ta reason\n", .want = "docs_readmes: allow.tsv:1: `+3` is not a README line (a decimal number from 1)\n" },
        .{ .data = "x\ta reason\n", .want = "docs_readmes: allow.tsv:1: `x` is not a README line (a decimal number from 1)\n" },
        .{ .data = "\ta reason\n", .want = "docs_readmes: allow.tsv:1: `` is not a README line (a decimal number from 1)\n" },
        .{ .data = "-3\ta reason\n", .want = "docs_readmes: allow.tsv:1: `-3` is not a README line (a decimal number from 1)\n" },
        .{ .data = "03\ta reason\n", .want = "docs_readmes: allow.tsv:1: `03` is not a README line (a decimal number from 1)\n" },
        .{ .data = "1_0\ta reason\n", .want = "docs_readmes: allow.tsv:1: `1_0` is not a README line (a decimal number from 1)\n" },
        .{ .data = " 3\ta reason\n", .want = "docs_readmes: allow.tsv:1: ` 3` is not a README line (a decimal number from 1)\n" },
        .{ .data = "99999999999999999999999\ta reason\n", .want = "docs_readmes: allow.tsv:1: `99999999999999999999999` is not a README line (a decimal number from 1)\n" },
        .{ .data = "3\t\n", .want = "docs_readmes: allow.tsv:1: the waiver of line 3 has no reason\n" },
        .{ .data = "3\ta reason\r\n", .want = "docs_readmes: allow.tsv:1: a carriage return: each line ends in a newline alone\n" },
        .{ .data = "3\ta\n3\tb\n", .want = "docs_readmes: allow.tsv:2: line 3 is not after line 3: one waiver per README line, in line order\n" },
        .{ .data = "5\ta\n3\tb\n", .want = "docs_readmes: allow.tsv:2: line 3 is not after line 5: one waiver per README line, in line order\n" },
    };
    for (bad) |b| {
        try tmp.dir.writeFile(.{ .sub_path = "allow.tsv", .data = b.data });
        const o = try cli.run(a, tmp.dir, try withFlags(a, &.{ "--allow-file", "allow.tsv" }), f.host());
        try t.expectEqualStrings(b.want, o.stdout);
        try t.expectEqual(@as(u8, 2), o.code);
    }
    try t.expectEqual(@as(usize, 0), f.calls.items.len);
}

test "page refuses a docblocks that did not run to a report of the page" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try setup(tmp.dir);
    const cases = [_]struct { fake: Fake, want: []const u8 }{
        .{ .fake = .{ .alloc = a, .dir = tmp.dir, .term = .{ .Exited = 2 }, .stdout = "usage\n" }, .want = "docs_readmes: docblocks exited 2 and wrote no report of src/x/README.md; it printed:\nusage\n\n" },
        .{ .fake = .{ .alloc = a, .dir = tmp.dir, .term = .{ .Signal = 9 } }, .want = "docs_readmes: docblocks was killed by signal 9 and wrote no report of src/x/README.md; it printed:\n\n" },
        .{ .fake = .{ .alloc = a, .dir = tmp.dir, .term = .{ .Stopped = 19 } }, .want = "docs_readmes: docblocks was stopped by signal 19 and wrote no report of src/x/README.md; it printed:\n\n" },
        .{ .fake = .{ .alloc = a, .dir = tmp.dir, .term = .{ .Unknown = 7 } }, .want = "docs_readmes: docblocks ended with status 7 and wrote no report of src/x/README.md; it printed:\n\n" },
        .{ .fake = .{ .alloc = a, .dir = tmp.dir, .unstartable = true }, .want = "docs_readmes: cannot run bin/docblocks: FileNotFound\n" },
        .{ .fake = .{ .alloc = a, .dir = tmp.dir, .term = .{ .Exited = 0 } }, .want = "docs_readmes: docblocks wrote no report report.json: FileNotFound; it printed:\n\n" },
        .{ .fake = .{ .alloc = a, .dir = tmp.dir, .report = "not json" }, .want = "docs_readmes: report.json is not a report of docblocks run\n" },
        .{ .fake = .{ .alloc = a, .dir = tmp.dir, .report = "{\"page\":\"src/y/README.md\"}" }, .want = "docs_readmes: report.json is the report of src/y/README.md, not of src/x/README.md\n" },
    };
    for (cases) |c| {
        tmp.dir.deleteFile("report.json") catch {};
        var f = c.fake;
        const o = try cli.run(a, tmp.dir, &PAGE_ARGV, f.host());
        try t.expectEqualStrings(c.want, o.stdout);
        try t.expectEqual(@as(u8, 2), o.code);
    }
}

test "page refuses an unreadable README, an unreadable or malformed arguments file, and work it cannot set up" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try setup(tmp.dir);
    var f = Fake{ .alloc = a, .dir = tmp.dir, .report = AGREEING };
    var argv = try a.dupe([]const u8, &PAGE_ARGV);
    argv[7] = "src/x/MISSING.md";
    try t.expectEqualStrings("docs_readmes: cannot read src/x/MISSING.md: FileNotFound\n", (try cli.run(a, tmp.dir, argv, f.host())).stdout);
    argv = try a.dupe([]const u8, &PAGE_ARGV);
    argv[9] = "missing.args";
    try t.expectEqualStrings("docs_readmes: cannot read missing.args: FileNotFound\n", (try cli.run(a, tmp.dir, argv, f.host())).stdout);
    try tmp.dir.writeFile(.{ .sub_path = "bad.args", .data = "@programs\n" });
    argv[9] = "bad.args";
    try t.expectEqualStrings("docs_readmes: bad.args is not an arguments file of the Mojo program: no `@runtime-lib` line\n", (try cli.run(a, tmp.dir, argv, f.host())).stdout);
    // A file where the work directory must be.
    try tmp.dir.writeFile(.{ .sub_path = "blocked", .data = "" });
    argv = try a.dupe([]const u8, &PAGE_ARGV);
    argv[11] = "blocked";
    const o = try cli.run(a, tmp.dir, argv, f.host());
    try t.expectEqual(@as(u8, 2), o.code);
    try t.expect(std.mem.startsWith(u8, o.stdout, "docs_readmes: cannot make blocked/shim: "));
    try t.expectEqual(@as(usize, 0), f.calls.items.len);
}

test "page refuses an agreement it cannot write" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try setup(tmp.dir);
    var f = Fake{ .alloc = a, .dir = tmp.dir, .report = AGREEING };
    const o = try cli.run(a, tmp.dir, try withFlags(a, &.{}), f.host());
    try t.expectEqual(@as(u8, 0), o.code);
    var argv = try a.dupe([]const u8, &PAGE_ARGV);
    argv[15] = "no/such/dir/agree.txt";
    const p = try cli.run(a, tmp.dir, argv, f.host());
    try t.expectEqual(@as(u8, 2), p.code);
    try t.expectEqualStrings("docs_readmes: cannot write no/such/dir/agree.txt: FileNotFound\n", p.stdout);
}

test "page's flags: each required once, --name=value taken, and --allow-file at most once" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try setup(tmp.dir);
    var f = Fake{ .alloc = a, .dir = tmp.dir, .report = AGREEING };
    const eq = [_][]const u8{ "docs_readmes", "page", "--docblocks=bin/docblocks", "--docs=docs.toml", "--page=src/x/README.md", "--shim-args=mojo.args", "--work=work", "--report=report.json", "--out=agree.txt", "--allow-file=allow.tsv" };
    try tmp.dir.writeFile(.{ .sub_path = "allow.tsv", .data = "7\ta reason of the test\n" });
    // Taken: the run reaches the comparison, where the entry for line 7, on which the two agree, is itself a disagreement.
    const ok = try cli.run(a, tmp.dir, &eq, f.host());
    try t.expectEqual(@as(u8, 1), ok.code);
    try t.expect(std.mem.startsWith(u8, ok.stdout, "src/x/README.md:7: the allow list waives this line, and nothing here disagrees: delete its entry\n"));
    try t.expectEqual(@as(usize, 1), f.calls.items.len);
    const bad = [_]struct { extra: []const []const u8, why: []const u8 }{
        .{ .extra = &.{"stray"}, .why = "`stray` is not a flag" },
        .{ .extra = &.{"--out"}, .why = "--out needs a value" },
        .{ .extra = &.{"--out="}, .why = "--out needs a value" },
        .{ .extra = &.{ "--out", "x" }, .why = "--out given twice" },
        .{ .extra = &.{ "--colour", "x" }, .why = "unknown flag --colour" },
        .{ .extra = &.{ "--allow-file", "a.tsv", "--allow-file", "b.tsv" }, .why = "--allow-file given twice" },
        .{ .extra = &.{"--allow-file="}, .why = "--allow-file needs a value" },
        .{ .extra = &.{ "--allow", "3=a reason" }, .why = "unknown flag --allow" },
    };
    for (bad) |b| {
        const o = try cli.run(a, tmp.dir, try withFlags(a, b.extra), f.host());
        try t.expectEqual(@as(u8, 2), o.code);
        try t.expect(std.mem.startsWith(u8, o.stdout, try std.fmt.allocPrint(a, "docs_readmes: {s}\nusage: docs_readmes page ", .{b.why})));
    }
    const missing = try cli.run(a, tmp.dir, PAGE_ARGV[0 .. PAGE_ARGV.len - 2], f.host());
    try t.expect(std.mem.startsWith(u8, missing.stdout, "docs_readmes: --out is required\n"));
}

test "no command and an unknown command are bad usage" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var f = Fake{ .alloc = a, .dir = tmp.dir };
    const none = try cli.run(a, tmp.dir, &.{"docs_readmes"}, f.host());
    try t.expectEqual(@as(u8, 2), none.code);
    try t.expect(std.mem.startsWith(u8, none.stdout, "docs_readmes: no command\n"));
    const other = try cli.run(a, tmp.dir, &.{ "docs_readmes", "check" }, f.host());
    try t.expect(std.mem.startsWith(u8, other.stdout, "docs_readmes: unknown command `check`\n"));
}

const GATE_3 = "# Generated by //tools/build/readme_examples from src/x/README.md, the example at line 3. Do not edit: line n is README line n.\ndef main() raises:\n    print(1)\n";
const BLOCK_3 = "# Generated by docblocks from src/x/README.md, the block at line 3. Do not edit: line n is page line n.\ndef main() raises:\n    print(1)\n";

/// The Mojo program's arguments file, and the gate's programs: the examples at lines 3 and 9, each its program and its build.
fn shimDir(dir: std.fs.Dir) !void {
    try dir.makePath("shim");
    try dir.writeFile(.{ .sub_path = "shim/mojo.args", .data = "@programs\nprograms\n@runtime-lib\n/c/lib\n@run\n--lib-dir\n/s\n" });
    // A directory whose name ends in `.mojo` is no program of the gate's.
    try dir.makePath("programs/readme_x_0.mojo");
    try dir.writeFile(.{ .sub_path = "programs/readme_x_9.mojo", .data = "\n\n\n\n\n\n\n\ndef main() raises:\n    print(9)\n" });
    try dir.writeFile(.{ .sub_path = "programs/readme_x_9", .data = "the build of line 9" });
    try dir.writeFile(.{ .sub_path = "programs/readme_x_3.mojo", .data = GATE_3 });
    try dir.writeFile(.{ .sub_path = "programs/readme_x_3", .data = "the build of line 3" });
    try dir.makePath("text");
    try dir.writeFile(.{ .sub_path = "text/b3.mojo", .data = BLOCK_3 });
}

test "the Mojo program's run compiles nothing: it runs the gate's build of the block in its place with the gate's environment" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try shimDir(tmp.dir);
    var f = Fake{ .alloc = a, .dir = tmp.dir };
    const o = try cli.run(a, tmp.dir, &.{ "shim/mojo", "run", "-I", ".", "text/b3.mojo" }, f.host());
    try t.expectEqual(@as(usize, 0), f.calls.items.len);
    try expectStrings(&.{"programs/readme_x_3"}, f.exec_argv.?);
    try expectStrings(&.{ "LD_LIBRARY_PATH=/c/lib:/s", "TMPDIR=/root" }, f.exec_env.?);
    // No `@share`: the README's examples run with no data, and the program starts where docblocks started this one.
    try t.expect(f.exec_cwd == null);
    // The fake exec fails, as a real one returns only when it fails.
    try t.expectEqual(@as(u8, 126), o.code);
    try t.expectEqualStrings("docs_readmes: cannot run programs/readme_x_3: AccessDenied\n", o.stderr);
}

test "the Mojo program's run of a README whose examples run with data starts the gate's build in the data's directory" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try shimDir(tmp.dir);
    try tmp.dir.writeFile(.{ .sub_path = "shim/mojo.args", .data = "@programs\nprograms\n@runtime-lib\n/c/lib\n@share\n/root/share\n@run\n--lib-dir\n/s\n" });
    var f = Fake{ .alloc = a, .dir = tmp.dir };
    const o = try cli.run(a, tmp.dir, &.{ "shim/mojo", "run", "-I", ".", "text/b3.mojo" }, f.host());
    try expectStrings(&.{"programs/readme_x_3"}, f.exec_argv.?);
    try expectStrings(&.{ "LD_LIBRARY_PATH=/c/lib:/s", "TMPDIR=/root" }, f.exec_env.?);
    try t.expectEqualStrings("/root/share", f.exec_cwd.?);
    try t.expectEqual(@as(u8, 126), o.code);
    // `build` copies the build and starts nothing, so the directory plays no part.
    var g = Fake{ .alloc = a, .dir = tmp.dir };
    const b = try cli.run(a, tmp.dir, &.{ "shim/mojo", "build", "-I", ".", "-o", "out", "text/b3.mojo" }, g.host());
    try t.expectEqual(@as(u8, 0), b.code);
    try t.expect(g.exec_argv == null);
}

test "the Mojo program's build compiles nothing: it copies the gate's build of the block to -o, and runs nothing" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try shimDir(tmp.dir);
    var f = Fake{ .alloc = a, .dir = tmp.dir };
    const o = try cli.run(a, tmp.dir, &.{ "shim/mojo", "build", "-I", ".", "-o", "docblocks-check.out", "text/b3.mojo" }, f.host());
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectEqualStrings("", o.stdout);
    try t.expectEqualStrings("", o.stderr);
    try t.expectEqualStrings("the build of line 3", try tmp.dir.readFileAlloc(a, "docblocks-check.out", 1 << 20));
    try t.expectEqual(@as(usize, 0), f.calls.items.len);
    try t.expect(f.exec_argv == null);
}

test "a block that is none of the gate's programs fails, saying so, and nothing runs or is written" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try shimDir(tmp.dir);
    // The example's code as docblocks would make it with a line the README examples tool does not copy.
    try tmp.dir.writeFile(.{ .sub_path = "text/b3.mojo", .data = BLOCK_3 ++ "    print(2)\n" });
    var f = Fake{ .alloc = a, .dir = tmp.dir };
    const want = "docs_readmes: text/b3.mojo is none of the programs the README gate built (programs): docblocks makes this block's program otherwise than the README examples tool makes the example's\n";
    const o = try cli.run(a, tmp.dir, &.{ "shim/mojo", "run", "text/b3.mojo" }, f.host());
    try t.expectEqual(@as(u8, 1), o.code);
    try t.expectEqualStrings(want, o.stderr);
    try t.expect(f.exec_argv == null);
    const p = try cli.run(a, tmp.dir, &.{ "shim/mojo", "build", "-o", "out", "text/b3.mojo" }, f.host());
    try t.expectEqual(@as(u8, 1), p.code);
    try t.expectEqualStrings(want, p.stderr);
    try t.expectError(error.FileNotFound, tmp.dir.statFile("out"));
    try t.expectEqual(@as(usize, 0), f.calls.items.len);
}

test "the Mojo program refuses a missing or malformed arguments file, a call docblocks does not make, and a block or programs it cannot read" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var f = Fake{ .alloc = a, .dir = tmp.dir };
    try t.expectEqualStrings("docs_readmes: cannot read shim/mojo.args: FileNotFound\n", (try cli.run(a, tmp.dir, &.{ "shim/mojo", "run", "f.mojo" }, f.host())).stdout);
    try tmp.dir.makePath("shim");
    try tmp.dir.writeFile(.{ .sub_path = "shim/mojo.args", .data = "@run\n" });
    try t.expectEqualStrings("docs_readmes: shim/mojo.args: no `@programs` line\n", (try cli.run(a, tmp.dir, &.{ "shim/mojo", "run", "f.mojo" }, f.host())).stdout);
    try shimDir(tmp.dir);
    const short = try cli.run(a, tmp.dir, &.{ "shim/mojo", "run" }, f.host());
    try t.expectEqual(@as(u8, 2), short.code);
    try t.expect(std.mem.startsWith(u8, short.stdout, "docs_readmes: expected `run` or `build` and docblocks' arguments\n"));
    const missing = try cli.run(a, tmp.dir, &.{ "shim/mojo", "run", "text/none.mojo" }, f.host());
    try t.expectEqual(@as(u8, 2), missing.code);
    try t.expectEqualStrings("docs_readmes: cannot read text/none.mojo: FileNotFound\n", missing.stdout);
    // A copy to a directory that is not there.
    const copy = try cli.run(a, tmp.dir, &.{ "shim/mojo", "build", "-o", "no/such/dir/out", "text/b3.mojo" }, f.host());
    try t.expectEqual(@as(u8, 2), copy.code);
    try t.expectEqualStrings("docs_readmes: cannot copy programs/readme_x_3 to no/such/dir/out: FileNotFound\n", copy.stdout);
    // The gate's programs are not there.
    try tmp.dir.deleteTree("programs");
    const gone = try cli.run(a, tmp.dir, &.{ "shim/mojo", "run", "text/b3.mojo" }, f.host());
    try t.expectEqual(@as(u8, 2), gone.code);
    try t.expectEqualStrings("docs_readmes: cannot read the README gate's programs programs: FileNotFound\n", gone.stdout);
    try t.expectEqual(@as(usize, 0), f.calls.items.len);
    try t.expect(f.exec_argv == null);
}
