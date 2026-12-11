//! The commands with a fake machine: `page` runs docblocks with the Mojo program set up beside it and compares its report,
//! refusing bad flags, unreadable files and a docblocks that wrote no report of the page; the Mojo program builds, then runs
//! a block in its place, with the gate's environment.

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

const ARGS = "@compile\n@KOMIRA_ACTION_DIR@/mojo_compile\n--\nbuild\n-I@KOMIRA_ACTION_DIR@/pkgs\n@runtime-lib\n@KOMIRA_ACTION_DIR@/lib\n@run\n--env\nA=1\n";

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

    fn exec(ctx: ?*anyopaque, _: Allocator, argv: []const []const u8, env: []const []const u8) anyerror {
        const f: *Fake = @ptrCast(@alignCast(ctx.?));
        f.exec_argv = f.alloc.dupe([]const u8, argv) catch return error.OutOfMemory;
        f.exec_env = f.alloc.dupe([]const u8, env) catch return error.OutOfMemory;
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
    try t.expectEqualStrings("@compile\n/root/mojo_compile\n--\nbuild\n-I/root/pkgs\n@runtime-lib\n/root/lib\n@run\n--env\nA=1\n", f.mojo_args.?);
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

test "page waives the lines of --allow and writes each waiver with the agreement" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try setup(tmp.dir);
    var f = Fake{ .alloc = a, .dir = tmp.dir, .report = FAILING, .term = .{ .Exited = 1 } };
    const o = try cli.run(a, tmp.dir, try withFlags(a, &.{ "--allow", "3=needs a native library the sandbox does not load" }), f.host());
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectEqualStrings("src/x/README.md: 2 blocks, 0 run by both, agree\nsrc/x/README.md:3: allowed: needs a native library the sandbox does not load\n", o.stdout);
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
    try tmp.dir.writeFile(.{ .sub_path = "bad.args", .data = "@compile\n" });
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

test "page's flags: each required once, --name=value taken, and every bad --allow refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try setup(tmp.dir);
    var f = Fake{ .alloc = a, .dir = tmp.dir, .report = AGREEING };
    const eq = [_][]const u8{ "docs_readmes", "page", "--docblocks=bin/docblocks", "--docs=docs.toml", "--page=src/x/README.md", "--shim-args=mojo.args", "--work=work", "--report=report.json", "--out=agree.txt", "--allow=7=a reason of the test" };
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
        .{ .extra = &.{ "--allow", "reason" }, .why = "--allow reason is not LINE=REASON" },
        .{ .extra = &.{ "--allow", "0=a reason" }, .why = "--allow 0=a reason is not LINE=REASON (a line from 1 and a reason)" },
        .{ .extra = &.{ "--allow", "x=a reason" }, .why = "--allow x=a reason is not LINE=REASON (a line from 1 and a reason)" },
        .{ .extra = &.{ "--allow", "+3=a reason" }, .why = "--allow +3=a reason is not LINE=REASON (a line from 1 and a reason)" },
        .{ .extra = &.{ "--allow", "3=" }, .why = "--allow 3= is not LINE=REASON (a line from 1 and a reason)" },
        .{ .extra = &.{ "--allow", "3=a", "--allow", "3=b" }, .why = "--allow names line 3 twice" },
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

fn shimDir(dir: std.fs.Dir) !void {
    try dir.makePath("shim");
    try dir.writeFile(.{ .sub_path = "shim/mojo.args", .data = "@compile\n/c/mojo_compile\n--\nbuild\n@runtime-lib\n/c/lib\n@run\n--lib-dir\n/s\n" });
}

test "the Mojo program's build is the gate's with docblocks' arguments, and its status is the build's" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try shimDir(tmp.dir);
    var f = Fake{ .alloc = a, .dir = tmp.dir, .stdout = "warning\n" };
    const o = try cli.run(a, tmp.dir, &.{ "shim/mojo", "build", "-I", ".", "-o", "docblocks-check.out", "/b/text/b3.mojo" }, f.host());
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectEqualStrings("warning\n", o.stderr);
    try t.expectEqualStrings("", o.stdout);
    try expectStrings(&.{ "/c/mojo_compile", "--", "build", "-I", ".", "-o", "docblocks-check.out", "/b/text/b3.mojo" }, f.calls.items[0]);
    try t.expect(f.exec_argv == null);
    var g = Fake{ .alloc = a, .dir = tmp.dir, .term = .{ .Exited = 1 }, .stderr = "src/x/README.md:4:1: error\n" };
    const p = try cli.run(a, tmp.dir, &.{ "shim/mojo", "build", "/b/text/b3.mojo" }, g.host());
    try t.expectEqual(@as(u8, 1), p.code);
    try t.expectEqualStrings("src/x/README.md:4:1: error\n", p.stderr);
    var h = Fake{ .alloc = a, .dir = tmp.dir, .term = .{ .Signal = 9 } };
    try t.expectEqual(@as(u8, 137), (try cli.run(a, tmp.dir, &.{ "shim/mojo", "build", "/b/text/b3.mojo" }, h.host())).code);
    var i = Fake{ .alloc = a, .dir = tmp.dir, .term = .{ .Stopped = 19 } };
    try t.expectEqual(@as(u8, 1), (try cli.run(a, tmp.dir, &.{ "shim/mojo", "build", "/b/text/b3.mojo" }, i.host())).code);
}

test "the Mojo program's run builds the block and then runs it in its place with the gate's environment" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try shimDir(tmp.dir);
    var f = Fake{ .alloc = a, .dir = tmp.dir, .stdout = "compiled\n" };
    const o = try cli.run(a, tmp.dir, &.{ "shim/mojo", "run", "-I", ".", "/b/text/b3.mojo" }, f.host());
    try expectStrings(&.{ "/c/mojo_compile", "--", "build", "-I", ".", "/b/text/b3.mojo", "-o", "/root/docblocks-run.out" }, f.calls.items[0]);
    try expectStrings(&.{"/root/docblocks-run.out"}, f.exec_argv.?);
    try expectStrings(&.{ "LD_LIBRARY_PATH=/c/lib:/s", "TMPDIR=/root" }, f.exec_env.?);
    // The fake exec fails, as a real one returns only when it fails.
    try t.expectEqual(@as(u8, 126), o.code);
    try t.expectEqualStrings("compiled\ndocs_readmes: cannot run /root/docblocks-run.out: AccessDenied\n", o.stderr);
    // A build that fails runs nothing.
    var g = Fake{ .alloc = a, .dir = tmp.dir, .term = .{ .Exited = 1 }, .stdout = "error\n" };
    const p = try cli.run(a, tmp.dir, &.{ "shim/mojo", "run", "/b/text/b3.mojo" }, g.host());
    try t.expectEqual(@as(u8, 1), p.code);
    try t.expect(g.exec_argv == null);
}

test "the Mojo program refuses a missing or malformed arguments file, a call docblocks does not make, and a build it cannot start" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var f = Fake{ .alloc = a, .dir = tmp.dir };
    try t.expectEqualStrings("docs_readmes: cannot read shim/mojo.args: FileNotFound\n", (try cli.run(a, tmp.dir, &.{ "shim/mojo", "run", "f.mojo" }, f.host())).stdout);
    try tmp.dir.makePath("shim");
    try tmp.dir.writeFile(.{ .sub_path = "shim/mojo.args", .data = "@run\n" });
    try t.expectEqualStrings("docs_readmes: shim/mojo.args: no `@compile` line\n", (try cli.run(a, tmp.dir, &.{ "shim/mojo", "run", "f.mojo" }, f.host())).stdout);
    try shimDir(tmp.dir);
    const short = try cli.run(a, tmp.dir, &.{ "shim/mojo", "run" }, f.host());
    try t.expectEqual(@as(u8, 2), short.code);
    try t.expect(std.mem.startsWith(u8, short.stdout, "docs_readmes: expected `run` or `build` and docblocks' arguments\n"));
    var g = Fake{ .alloc = a, .dir = tmp.dir, .unstartable = true };
    try t.expectEqualStrings("docs_readmes: cannot run /c/mojo_compile: FileNotFound\n", (try cli.run(a, tmp.dir, &.{ "shim/mojo", "run", "f.mojo" }, g.host())).stdout);
    try t.expectEqual(@as(usize, 0), f.calls.items.len);
}
