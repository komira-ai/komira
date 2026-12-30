//! The commands of docs_readmes (main.zig): their flags, the files they read and write, what they print and their exit status.
//!
//!     docs_readmes page --docblocks <program> --docs <docs.toml> --page <README.md> --shim-args <file>
//!                       --work <dir> --report <file> --out <file> [--allow-file <file>]
//!         Runs `docblocks run` over one README and compares what it found and did with what the README examples tool finds
//!         and does (agree.zig). --page is the README's path from the repository root, as docs.toml and the report name it,
//!         and every path is relative to the working directory, the action's (the repository root of the build). --shim-args
//!         is the arguments file of the Mojo program (shim.zig), its paths under the action directory token, which this
//!         replaces by the working directory's absolute path. --work, made when missing, holds `shim/` (this program linked as
//!         `shim/mojo`, docblocks' --mojo, and `shim/mojo.args`) and `run/` (docblocks' --work) while docblocks runs, and is
//!         left empty. --report is where docblocks writes its report, which stays. --allow-file is the README's waivers, the
//!         package's docs_readmes_allow.tsv: one `<line>\t<reason>` per line, in README line order, each waiving the
//!         disagreements of that README line (a waiver of a line where nothing disagrees is a disagreement). When the two agree, writes to --out
//!         `<README>: <n> blocks, <k> run by both, agree` and a line for each line it waived (exit 0); otherwise prints each
//!         disagreement on its own line, then what docblocks printed, and writes nothing (exit 1).
//!     <...>/mojo run -I . <file>
//!     <...>/mojo build -I . -o <out> <file>
//!         The Mojo program docblocks runs (shim.zig): the program started by a name whose arguments file, `<name>.args`, is
//!         beside it. It finds the README gate's build of <file> among the gate's programs the arguments file names; `build`
//!         copies it to <out>, `run` runs it in place of this program, in the directory of the README's data when the
//!         arguments file names one (`@share`). A <file> that is none of the gate's programs exits 1,
//!         saying so on stderr, so docblocks reports the block failed.
//!
//! A flag is `--name value` or `--name=value`. Exit status: 0; 1 when the tools disagree; 2 on bad usage, a file it cannot
//! read or write, or a docblocks that did not run to a report.

const std = @import("std");
const agree = @import("agree.zig");
const report = @import("report.zig");
const shim = @import("shim.zig");
const Allocator = std.mem.Allocator;

/// What the process does: its exit status and what it prints (main.zig writes them and exits).
pub const Outcome = struct { code: u8, stdout: []const u8 = "", stderr: []const u8 = "" };

/// How a program the tool started ended, and what it printed.
pub const Ran = struct { term: std.process.Child.Term, stdout: []const u8, stderr: []const u8 };

/// What the commands need of the machine (main.zig gives the real one; the tests a fake).
pub const Host = struct {
    ctx: ?*anyopaque = null,
    /// The working directory, absolute.
    cwd: []const u8,
    /// This program, absolute.
    self: []const u8,
    /// Runs `argv` to its end in the working directory, its output captured.
    spawn: *const fn (ctx: ?*anyopaque, alloc: Allocator, argv: []const []const u8) anyerror!Ran,
    /// Replaces this process by `argv`, the environment the process has with each NAME=VALUE of `env` set, in the directory
    /// `cwd` when it is not null; returns only when it could not.
    exec: *const fn (ctx: ?*anyopaque, alloc: Allocator, argv: []const []const u8, env: []const []const u8, cwd: ?[]const u8) anyerror,
};

const USAGE =
    "usage: docs_readmes page --docblocks PROGRAM --docs FILE --page FILE --shim-args FILE --work DIR --report FILE --out FILE\n" ++
    "                         [--allow-file FILE]\n" ++
    "       (as the Mojo program of docblocks) NAME run|build ARGS...\n";

fn fmt(alloc: Allocator, comptime f: []const u8, a: anytype) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(alloc, f, a);
}

fn usage(alloc: Allocator, why: []const u8) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try fmt(alloc, "docs_readmes: {s}\n{s}", .{ why, USAGE }) };
}

fn fault(alloc: Allocator, comptime f: []const u8, a: anytype) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try fmt(alloc, "docs_readmes: " ++ f ++ "\n", a) };
}

pub fn run(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8, host: Host) Allocator.Error!Outcome {
    if (argv.len < 2) return usage(alloc, "no command");
    const verb = argv[1];
    if (std.mem.eql(u8, verb, "page")) return page(alloc, dir, argv[2..], host);
    if (std.mem.eql(u8, verb, "run") or std.mem.eql(u8, verb, "build")) return mojo(alloc, dir, argv, host);
    return usage(alloc, try fmt(alloc, "unknown command `{s}`", .{verb}));
}

const PAGE_FLAGS = [_][]const u8{ "docblocks", "docs", "page", "shim-args", "work", "report", "out" };

const PageFlags = struct {
    values: [PAGE_FLAGS.len][]const u8,
    allow_file: ?[]const u8,
};

fn pageFlags(alloc: Allocator, argv: []const []const u8) Allocator.Error!union(enum) { flags: PageFlags, refused: Outcome } {
    var values: [PAGE_FLAGS.len]?[]const u8 = @splat(null);
    var allow_file: ?[]const u8 = null;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const a = argv[i];
        if (!std.mem.startsWith(u8, a, "--")) return .{ .refused = try usage(alloc, try fmt(alloc, "`{s}` is not a flag", .{a})) };
        const eq = std.mem.indexOfScalar(u8, a, '=');
        const name = a[2 .. eq orelse a.len];
        const value = if (eq) |e| a[e + 1 ..] else blk: {
            i += 1;
            if (i >= argv.len) return .{ .refused = try usage(alloc, try fmt(alloc, "--{s} needs a value", .{name})) };
            break :blk argv[i];
        };
        if (value.len == 0) return .{ .refused = try usage(alloc, try fmt(alloc, "--{s} needs a value", .{name})) };
        if (std.mem.eql(u8, name, "allow-file")) {
            if (allow_file != null) return .{ .refused = try usage(alloc, "--allow-file given twice") };
            allow_file = value;
            continue;
        }
        const k = for (PAGE_FLAGS, 0..) |f, j| {
            if (std.mem.eql(u8, f, name)) break j;
        } else return .{ .refused = try usage(alloc, try fmt(alloc, "unknown flag --{s}", .{name})) };
        if (values[k] != null) return .{ .refused = try usage(alloc, try fmt(alloc, "--{s} given twice", .{name})) };
        values[k] = value;
    }
    var out: [PAGE_FLAGS.len][]const u8 = undefined;
    for (values, PAGE_FLAGS, 0..) |v, f, j| out[j] = v orelse return .{ .refused = try usage(alloc, try fmt(alloc, "--{s} is required", .{f})) };
    return .{ .flags = .{ .values = out, .allow_file = allow_file } };
}

/// Why a waiver file is refused: `line` is the file line at fault, 0 for the whole file.
const Refusal = struct { line: usize, why: []const u8 };

/// The waivers of a waiver file's `text`: one `<line>\t<reason>` per line, the line a README line from 1 in decimal, the
/// reason everything after the first tab and not empty, the lines in increasing README line order (so one waiver per README
/// line), each line ending in a newline alone (the last may have none). Refused, with the file line at fault: anything else,
/// and a file with no waiver.
fn waivers(alloc: Allocator, text: []const u8) Allocator.Error!union(enum) { allow: []const agree.Allow, refused: Refusal } {
    if (text.len == 0) return .{ .refused = .{ .line = 0, .why = "holds no waiver: a README with none has no waiver file" } };
    var out = std.ArrayList(agree.Allow).empty;
    const body = if (text[text.len - 1] == '\n') text[0 .. text.len - 1] else text;
    var it = std.mem.splitScalar(u8, body, '\n');
    var k: usize = 0;
    while (it.next()) |row| {
        k += 1;
        if (row.len == 0) return .{ .refused = .{ .line = k, .why = "a blank line" } };
        if (std.mem.indexOfScalar(u8, row, '\r') != null) return .{ .refused = .{ .line = k, .why = "a carriage return: each line ends in a newline alone" } };
        const tab = std.mem.indexOfScalar(u8, row, '\t') orelse return .{ .refused = .{ .line = k, .why = "not LINE<TAB>REASON" } };
        const digits = row[0..tab];
        // Digits alone: parseInt would also take a sign, `_` separators and leading zeros.
        const decimal = digits.len > 0 and digits[0] != '0' and for (digits) |c| {
            if (!std.ascii.isDigit(c)) break false;
        } else true;
        const line = if (decimal) std.fmt.parseInt(usize, digits, 10) catch 0 else 0;
        if (line == 0) return .{ .refused = .{ .line = k, .why = try fmt(alloc, "`{s}` is not a README line (a decimal number from 1)", .{digits}) } };
        if (tab + 1 == row.len) return .{ .refused = .{ .line = k, .why = try fmt(alloc, "the waiver of line {d} has no reason", .{line}) } };
        if (out.items.len > 0) {
            const before = out.items[out.items.len - 1].line;
            if (line <= before) return .{ .refused = .{ .line = k, .why = try fmt(alloc, "line {d} is not after line {d}: one waiver per README line, in line order", .{ line, before }) } };
        }
        try out.append(alloc, .{ .line = line, .reason = row[tab + 1 ..] });
    }
    return .{ .allow = try out.toOwnedSlice(alloc) };
}

fn read(alloc: Allocator, dir: std.fs.Dir, path: []const u8) ![]const u8 {
    return dir.readFileAlloc(alloc, path, 1 << 26);
}

fn writeFile(dir: std.fs.Dir, path: []const u8, data: []const u8) !void {
    const f = try dir.createFile(path, .{});
    defer f.close();
    try f.writeAll(data);
}

/// What ended a program, for a person.
fn ending(alloc: Allocator, term: std.process.Child.Term) Allocator.Error![]const u8 {
    return switch (term) {
        .Exited => |c| fmt(alloc, "exited {d}", .{c}),
        .Signal => |s| fmt(alloc, "was killed by signal {d}", .{s}),
        .Stopped => |s| fmt(alloc, "was stopped by signal {d}", .{s}),
        .Unknown => |u| fmt(alloc, "ended with status {d}", .{u}),
    };
}

fn page(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8, host: Host) Allocator.Error!Outcome {
    const f = switch (try pageFlags(alloc, argv)) {
        .flags => |f| f,
        .refused => |o| return o,
    };
    const docblocks, const docs, const readme, const shim_args, const work, const report_path, const out = f.values;
    const text = read(alloc, dir, readme) catch |e| return fault(alloc, "cannot read {s}: {s}", .{ readme, @errorName(e) });
    const allow: []const agree.Allow = if (f.allow_file) |path| blk: {
        const raw = read(alloc, dir, path) catch |e| return fault(alloc, "cannot read {s}: {s}", .{ path, @errorName(e) });
        break :blk switch (try waivers(alloc, raw)) {
            .allow => |w| w,
            .refused => |r| return if (r.line == 0) fault(alloc, "{s} {s}", .{ path, r.why }) else fault(alloc, "{s}:{d}: {s}", .{ path, r.line, r.why }),
        };
    } else &.{};
    const raw = read(alloc, dir, shim_args) catch |e| return fault(alloc, "cannot read {s}: {s}", .{ shim_args, @errorName(e) });
    const args_text = try shim.substitute(alloc, raw, host.cwd);
    switch (try shim.args(alloc, args_text)) {
        .args => {},
        .refused => |why| return fault(alloc, "{s} is not an arguments file of the Mojo program: {s}", .{ shim_args, why }),
    }
    const shim_dir = try std.fs.path.join(alloc, &.{ work, "shim" });
    const program = try std.fs.path.join(alloc, &.{ shim_dir, "mojo" });
    const run_dir = try std.fs.path.join(alloc, &.{ work, "run" });
    dir.makePath(shim_dir) catch |e| return fault(alloc, "cannot make {s}: {s}", .{ shim_dir, @errorName(e) });
    defer {
        dir.deleteTree(shim_dir) catch {};
        dir.deleteTree(run_dir) catch {};
    }
    writeFile(dir, try fmt(alloc, "{s}.args", .{program}), args_text) catch |e| return fault(alloc, "cannot write {s}.args: {s}", .{ program, @errorName(e) });
    dir.symLink(host.self, program, .{}) catch |e| return fault(alloc, "cannot link {s} to {s}: {s}", .{ program, host.self, @errorName(e) });
    const got = host.spawn(host.ctx, alloc, &.{ docblocks, "run", "--docs", docs, "--page", readme, "--work", run_dir, "--report", report_path, "--mojo", program }) catch |e|
        return fault(alloc, "cannot run {s}: {s}", .{ docblocks, @errorName(e) });
    const printed = try std.mem.concat(alloc, u8, &.{ got.stdout, got.stderr });
    const ok = switch (got.term) {
        .Exited => |c| c == 0 or c == 1,
        else => false,
    };
    if (!ok) return fault(alloc, "docblocks {s} and wrote no report of {s}; it printed:\n{s}", .{ try ending(alloc, got.term), readme, printed });
    const rep_text = read(alloc, dir, report_path) catch |e| return fault(alloc, "docblocks wrote no report {s}: {s}; it printed:\n{s}", .{ report_path, @errorName(e), printed });
    const rep = report.parse(alloc, rep_text) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Malformed => return fault(alloc, "{s} is not a report of docblocks run", .{report_path}),
    };
    if (!std.mem.eql(u8, rep.page, readme)) return fault(alloc, "{s} is the report of {s}, not of {s}", .{ report_path, rep.page, readme });
    const v = try agree.compare(alloc, readme, text, rep, allow);
    if (v.disagreements.len > 0) {
        var lines = std.ArrayList(u8).empty;
        for (v.disagreements) |d| {
            try lines.appendSlice(alloc, d);
            try lines.append(alloc, '\n');
        }
        try lines.appendSlice(alloc, try fmt(alloc, "docblocks and the README examples tool disagree on {s}; docblocks run printed:\n{s}", .{ readme, printed }));
        return .{ .code = 1, .stdout = try lines.toOwnedSlice(alloc) };
    }
    var lines = std.ArrayList(u8).empty;
    try lines.appendSlice(alloc, try fmt(alloc, "{s}: {d} blocks, {d} run by both, agree\n", .{ readme, v.blocks, v.run_by_both }));
    for (v.waived) |w| {
        try lines.appendSlice(alloc, w);
        try lines.append(alloc, '\n');
    }
    const summary = try lines.toOwnedSlice(alloc);
    writeFile(dir, out, summary) catch |e| return fault(alloc, "cannot write {s}: {s}", .{ out, @errorName(e) });
    return .{ .code = 0, .stdout = summary };
}

/// The gate's build of the program `text` among the gate's programs in `programs` (shim.zig, Args.programs), or null when
/// none of them is that program.
fn gateBuild(alloc: Allocator, dir: std.fs.Dir, programs: []const u8, text: []const u8) !?[]const u8 {
    var d = try dir.openDir(programs, .{ .iterate = true });
    defer d.close();
    var it = d.iterate();
    while (try it.next()) |e| {
        if (e.kind == .directory or !std.mem.endsWith(u8, e.name, ".mojo")) continue;
        const gate = try d.readFileAlloc(alloc, e.name, 1 << 26);
        if (shim.same(gate, text)) return try std.fs.path.join(alloc, &.{ programs, e.name[0 .. e.name.len - ".mojo".len] });
    }
    return null;
}

fn mojo(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8, host: Host) Allocator.Error!Outcome {
    const args_path = try fmt(alloc, "{s}.args", .{argv[0]});
    const text = read(alloc, dir, args_path) catch |e| return fault(alloc, "cannot read {s}: {s}", .{ args_path, @errorName(e) });
    const a = switch (try shim.args(alloc, text)) {
        .args => |a| a,
        .refused => |why| return fault(alloc, "{s}: {s}", .{ args_path, why }),
    };
    const p = switch (try shim.plan(alloc, a, argv, host.cwd)) {
        .plan => |p| p,
        .refused => |why| return usage(alloc, why),
    };
    const program = read(alloc, dir, p.file) catch |e| return fault(alloc, "cannot read {s}: {s}", .{ p.file, @errorName(e) });
    const found = gateBuild(alloc, dir, a.programs, program) catch |e|
        return fault(alloc, "cannot read the README gate's programs {s}: {s}", .{ a.programs, @errorName(e) });
    const built = found orelse return .{ .code = 1, .stderr = try fmt(alloc, "docs_readmes: {s} is none of the programs the README gate built ({s}): docblocks makes this block's program otherwise than the README examples tool makes the example's\n", .{ p.file, a.programs }) };
    if (p.out) |out| {
        dir.copyFile(built, dir, out, .{}) catch |e| return fault(alloc, "cannot copy {s} to {s}: {s}", .{ built, out, @errorName(e) });
        return .{ .code = 0 };
    }
    const e = host.exec(host.ctx, alloc, &.{built}, p.env, p.cwd);
    return .{ .code = 126, .stderr = try fmt(alloc, "docs_readmes: cannot run {s}: {s}\n", .{ built, @errorName(e) }) };
}
