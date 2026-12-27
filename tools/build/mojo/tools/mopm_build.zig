//! mopm_build: builds a program with a real `mopm build`, for `mopm_build_parity`
//! (tools/build/mojo/mopm_build_parity.bzl).
//!
//!   mopm_build --label <target> --package <dir> --mojo-args <file> --out <file>
//!              -- <mopm command...>
//!
//! <dir> is a mopm package: its mopm.toml (`[targets] bins` naming one program, and
//! its `[build]`) and the program's sources. The tool runs
//!
//!   <mopm command...> build --prefix <prefix> --out-dir <out dir>
//!
//! in <dir> (the command's program made absolute first), so mopm reads the manifest, resolves the build setting and writes its
//! defines onto the program's `mojo build` itself. The environment <prefix> is
//! made in the scratch directory (`$BUCK_SCRATCH_PATH/mopm_build`, relative to the
//! working directory when relative, else `<cwd>/.mopm_build`): an empty `lib/mojo`
//! (no installed package, so no native library to link) and `bin/mojo`, a copy of
//! this executable, beside `bin/mojo.args`, the file <file> with every
//! `@KOMIRA_ACTION_DIR@` replaced by the working directory. mopm is given HOME,
//! TMPDIR and BUCK_SCRATCH_PATH, all in the scratch directory, and nothing else of
//! the action's environment. When it exits 0 having written exactly one program
//! to <out dir>, the tool copies that program to <file of --out> and exits 0.
//! Otherwise it prints why, naming the target, with the last lines of mopm's
//! output (the compiler's are in it), and exits 1.
//!
//! Started as `mojo` (the basename of its argv[0]: mopm runs `<prefix>/bin/mojo`),
//! the tool is that environment's compiler. `mojo.args`, beside it, has two
//! sections, one argument per line:
//!
//!   @command            the compile wrapper's command line, up to its `--`
//!                       (tools/build/mojo/compile.bzl, mojo_compile_cmd)
//!   @after-subcommand   what the compile adds after `build`: `--target-cpu` and
//!                       one `-I` per package of the program's closure
//!
//! It runs `<@command...> build <@after-subcommand...> <the rest of mopm's
//! arguments>` with its own standard streams and environment, and exits with the
//! wrapper's status (128+N when signal N ended it). mopm's arguments, the setting's
//! defines among them, are passed on unchanged and in their order. Any subcommand
//! but `build` is refused (exit 2): the package has no library to precompile.
//!
//! Exit status of the build: 0 built; 1 mopm failed or wrote no single program; 2
//! a usage error or a failure of the tool's own (a scratch directory it could not
//! make, a file it could not copy, mopm that could not start).

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The prefix of every path the build writes into the arguments file (tools/build/mojo/test_runtime.bzl, ACTION_DIR_TOKEN).
pub const TOKEN = "@KOMIRA_ACTION_DIR@";

/// The section lines of `mojo.args`, in this order.
pub const COMMAND = "@command";
pub const AFTER_SUBCOMMAND = "@after-subcommand";

/// The name mopm starts the environment's compiler by, and the file of its arguments beside it.
pub const MOJO = "mojo";
pub const MOJO_ARGS = "mojo.args";

/// The last lines the tool prints of each of mopm's output streams.
pub const TAIL_LINES = 60;

// ---- options ----------------------------------------------------------------

pub const Opts = struct {
    label: []const u8,
    package: []const u8,
    mojo_args: []const u8,
    out: []const u8,
    mopm: []const []const u8,
};

pub const ParseError = error{ MissingValue, UnknownOption, MissingOption, NoCommand };

/// The options of `args` (the arguments after the program's name).
pub fn parse(args: []const []const u8) ParseError!Opts {
    var label: ?[]const u8 = null;
    var package: ?[]const u8 = null;
    var mojo_args: ?[]const u8 = null;
    var out: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        const k = args[i];
        if (std.mem.eql(u8, k, "--")) {
            const cmd = args[i + 1 ..];
            if (cmd.len == 0) return error.NoCommand;
            return .{
                .label = label orelse return error.MissingOption,
                .package = package orelse return error.MissingOption,
                .mojo_args = mojo_args orelse return error.MissingOption,
                .out = out orelse return error.MissingOption,
                .mopm = cmd,
            };
        }
        if (i + 1 >= args.len) return error.MissingValue;
        const v = args[i + 1];
        if (std.mem.eql(u8, k, "--label")) {
            label = v;
        } else if (std.mem.eql(u8, k, "--package")) {
            package = v;
        } else if (std.mem.eql(u8, k, "--mojo-args")) {
            mojo_args = v;
        } else if (std.mem.eql(u8, k, "--out")) {
            out = v;
        } else {
            return error.UnknownOption;
        }
    }
    return error.NoCommand;
}

// ---- the environment's compiler -----------------------------------------------

/// `mojo.args`, read.
pub const MojoArgs = struct {
    /// The compile wrapper's command line, up to and with its `--`.
    command: []const []const u8,
    /// Put after the subcommand.
    after: []const []const u8,
};

pub const MojoArgsResult = union(enum) { args: MojoArgs, refused: []const u8 };

/// The arguments file `text`, or why it is not one: `@command`, at least one argument, `@after-subcommand`, its
/// arguments; one per line, the last line ending in a line feed or not.
pub fn mojoArgs(a: Allocator, text: []const u8) Allocator.Error!MojoArgsResult {
    var lines = std.ArrayList([]const u8).empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| try lines.append(a, l);
    if (lines.items.len > 0 and lines.items[lines.items.len - 1].len == 0) _ = lines.pop();
    const all = lines.items;
    if (all.len == 0 or !std.mem.eql(u8, all[0], COMMAND)) return .{ .refused = "the first line is not `@command`" };
    var after: ?usize = null;
    for (all[1..], 1..) |l, i| {
        if (std.mem.eql(u8, l, COMMAND)) return .{ .refused = "`@command` appears twice" };
        if (std.mem.eql(u8, l, AFTER_SUBCOMMAND)) {
            if (after != null) return .{ .refused = "`@after-subcommand` appears twice" };
            after = i;
        }
    }
    const at = after orelse return .{ .refused = "no `@after-subcommand` line" };
    if (at == 1) return .{ .refused = "`@command` is empty" };
    return .{ .args = .{ .command = all[1..at], .after = all[at + 1 ..] } };
}

pub const ForwardResult = union(enum) { argv: []const []const u8, refused: []const u8 };

/// The command the environment's compiler runs for mopm's arguments `given` (those after `mojo`).
pub fn forward(a: Allocator, m: MojoArgs, given: []const []const u8) Allocator.Error!ForwardResult {
    if (given.len == 0) return .{ .refused = "mopm gave no subcommand; this environment's mojo runs `mojo build` only" };
    if (!std.mem.eql(u8, given[0], "build")) {
        return .{ .refused = try std.fmt.allocPrint(a, "mopm asked for `mojo {s}`; this environment's mojo runs `mojo build` only (the package has no library)", .{given[0]}) };
    }
    var argv = std.ArrayList([]const u8).empty;
    try argv.appendSlice(a, m.command);
    try argv.append(a, given[0]);
    try argv.appendSlice(a, m.after);
    try argv.appendSlice(a, given[1..]);
    return .{ .argv = try argv.toOwnedSlice(a) };
}

/// The path of `mojo.args` beside the program started as `argv0`.
pub fn argsPathBeside(a: Allocator, argv0: []const u8) Allocator.Error![]const u8 {
    const dir = std.fs.path.dirname(argv0) orelse return a.dupe(u8, MOJO_ARGS);
    return std.fs.path.join(a, &.{ dir, MOJO_ARGS });
}

/// Whether the tool was started as the environment's compiler.
pub fn startedAsMojo(argv0: []const u8) bool {
    return std.mem.eql(u8, std.fs.path.basename(argv0), MOJO);
}

/// How a child ended.
pub const Outcome = union(enum) {
    exited: u8,
    signalled: u32,
};

/// The exit status that passes `o` on: the child's, or 128+N for signal N (capped at 255).
pub fn statusOf(o: Outcome) u8 {
    return switch (o) {
        .exited => |c| c,
        .signalled => |s| @intCast(@min(@as(u32, 255), 128 + s)),
    };
}

/// The environment's compiler: `argv0` and mopm's arguments `given`. The exit status. `runner.passOn(a, argv)` runs the
/// command with the tool's own streams to its end.
pub fn mojoMain(a: Allocator, argv0: []const u8, given: []const []const u8, dir: std.fs.Dir, runner: anytype, err: *std.ArrayList(u8)) !u8 {
    const path = try argsPathBeside(a, argv0);
    const text = dir.readFileAlloc(a, path, 16 << 20) catch |e| {
        try err.appendSlice(a, try std.fmt.allocPrint(a, "mopm_build (mojo): cannot read {s}: {s}\n", .{ path, @errorName(e) }));
        return 2;
    };
    const m = switch (try mojoArgs(a, text)) {
        .args => |v| v,
        .refused => |why| {
            try err.appendSlice(a, try std.fmt.allocPrint(a, "mopm_build (mojo): {s}: {s}\n", .{ path, why }));
            return 2;
        },
    };
    const argv = switch (try forward(a, m, given)) {
        .argv => |v| v,
        .refused => |why| {
            try err.appendSlice(a, try std.fmt.allocPrint(a, "mopm_build (mojo): {s}\n", .{why}));
            return 2;
        },
    };
    const outcome = runner.passOn(a, argv) catch |e| {
        try err.appendSlice(a, try std.fmt.allocPrint(a, "mopm_build (mojo): cannot run {s}: {s}\n", .{ argv[0], @errorName(e) }));
        return 2;
    };
    return statusOf(outcome);
}

// ---- the build ----------------------------------------------------------------

/// `<mopm...> build --prefix <prefix> --out-dir <out dir>`, the program `mopm[0]` made absolute against `root` (the
/// working directory): mopm runs in the package, not where the build named it.
pub fn mopmArgv(a: Allocator, root: []const u8, mopm: []const []const u8, prefix: []const u8, out_dir: []const u8) Allocator.Error![]const []const u8 {
    var argv = std.ArrayList([]const u8).empty;
    try argv.append(a, if (std.fs.path.isAbsolute(mopm[0])) mopm[0] else try std.fs.path.join(a, &.{ root, mopm[0] }));
    try argv.appendSlice(a, mopm[1..]);
    try argv.appendSlice(a, &.{ "build", "--prefix", prefix, "--out-dir", out_dir });
    return argv.toOwnedSlice(a);
}

/// The scratch directory, absolute: `$BUCK_SCRATCH_PATH/mopm_build` (`bsp` relative to `cwd` when relative), else
/// `<cwd>/.mopm_build`.
pub fn scratchDir(a: Allocator, cwd: []const u8, bsp: ?[]const u8) Allocator.Error![]const u8 {
    const b = bsp orelse "";
    if (b.len == 0) return std.fs.path.join(a, &.{ cwd, ".mopm_build" });
    if (std.fs.path.isAbsolute(b)) return std.fs.path.join(a, &.{ b, "mopm_build" });
    return std.fs.path.join(a, &.{ cwd, b, "mopm_build" });
}

pub const PickResult = union(enum) { name: []const u8, refused: []const u8 };

/// The one program mopm wrote, from the names of the files in its out dir.
pub fn pickProgram(a: Allocator, names: []const []const u8) Allocator.Error!PickResult {
    if (names.len == 1) return .{ .name = names[0] };
    if (names.len == 0) return .{ .refused = "mopm build exited 0 but wrote no program; the package's [targets] bins must name exactly one" };
    return .{ .refused = try std.fmt.allocPrint(a, "mopm build wrote {d} files to its out dir; the package's [targets] bins must name exactly one program", .{names.len}) };
}

/// What running mopm gave.
pub const Ran = struct {
    outcome: Outcome,
    stdout: []const u8,
    stderr: []const u8,
};

/// The paths the build makes, all absolute, under the scratch directory `s`.
pub const Layout = struct {
    prefix: []const u8,
    bin: []const u8,
    lib_mojo: []const u8,
    out_dir: []const u8,
    home: []const u8,
    tmp: []const u8,
    compile: []const u8,

    pub fn of(a: Allocator, s: []const u8) Allocator.Error!Layout {
        const prefix = try std.fs.path.join(a, &.{ s, "prefix" });
        return .{
            .prefix = prefix,
            .bin = try std.fs.path.join(a, &.{ prefix, "bin" }),
            .lib_mojo = try std.fs.path.join(a, &.{ prefix, "lib", "mojo" }),
            .out_dir = try std.fs.path.join(a, &.{ s, "out" }),
            .home = try std.fs.path.join(a, &.{ s, "home" }),
            .tmp = try std.fs.path.join(a, &.{ s, "tmp" }),
            .compile = try std.fs.path.join(a, &.{ s, "compile" }),
        };
    }
};

/// A failure of the tool's own (exit 2), with the line that says what.
pub const OwnFailure = error{OwnFailure};

fn own(a: Allocator, report: *std.ArrayList(u8), comptime fmt: []const u8, args: anytype) (OwnFailure || Allocator.Error) {
    try report.appendSlice(a, try std.fmt.allocPrint(a, fmt ++ "\n", args));
    return error.OwnFailure;
}

/// The build of `o`. `root` is the working directory, `root_path` its absolute path, `bsp` the action's
/// BUCK_SCRATCH_PATH, `self_exe` the path of this executable. `runner.spawn(a, argv, cwd, env)` runs mopm to its end
/// (`Child` in the tool, a fake in its tests). True when the program is at `o.out`; false with the reason in `report`;
/// error.OwnFailure (the reason in `report`) when the tool itself could not do its part.
pub fn build(a: Allocator, o: Opts, root: std.fs.Dir, root_path: []const u8, bsp: ?[]const u8, self_exe: []const u8, runner: anytype, report: *std.ArrayList(u8)) !bool {
    const s = try scratchDir(a, root_path, bsp);
    const l = try Layout.of(a, s);
    for ([_][]const u8{ l.bin, l.lib_mojo, l.out_dir, l.home, l.tmp, l.compile }) |d| {
        root.makePath(d) catch |e| return own(a, report, "mopm_build: {s}: cannot make {s}: {s}", .{ o.label, d, @errorName(e) });
    }
    const raw = root.readFileAlloc(a, o.mojo_args, 16 << 20) catch |e| return own(a, report, "mopm_build: {s}: cannot read {s}: {s}", .{ o.label, o.mojo_args, @errorName(e) });
    const text = try std.mem.replaceOwned(u8, a, raw, TOKEN, root_path);
    switch (try mojoArgs(a, text)) {
        .args => {},
        .refused => |why| return own(a, report, "mopm_build: {s}: {s}: {s}", .{ o.label, o.mojo_args, why }),
    }
    var bin = root.openDir(l.bin, .{}) catch |e| return own(a, report, "mopm_build: {s}: cannot open {s}: {s}", .{ o.label, l.bin, @errorName(e) });
    defer bin.close();
    bin.writeFile(.{ .sub_path = MOJO_ARGS, .data = text }) catch |e| return own(a, report, "mopm_build: {s}: cannot write {s}/{s}: {s}", .{ o.label, l.bin, MOJO_ARGS, @errorName(e) });
    root.copyFile(self_exe, bin, MOJO, .{}) catch |e| return own(a, report, "mopm_build: {s}: cannot copy {s} to {s}/{s}: {s}", .{ o.label, self_exe, l.bin, MOJO, @errorName(e) });

    const package = root.realpathAlloc(a, o.package) catch |e| return own(a, report, "mopm_build: {s}: cannot resolve the package {s}: {s}", .{ o.label, o.package, @errorName(e) });
    var env = std.process.EnvMap.init(a);
    try env.put("HOME", l.home);
    try env.put("TMPDIR", l.tmp);
    try env.put("BUCK_SCRATCH_PATH", l.compile);
    const argv = try mopmArgv(a, root_path, o.mopm, l.prefix, l.out_dir);
    const ran = runner.spawn(a, argv, package, &env) catch |e| return own(a, report, "mopm_build: {s}: cannot run {s}: {s}", .{ o.label, argv[0], @errorName(e) });

    switch (ran.outcome) {
        .exited => |c| if (c != 0) {
            try report.appendSlice(a, try std.fmt.allocPrint(a, "mopm_build: {s}: mopm build exited {d} in the package {s}\n", .{ o.label, c, o.package }));
            try appendStreams(a, report, ran);
            return false;
        },
        .signalled => |sig| {
            try report.appendSlice(a, try std.fmt.allocPrint(a, "mopm_build: {s}: mopm build was ended by signal {d} in the package {s}\n", .{ o.label, sig, o.package }));
            try appendStreams(a, report, ran);
            return false;
        },
    }

    var names = std.ArrayList([]const u8).empty;
    {
        var out = root.openDir(l.out_dir, .{ .iterate = true }) catch |e| return own(a, report, "mopm_build: {s}: cannot open {s}: {s}", .{ o.label, l.out_dir, @errorName(e) });
        defer out.close();
        var it = out.iterate();
        while (it.next() catch |e| return own(a, report, "mopm_build: {s}: cannot list {s}: {s}", .{ o.label, l.out_dir, @errorName(e) })) |entry| {
            try names.append(a, try a.dupe(u8, entry.name));
        }
    }
    std.mem.sort([]const u8, names.items, {}, lessThan);
    const name = switch (try pickProgram(a, names.items)) {
        .name => |n| n,
        .refused => |why| {
            try report.appendSlice(a, try std.fmt.allocPrint(a, "mopm_build: {s}: {s}\n", .{ o.label, why }));
            try appendStreams(a, report, ran);
            return false;
        },
    };
    const from = try std.fs.path.join(a, &.{ l.out_dir, name });
    if (std.fs.path.dirname(o.out)) |d| root.makePath(d) catch |e| return own(a, report, "mopm_build: {s}: cannot make {s}: {s}", .{ o.label, d, @errorName(e) });
    root.copyFile(from, root, o.out, .{}) catch |e| return own(a, report, "mopm_build: {s}: cannot copy {s} to {s}: {s}", .{ o.label, from, o.out, @errorName(e) });
    return true;
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The last `n` lines of `s` (a final line without a newline counts).
pub fn lastLines(s: []const u8, n: usize) []const u8 {
    if (n == 0) return s[s.len..];
    var end = s.len;
    if (end > 0 and s[end - 1] == '\n') end -= 1;
    var seen: usize = 0;
    var i = end;
    while (i > 0) : (i -= 1) {
        if (s[i - 1] == '\n') {
            seen += 1;
            if (seen == n) return s[i..];
        }
    }
    return s;
}

fn appendStreams(a: Allocator, report: *std.ArrayList(u8), ran: Ran) !void {
    try appendStream(a, report, "stderr", ran.stderr);
    try appendStream(a, report, "stdout", ran.stdout);
}

fn appendStream(a: Allocator, report: *std.ArrayList(u8), name: []const u8, s: []const u8) !void {
    if (s.len == 0) {
        try report.appendSlice(a, try std.fmt.allocPrint(a, "(mopm's {s} is empty)\n", .{name}));
        return;
    }
    try report.appendSlice(a, try std.fmt.allocPrint(a, "the last lines of mopm's {s}:\n", .{name}));
    try report.appendSlice(a, lastLines(s, TAIL_LINES));
    if (s[s.len - 1] != '\n') try report.append(a, '\n');
}

// ---- the process ----------------------------------------------------------------

fn outcomeOf(term: std.process.Child.Term) Outcome {
    return switch (term) {
        .Exited => |c| .{ .exited = c },
        .Signal => |s| .{ .signalled = s },
        .Stopped => |s| .{ .signalled = s },
        .Unknown => |s| .{ .signalled = s },
    };
}

const Child = struct {
    pub fn spawn(_: Child, a: Allocator, argv: []const []const u8, cwd: []const u8, env: *const std.process.EnvMap) !Ran {
        const r = try std.process.Child.run(.{ .allocator = a, .argv = argv, .cwd = cwd, .env_map = env, .max_output_bytes = 64 << 20 });
        return .{ .outcome = outcomeOf(r.term), .stdout = r.stdout, .stderr = r.stderr };
    }

    pub fn passOn(_: Child, a: Allocator, argv: []const []const u8) !Outcome {
        var child = std.process.Child.init(argv, a);
        return outcomeOf(try child.spawnAndWait());
    }
};

const USAGE = "usage: mopm_build --label <target> --package <dir> --mojo-args <file> --out <file> -- <mopm command...>";

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const raw = std.process.argsAlloc(a) catch {
        std.debug.print("mopm_build: out of memory reading the arguments\n", .{});
        return 2;
    };
    var args = std.ArrayList([]const u8).empty;
    for (raw[1..]) |s| args.append(a, s) catch return 2;
    var report = std.ArrayList(u8).empty;

    if (startedAsMojo(raw[0])) {
        const code = mojoMain(a, raw[0], args.items, std.fs.cwd(), Child{}, &report) catch |e| {
            std.debug.print("mopm_build (mojo): {s}\n", .{@errorName(e)});
            return 2;
        };
        std.debug.print("{s}", .{report.items});
        return code;
    }

    const o = parse(args.items) catch |e| {
        std.debug.print("mopm_build: {s}\n{s}\n", .{ @errorName(e), USAGE });
        return 2;
    };
    const root_path = std.fs.cwd().realpathAlloc(a, ".") catch |e| {
        std.debug.print("mopm_build: {s}: cannot resolve the working directory: {s}\n", .{ o.label, @errorName(e) });
        return 2;
    };
    const self_exe = std.fs.selfExePathAlloc(a) catch |e| {
        std.debug.print("mopm_build: {s}: cannot find its own executable: {s}\n", .{ o.label, @errorName(e) });
        return 2;
    };
    const bsp = std.process.getEnvVarOwned(a, "BUCK_SCRATCH_PATH") catch null;
    const ok = build(a, o, std.fs.cwd(), root_path, bsp, self_exe, Child{}, &report) catch |e| {
        std.debug.print("{s}", .{report.items});
        if (e != error.OwnFailure) std.debug.print("mopm_build: {s}: {s}\n", .{ o.label, @errorName(e) });
        return 2;
    };
    if (ok) return 0;
    std.debug.print("{s}", .{report.items});
    return 1;
}
