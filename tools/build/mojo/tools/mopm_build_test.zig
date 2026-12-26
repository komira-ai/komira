//! Unit tests of mopm_build.zig: its options, the environment's compiler (the
//! arguments file, the command it runs for mopm's arguments, the status it
//! passes on) and the build over a fake mopm in a scratch directory (the
//! environment it makes, the command, directory and environment it runs mopm
//! with, and each way that ends without one program). The real mopm runs it in
//! the actions of //tests/app_entry:mopm_* (each value of the build setting) and
//! tests//negative/mopm_build_parity.
const std = @import("std");
const M = @import("mopm_build.zig");
const t = std.testing;

const ARGS_FILE =
    \\@command
    \\@KOMIRA_ACTION_DIR@/w/mojo_compile
    \\--compiler=@KOMIRA_ACTION_DIR@/c/compiler
    \\--
    \\@after-subcommand
    \\--target-cpu
    \\x86-64-v3
    \\-I@KOMIRA_ACTION_DIR@/p/app_entry
    \\
;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

fn expectArgv(want: []const []const u8, got: []const []const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

// ---- options ----------------------------------------------------------------

test "parse: every option, then the mopm command after --" {
    const o = try M.parse(&.{ "--label", "//t:x", "--package", "pkg", "--mojo-args", "m.args", "--out", "o/x", "--", "/m/mopm", "-v" });
    try t.expectEqualStrings("//t:x", o.label);
    try t.expectEqualStrings("pkg", o.package);
    try t.expectEqualStrings("m.args", o.mojo_args);
    try t.expectEqualStrings("o/x", o.out);
    try expectArgv(&.{ "/m/mopm", "-v" }, o.mopm);
}

test "parse: a missing option, a missing value, an unknown option, no command" {
    try t.expectError(error.MissingOption, M.parse(&.{ "--label", "l", "--package", "p", "--mojo-args", "m", "--", "mopm" }));
    try t.expectError(error.MissingOption, M.parse(&.{ "--package", "p", "--mojo-args", "m", "--out", "o", "--", "mopm" }));
    try t.expectError(error.MissingOption, M.parse(&.{ "--label", "l", "--mojo-args", "m", "--out", "o", "--", "mopm" }));
    try t.expectError(error.MissingOption, M.parse(&.{ "--label", "l", "--package", "p", "--out", "o", "--", "mopm" }));
    try t.expectError(error.MissingValue, M.parse(&.{ "--label", "l", "--out" }));
    try t.expectError(error.UnknownOption, M.parse(&.{ "--prefix", "p", "--", "mopm" }));
    try t.expectError(error.NoCommand, M.parse(&.{ "--label", "l", "--package", "p", "--mojo-args", "m", "--out", "o", "--" }));
    try t.expectError(error.NoCommand, M.parse(&.{ "--label", "l", "--package", "p", "--mojo-args", "m", "--out", "o" }));
    try t.expectError(error.NoCommand, M.parse(&.{}));
}

// ---- the arguments file ---------------------------------------------------------

test "mojoArgs: the two sections, with and without a final line feed, and an empty second section" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const r = (try M.mojoArgs(a, ARGS_FILE)).args;
    try expectArgv(&.{ "@KOMIRA_ACTION_DIR@/w/mojo_compile", "--compiler=@KOMIRA_ACTION_DIR@/c/compiler", "--" }, r.command);
    try expectArgv(&.{ "--target-cpu", "x86-64-v3", "-I@KOMIRA_ACTION_DIR@/p/app_entry" }, r.after);

    const bare = (try M.mojoArgs(a, "@command\nw\n--\n@after-subcommand\n-Ia")).args;
    try expectArgv(&.{ "w", "--" }, bare.command);
    try expectArgv(&.{"-Ia"}, bare.after);

    const none = (try M.mojoArgs(a, "@command\nw\n@after-subcommand\n")).args;
    try expectArgv(&.{"w"}, none.command);
    try t.expectEqual(@as(usize, 0), none.after.len);
}

test "mojoArgs: a file that is not one says why" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualStrings("the first line is not `@command`", (try M.mojoArgs(a, "")).refused);
    try t.expectEqualStrings("the first line is not `@command`", (try M.mojoArgs(a, "w\n@command\n@after-subcommand\n")).refused);
    try t.expectEqualStrings("no `@after-subcommand` line", (try M.mojoArgs(a, "@command\nw\n")).refused);
    try t.expectEqualStrings("`@command` is empty", (try M.mojoArgs(a, "@command\n@after-subcommand\n-Ia\n")).refused);
    try t.expectEqualStrings("`@command` appears twice", (try M.mojoArgs(a, "@command\nw\n@command\n@after-subcommand\n")).refused);
    try t.expectEqualStrings("`@after-subcommand` appears twice", (try M.mojoArgs(a, "@command\nw\n@after-subcommand\n@after-subcommand\n")).refused);
}

// ---- the environment's compiler -----------------------------------------------

test "forward: the wrapper, `build`, the compile's additions, then mopm's arguments unchanged and in order" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const m = M.MojoArgs{ .command = &.{ "/a/w", "--compiler=/a/c", "--" }, .after = &.{ "--target-cpu", "x86-64-v3", "-I/a/p" } };
    const given = [_][]const u8{ "build", "-D", "MOPM_RUNS_ON=machine", "-D", "MOPM_HOST=owned", "-Xlinker", "-rpath", "-Xlinker", "/s/prefix/lib", "-o", "/s/out/show_choice", "show_choice.mojo" };
    try expectArgv(&.{
        "/a/w",          "--compiler=/a/c",      "--",
        "build",         "--target-cpu",         "x86-64-v3",
        "-I/a/p",        "-D",                   "MOPM_RUNS_ON=machine",
        "-D",            "MOPM_HOST=owned",      "-Xlinker",
        "-rpath",        "-Xlinker",             "/s/prefix/lib",
        "-o",            "/s/out/show_choice",   "show_choice.mojo",
    }, (try M.forward(a, m, &given)).argv);

    // No define: mopm writes none for a package without [build], and none is added.
    try expectArgv(&.{ "/a/w", "--compiler=/a/c", "--", "build", "--target-cpu", "x86-64-v3", "-I/a/p", "-o", "o", "f.mojo" }, (try M.forward(a, m, &.{ "build", "-o", "o", "f.mojo" })).argv);
}

test "forward: another subcommand, or none, is refused" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const m = M.MojoArgs{ .command = &.{ "/a/w", "--" }, .after = &.{} };
    try t.expectEqualStrings("mopm asked for `mojo precompile`; this environment's mojo runs `mojo build` only (the package has no library)", (try M.forward(a, m, &.{ "precompile", "src/p", "-o", "p.mojoc" })).refused);
    try t.expectEqualStrings("mopm gave no subcommand; this environment's mojo runs `mojo build` only", (try M.forward(a, m, &.{})).refused);
}

test "argsPathBeside and startedAsMojo: the file beside the program, and the name it is started by" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualStrings("/s/prefix/bin/mojo.args", try M.argsPathBeside(a, "/s/prefix/bin/mojo"));
    try t.expectEqualStrings("mojo.args", try M.argsPathBeside(a, "mojo"));
    try t.expect(M.startedAsMojo("/s/prefix/bin/mojo"));
    try t.expect(M.startedAsMojo("mojo"));
    try t.expect(!M.startedAsMojo("/t/mopm_build"));
    try t.expect(!M.startedAsMojo("/t/mojo.args"));
    try t.expect(!M.startedAsMojo("/t/mojo/mopm_build"));
}

test "statusOf: the child's status, or 128+N for signal N, at most 255" {
    try t.expectEqual(@as(u8, 0), M.statusOf(.{ .exited = 0 }));
    try t.expectEqual(@as(u8, 1), M.statusOf(.{ .exited = 1 }));
    try t.expectEqual(@as(u8, 124), M.statusOf(.{ .exited = 124 }));
    try t.expectEqual(@as(u8, 137), M.statusOf(.{ .signalled = 9 }));
    try t.expectEqual(@as(u8, 255), M.statusOf(.{ .signalled = 127 }));
    try t.expectEqual(@as(u8, 255), M.statusOf(.{ .signalled = 4000 }));
}

/// The compile wrapper, faked: records the command and ends as told.
const FakeWrapper = struct {
    outcome: M.Outcome = .{ .exited = 0 },
    fail: bool = false,
    argv: ?[]const []const u8 = null,

    pub fn passOn(self: *FakeWrapper, a: std.mem.Allocator, argv: []const []const u8) !M.Outcome {
        self.argv = try a.dupe([]const u8, argv);
        if (self.fail) return error.FileNotFound;
        return self.outcome;
    }
};

test "mojoMain: runs the wrapper with the file beside it and passes its status on" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("prefix/bin");
    try tmp.dir.writeFile(.{ .sub_path = "prefix/bin/mojo.args", .data = "@command\n/a/w\n--\n@after-subcommand\n-I/a/p\n" });
    var err = std.ArrayList(u8).empty;

    var ok = FakeWrapper{};
    try t.expectEqual(@as(u8, 0), try M.mojoMain(a, "prefix/bin/mojo", &.{ "build", "-D", "MOPM_RUNS_ON=cloud-run", "f.mojo" }, tmp.dir, &ok, &err));
    try expectArgv(&.{ "/a/w", "--", "build", "-I/a/p", "-D", "MOPM_RUNS_ON=cloud-run", "f.mojo" }, ok.argv.?);
    try t.expectEqualStrings("", err.items);

    var refused = FakeWrapper{ .outcome = .{ .exited = 1 } };
    try t.expectEqual(@as(u8, 1), try M.mojoMain(a, "prefix/bin/mojo", &.{ "build", "f.mojo" }, tmp.dir, &refused, &err));
    var killed = FakeWrapper{ .outcome = .{ .signalled = 9 } };
    try t.expectEqual(@as(u8, 137), try M.mojoMain(a, "prefix/bin/mojo", &.{ "build", "f.mojo" }, tmp.dir, &killed, &err));
    try t.expectEqualStrings("", err.items);
}

test "mojoMain: no file beside it, a bad file, another subcommand and a wrapper that cannot start each exit 2, saying why" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("good/bin");
    try tmp.dir.makePath("bad/bin");
    try tmp.dir.writeFile(.{ .sub_path = "good/bin/mojo.args", .data = "@command\n/a/w\n--\n@after-subcommand\n" });
    try tmp.dir.writeFile(.{ .sub_path = "bad/bin/mojo.args", .data = "@command\n/a/w\n" });

    var w = FakeWrapper{};
    var err = std.ArrayList(u8).empty;
    try t.expectEqual(@as(u8, 2), try M.mojoMain(a, "none/bin/mojo", &.{"build"}, tmp.dir, &w, &err));
    try t.expectEqualStrings("mopm_build (mojo): cannot read none/bin/mojo.args: FileNotFound\n", err.items);

    err.clearRetainingCapacity();
    try t.expectEqual(@as(u8, 2), try M.mojoMain(a, "bad/bin/mojo", &.{"build"}, tmp.dir, &w, &err));
    try t.expectEqualStrings("mopm_build (mojo): bad/bin/mojo.args: no `@after-subcommand` line\n", err.items);

    err.clearRetainingCapacity();
    try t.expectEqual(@as(u8, 2), try M.mojoMain(a, "good/bin/mojo", &.{ "precompile", "src/p" }, tmp.dir, &w, &err));
    try t.expectEqualStrings("mopm_build (mojo): mopm asked for `mojo precompile`; this environment's mojo runs `mojo build` only (the package has no library)\n", err.items);
    try t.expect(w.argv == null); // nothing ran

    err.clearRetainingCapacity();
    var gone = FakeWrapper{ .fail = true };
    try t.expectEqual(@as(u8, 2), try M.mojoMain(a, "good/bin/mojo", &.{ "build", "f.mojo" }, tmp.dir, &gone, &err));
    try t.expectEqualStrings("mopm_build (mojo): cannot run /a/w: FileNotFound\n", err.items);
}

// ---- the build ----------------------------------------------------------------

test "mopmArgv and scratchDir" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try expectArgv(&.{ "/m/mopm", "build", "--prefix", "/s/prefix", "--out-dir", "/s/out" }, try M.mopmArgv(a, "/r", &.{"/m/mopm"}, "/s/prefix", "/s/out"));
    // A program named relative to the working directory is made absolute: mopm runs in the package.
    try expectArgv(&.{ "/r/buck-out/mopm", "-q", "build", "--prefix", "/s/prefix", "--out-dir", "/s/out" }, try M.mopmArgv(a, "/r", &.{ "buck-out/mopm", "-q" }, "/s/prefix", "/s/out"));
    try t.expectEqualStrings("/r/.mopm_build", try M.scratchDir(a, "/r", null));
    try t.expectEqualStrings("/r/.mopm_build", try M.scratchDir(a, "/r", ""));
    try t.expectEqualStrings("/b/s/mopm_build", try M.scratchDir(a, "/r", "/b/s"));
    try t.expectEqualStrings("/r/buck-out/s/mopm_build", try M.scratchDir(a, "/r", "buck-out/s"));
}

test "pickProgram: exactly one program, else why" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualStrings("show_choice", (try M.pickProgram(a, &.{"show_choice"})).name);
    try t.expectEqualStrings("mopm build exited 0 but wrote no program; the package's [targets] bins must name exactly one", (try M.pickProgram(a, &.{})).refused);
    try t.expectEqualStrings("mopm build wrote 2 files to its out dir; the package's [targets] bins must name exactly one program", (try M.pickProgram(a, &.{ "a", "b" })).refused);
}

test "lastLines: the last n lines, a final line without a newline counted" {
    try t.expectEqualStrings("c\nd\n", M.lastLines("a\nb\nc\nd\n", 2));
    try t.expectEqualStrings("c\nd", M.lastLines("a\nb\nc\nd", 2));
    try t.expectEqualStrings("a\nb\n", M.lastLines("a\nb\n", 5));
    try t.expectEqualStrings("", M.lastLines("a\nb\n", 0));
    try t.expectEqualStrings("", M.lastLines("", 3));
}

/// mopm, faked: records how it was run, writes `programs` to its out dir, and ends as told.
const FakeMopm = struct {
    outcome: M.Outcome = .{ .exited = 0 },
    programs: []const []const u8 = &.{"show_choice"},
    stdout: []const u8 = "",
    stderr: []const u8 = "",
    fail: bool = false,
    argv: ?[]const []const u8 = null,
    cwd: ?[]const u8 = null,
    env: ?[]const []const u8 = null,

    pub fn spawn(self: *FakeMopm, a: std.mem.Allocator, argv: []const []const u8, cwd: []const u8, env: *const std.process.EnvMap) !M.Ran {
        self.argv = try a.dupe([]const u8, argv);
        self.cwd = try a.dupe(u8, cwd);
        var pairs = std.ArrayList([]const u8).empty;
        var it = env.iterator();
        while (it.next()) |e| try pairs.append(a, try std.fmt.allocPrint(a, "{s}={s}", .{ e.key_ptr.*, e.value_ptr.* }));
        std.mem.sort([]const u8, pairs.items, {}, struct {
            fn lt(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.lessThan(u8, x, y);
            }
        }.lt);
        self.env = pairs.items;
        if (self.fail) return error.FileNotFound;
        const out_dir = argv[argv.len - 1];
        for (self.programs) |p| {
            const path = try std.fs.path.join(a, &.{ out_dir, p });
            try std.fs.cwd().writeFile(.{ .sub_path = path, .data = try std.fmt.allocPrint(a, "program {s}", .{p}) });
        }
        return .{ .outcome = self.outcome, .stdout = self.stdout, .stderr = self.stderr };
    }
};

/// A working directory as an action has it: the package, the arguments file, and this tool's executable.
const Action = struct {
    tmp: std.testing.TmpDir,
    root: []const u8,

    fn init(a: std.mem.Allocator) !Action {
        var tmp = t.tmpDir(.{});
        try tmp.dir.makePath("pkg");
        try tmp.dir.makePath("tool");
        try tmp.dir.writeFile(.{ .sub_path = "pkg/mopm.toml", .data = "[package]\nname = \"example/show_choice\"\n" });
        try tmp.dir.writeFile(.{ .sub_path = "m.args", .data = ARGS_FILE });
        try tmp.dir.writeFile(.{ .sub_path = "tool/mopm_build", .data = "the tool's executable" });
        return .{ .tmp = tmp, .root = try tmp.dir.realpathAlloc(a, ".") };
    }

    fn opts(_: Action) M.Opts {
        return .{ .label = "//t:mopm_x", .package = "pkg", .mojo_args = "m.args", .out = "out/show_choice", .mopm = &.{ "/m/mopm", "-q" } };
    }

    fn build(self: *Action, a: std.mem.Allocator, o: M.Opts, bsp: ?[]const u8, mopm: *FakeMopm, report: *std.ArrayList(u8)) !bool {
        return M.build(a, o, self.tmp.dir, self.root, bsp, try std.fs.path.join(a, &.{ self.root, "tool/mopm_build" }), mopm, report);
    }

    fn read(self: *Action, a: std.mem.Allocator, path: []const u8) ![]const u8 {
        return self.tmp.dir.readFileAlloc(a, path, 1 << 20);
    }
};

test "build: the environment, then mopm in the package with only its own variables, then the one program copied out" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var act = try Action.init(a);
    defer act.tmp.cleanup();
    var mopm = FakeMopm{};
    var report = std.ArrayList(u8).empty;
    try t.expect(try act.build(a, act.opts(), "scratch", &mopm, &report));
    try t.expectEqualStrings("", report.items);

    const s = try std.fs.path.join(a, &.{ act.root, "scratch/mopm_build" });
    const j = struct {
        fn j(al: std.mem.Allocator, x: []const u8, y: []const u8) ![]const u8 {
            return std.fs.path.join(al, &.{ x, y });
        }
    }.j;
    try expectArgv(&.{ "/m/mopm", "-q", "build", "--prefix", try j(a, s, "prefix"), "--out-dir", try j(a, s, "out") }, mopm.argv.?);
    try t.expectEqualStrings(try j(a, act.root, "pkg"), mopm.cwd.?);
    try expectArgv(&.{
        try std.fmt.allocPrint(a, "BUCK_SCRATCH_PATH={s}/compile", .{s}),
        try std.fmt.allocPrint(a, "HOME={s}/home", .{s}),
        try std.fmt.allocPrint(a, "TMPDIR={s}/tmp", .{s}),
    }, mopm.env.?);

    // The environment: bin/mojo is this tool, mojo.args beside it holds the action's directory, lib/mojo is empty.
    try t.expectEqualStrings("the tool's executable", try act.read(a, "scratch/mopm_build/prefix/bin/mojo"));
    const written = try act.read(a, "scratch/mopm_build/prefix/bin/mojo.args");
    try t.expectEqualStrings(try std.mem.replaceOwned(u8, a, ARGS_FILE, M.TOKEN, act.root), written);
    try t.expect(std.mem.indexOf(u8, written, M.TOKEN) == null);
    var lib = try act.tmp.dir.openDir("scratch/mopm_build/prefix/lib/mojo", .{ .iterate = true });
    defer lib.close();
    var it = lib.iterate();
    try t.expect((try it.next()) == null);

    try t.expectEqualStrings("program show_choice", try act.read(a, "out/show_choice"));
}

test "build: with no BUCK_SCRATCH_PATH the scratch directory is in the working directory" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var act = try Action.init(a);
    defer act.tmp.cleanup();
    var mopm = FakeMopm{};
    var report = std.ArrayList(u8).empty;
    try t.expect(try act.build(a, act.opts(), null, &mopm, &report));
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ act.root, ".mopm_build/prefix" }), mopm.argv.?[4]);
    try t.expectEqualStrings("the tool's executable", try act.read(a, ".mopm_build/prefix/bin/mojo"));
}

test "build: mopm failing names the target, its status and the package, with the last lines of its output" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var act = try Action.init(a);
    defer act.tmp.cleanup();
    var mopm = FakeMopm{
        .outcome = .{ .exited = 1 },
        .programs = &.{},
        .stderr = "mopm build: binary show_choice -> /s/out/show_choice\nconstraint failed: built_choice() needs the build setting\nmopm build: binary show_choice failed (exit 1)\n",
    };
    var report = std.ArrayList(u8).empty;
    try t.expect(!try act.build(a, act.opts(), "scratch", &mopm, &report));
    try t.expectEqualStrings(
        "mopm_build: //t:mopm_x: mopm build exited 1 in the package pkg\n" ++
            "the last lines of mopm's stderr:\n" ++
            "mopm build: binary show_choice -> /s/out/show_choice\nconstraint failed: built_choice() needs the build setting\nmopm build: binary show_choice failed (exit 1)\n" ++
            "(mopm's stdout is empty)\n",
        report.items,
    );
    try t.expectError(error.FileNotFound, act.tmp.dir.access("out/show_choice", .{}));
}

test "build: mopm ended by a signal is a failure, its output shown, a last line without a line feed ended" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var act = try Action.init(a);
    defer act.tmp.cleanup();
    var mopm = FakeMopm{ .outcome = .{ .signalled = 9 }, .stdout = "partial" };
    var report = std.ArrayList(u8).empty;
    try t.expect(!try act.build(a, act.opts(), "scratch", &mopm, &report));
    try t.expectEqualStrings(
        "mopm_build: //t:mopm_x: mopm build was ended by signal 9 in the package pkg\n" ++
            "(mopm's stderr is empty)\n" ++
            "the last lines of mopm's stdout:\npartial\n",
        report.items,
    );
}

test "build: no program, or two, written by a mopm that exited 0 is a failure" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    {
        var act = try Action.init(a);
        defer act.tmp.cleanup();
        var mopm = FakeMopm{ .programs = &.{} };
        var report = std.ArrayList(u8).empty;
        try t.expect(!try act.build(a, act.opts(), "scratch", &mopm, &report));
        try t.expectEqualStrings("mopm_build: //t:mopm_x: mopm build exited 0 but wrote no program; the package's [targets] bins must name exactly one\n(mopm's stderr is empty)\n(mopm's stdout is empty)\n", report.items);
    }
    {
        var act = try Action.init(a);
        defer act.tmp.cleanup();
        var mopm = FakeMopm{ .programs = &.{ "show_choice", "tool" } };
        var report = std.ArrayList(u8).empty;
        try t.expect(!try act.build(a, act.opts(), "scratch", &mopm, &report));
        try t.expectEqualStrings("mopm_build: //t:mopm_x: mopm build wrote 2 files to its out dir; the package's [targets] bins must name exactly one program\n(mopm's stderr is empty)\n(mopm's stdout is empty)\n", report.items);
    }
}

test "build: the tool's own failures stop it before or instead of mopm, each saying what" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var act = try Action.init(a);
    defer act.tmp.cleanup();
    var report = std.ArrayList(u8).empty;

    // No arguments file: mopm does not run.
    var o = act.opts();
    o.mojo_args = "none.args";
    var not_run = FakeMopm{};
    try t.expectError(error.OwnFailure, act.build(a, o, "scratch", &not_run, &report));
    try t.expectEqualStrings("mopm_build: //t:mopm_x: cannot read none.args: FileNotFound\n", report.items);
    try t.expect(not_run.argv == null);

    // An arguments file that is not one.
    report.clearRetainingCapacity();
    try act.tmp.dir.writeFile(.{ .sub_path = "bad.args", .data = "@command\nw\n" });
    o.mojo_args = "bad.args";
    try t.expectError(error.OwnFailure, act.build(a, o, "scratch", &not_run, &report));
    try t.expectEqualStrings("mopm_build: //t:mopm_x: bad.args: no `@after-subcommand` line\n", report.items);
    try t.expect(not_run.argv == null);

    // No package.
    report.clearRetainingCapacity();
    o = act.opts();
    o.package = "nopkg";
    try t.expectError(error.OwnFailure, act.build(a, o, "scratch", &not_run, &report));
    try t.expectEqualStrings("mopm_build: //t:mopm_x: cannot resolve the package nopkg: FileNotFound\n", report.items);
    try t.expect(not_run.argv == null);

    // mopm that cannot start.
    report.clearRetainingCapacity();
    var gone = FakeMopm{ .fail = true };
    try t.expectError(error.OwnFailure, act.build(a, act.opts(), "scratch", &gone, &report));
    try t.expectEqualStrings("mopm_build: //t:mopm_x: cannot run /m/mopm: FileNotFound\n", report.items);

    // A scratch directory that cannot be made (a file is in its way).
    report.clearRetainingCapacity();
    try act.tmp.dir.writeFile(.{ .sub_path = "blocked", .data = "" });
    var mopm = FakeMopm{};
    try t.expectError(error.OwnFailure, act.build(a, act.opts(), "blocked", &mopm, &report));
    try t.expect(std.mem.startsWith(u8, report.items, "mopm_build: //t:mopm_x: cannot make "));
    try t.expect(mopm.argv == null);
}
