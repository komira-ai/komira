//! mojo_compile_refusals: one fixture of a `mojo_compile_refusals` target
//! (tools/build/mojo/compile_refusals.bzl). It compiles the fixture and passes
//! only when the compiler refuses it with the expected message.
//!
//!   mojo_compile_refusals --label <target> --fixture <path> --expect <text>
//!                         --out <dir> -- <compile command...>
//!
//! The compile command is the compile wrapper's (tools/mojo_compile.zig)
//! `mojo build --emit object` of the fixture. The tool creates <dir>, adds
//! `-o <dir>/<stem>.o` to the command, runs it and reads its exit status and
//! its output (stdout and stderr). The fixture is refused only when:
//!
//!   - the compile exited with a status from 1 to 127 that is not one of the
//!     wrapper's own: 2 (it refused its arguments), 3 (an empty output), 4
//!     (an output holding the working directory), 124 (its watchdog stopped
//!     an idle compiler), 126 and 127 (the compiler could not be started);
//!   - its output holds no `Stack dump:`, the banner of a compiler crash;
//!   - its output holds the expected text, byte for byte.
//!
//! Then the tool writes <dir>/refused.txt, one line naming the fixture and the
//! text, and exits 0. Otherwise it prints why, naming the target and the
//! fixture, then the last lines of the compiler's output, and exits 1: a
//! fixture that compiled, a refusal with another message, a compile the
//! watchdog stopped (exit 124), a crash (a signal, an exit of 128 or more, or
//! the crash banner) and a failure of the wrapper are each named apart, and
//! none of them is a refusal.
//!
//! Exit status: 0 refused with the text; 1 not; 2 a usage error or a failure
//! of the tool's own (it could not create <dir> or start the command).

const std = @import("std");

/// How the compile command ended.
pub const Outcome = union(enum) {
    exited: u8,
    signalled: u32,
};

pub const Verdict = enum { refused, compiled, other_message, hung, crashed, wrapper_failed };

/// The exit statuses below 128 that the compile wrapper makes itself
/// (tools/mojo_compile.zig), not the compiler; 124 is judged apart.
const WRAPPER_EXITS = [_]u8{ 2, 3, 4, 126, 127 };

/// The banner LLVM prints when the compiler crashes.
pub const CRASH_BANNER = "Stack dump:";

/// The last lines the tool prints of each output stream.
pub const TAIL_LINES = 40;

/// What the compile's result means for the fixture. `expect` is not empty
/// (parse refuses an empty one).
pub fn judge(outcome: Outcome, stdout: []const u8, stderr: []const u8, expect: []const u8) Verdict {
    const code = switch (outcome) {
        .signalled => return .crashed,
        .exited => |c| c,
    };
    if (code == 0) return .compiled;
    if (code == 124) return .hung;
    if (code >= 128) return .crashed;
    for (WRAPPER_EXITS) |w| {
        if (code == w) return .wrapper_failed;
    }
    if (holds(stdout, stderr, CRASH_BANNER)) return .crashed;
    if (!holds(stdout, stderr, expect)) return .other_message;
    return .refused;
}

fn holds(stdout: []const u8, stderr: []const u8, want: []const u8) bool {
    return std.mem.indexOf(u8, stderr, want) != null or std.mem.indexOf(u8, stdout, want) != null;
}

/// `exit N` or `signal N`.
pub fn statusText(a: std.mem.Allocator, outcome: Outcome) ![]u8 {
    return switch (outcome) {
        .exited => |c| std.fmt.allocPrint(a, "exit {d}", .{c}),
        .signalled => |s| std.fmt.allocPrint(a, "signal {d}", .{s}),
    };
}

/// The one line the tool writes for `v`.
pub fn explain(a: std.mem.Allocator, v: Verdict, outcome: Outcome, label: []const u8, fixture: []const u8, expect: []const u8) ![]u8 {
    const status = try statusText(a, outcome);
    defer a.free(status);
    const p = "mojo_compile_refusals: ";
    return switch (v) {
        .refused => std.fmt.allocPrint(a, p ++ "{s}: {s} is refused ({s}) with `{s}`", .{ label, fixture, status, expect }),
        .compiled => std.fmt.allocPrint(a, p ++ "{s}: {s} compiled, but it must be refused with `{s}`", .{ label, fixture, expect }),
        .other_message => std.fmt.allocPrint(a, p ++ "{s}: {s} is refused ({s}), but its output does not hold `{s}`", .{ label, fixture, status, expect }),
        .hung => std.fmt.allocPrint(a, p ++ "{s}: {s}: the compile watchdog stopped an idle compiler ({s}), which is not a refusal", .{ label, fixture, status }),
        .crashed => std.fmt.allocPrint(a, p ++ "{s}: {s}: the compiler crashed ({s}), which is not a refusal", .{ label, fixture, status }),
        .wrapper_failed => std.fmt.allocPrint(a, p ++ "{s}: {s}: the compile wrapper failed ({s}) before the compiler could refuse it", .{ label, fixture, status }),
    };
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

pub const Opts = struct {
    label: []const u8,
    fixture: []const u8,
    expect: []const u8,
    out: []const u8,
    cmd: []const []const u8,
};

pub const ParseError = error{ MissingValue, UnknownOption, MissingOption, EmptyExpect, NoCommand };

/// The options of `args` (the arguments after the program's name).
pub fn parse(args: []const []const u8) ParseError!Opts {
    var label: ?[]const u8 = null;
    var fixture: ?[]const u8 = null;
    var expect: ?[]const u8 = null;
    var out: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        const k = args[i];
        if (std.mem.eql(u8, k, "--")) {
            const cmd = args[i + 1 ..];
            if (cmd.len == 0) return error.NoCommand;
            const e = expect orelse return error.MissingOption;
            if (e.len == 0) return error.EmptyExpect;
            return .{
                .label = label orelse return error.MissingOption,
                .fixture = fixture orelse return error.MissingOption,
                .expect = e,
                .out = out orelse return error.MissingOption,
                .cmd = cmd,
            };
        }
        if (i + 1 >= args.len) return error.MissingValue;
        const v = args[i + 1];
        if (std.mem.eql(u8, k, "--label")) {
            label = v;
        } else if (std.mem.eql(u8, k, "--fixture")) {
            fixture = v;
        } else if (std.mem.eql(u8, k, "--expect")) {
            expect = v;
        } else if (std.mem.eql(u8, k, "--out")) {
            out = v;
        } else {
            return error.UnknownOption;
        }
    }
    return error.NoCommand;
}

/// What running the compile command gave.
pub const Ran = struct {
    outcome: Outcome,
    stdout: []const u8,
    stderr: []const u8,
};

/// `<out>/<stem>.o`, the object a fixture that compiles is written to.
pub fn objectPath(a: std.mem.Allocator, out: []const u8, fixture: []const u8) ![]u8 {
    const base = std.fs.path.basename(fixture);
    const stem = if (std.mem.endsWith(u8, base, ".mojo")) base[0 .. base.len - ".mojo".len] else base;
    return std.fmt.allocPrint(a, "{s}/{s}.o", .{ out, stem });
}

/// The name of the file a refusal writes in <out>.
pub const REFUSED_FILE = "refused.txt";

/// Compiles the fixture of `o` with `runner.spawn(a, argv)`, which runs a
/// command to its end (`Child` in the tool, a fake in its tests). True when
/// it is refused with the text (and <out>/refused.txt is written); false
/// with the reason and the output's last lines in `report`.
pub fn check(a: std.mem.Allocator, o: Opts, runner: anytype, report: *std.ArrayList(u8)) !bool {
    try std.fs.cwd().makePath(o.out);
    var argv = std.ArrayList([]const u8).empty;
    try argv.appendSlice(a, o.cmd);
    try argv.append(a, "-o");
    try argv.append(a, try objectPath(a, o.out, o.fixture));
    const ran = try runner.spawn(a, argv.items);
    const v = judge(ran.outcome, ran.stdout, ran.stderr, o.expect);
    const line = try explain(a, v, ran.outcome, o.label, o.fixture, o.expect);
    if (v == .refused) {
        var dir = try std.fs.cwd().openDir(o.out, .{});
        defer dir.close();
        try dir.writeFile(.{ .sub_path = REFUSED_FILE, .data = try std.fmt.allocPrint(a, "{s}\n", .{line}) });
        return true;
    }
    try report.appendSlice(a, line);
    try report.append(a, '\n');
    try appendStream(a, report, "stderr", ran.stderr);
    try appendStream(a, report, "stdout", ran.stdout);
    return false;
}

fn appendStream(a: std.mem.Allocator, report: *std.ArrayList(u8), name: []const u8, s: []const u8) !void {
    if (s.len == 0) {
        try report.appendSlice(a, try std.fmt.allocPrint(a, "(the compile's {s} is empty)\n", .{name}));
        return;
    }
    try report.appendSlice(a, try std.fmt.allocPrint(a, "the last lines of the compile's {s}:\n", .{name}));
    try report.appendSlice(a, lastLines(s, TAIL_LINES));
    if (s[s.len - 1] != '\n') try report.append(a, '\n');
}

const Child = struct {
    pub fn spawn(_: Child, a: std.mem.Allocator, argv: []const []const u8) !Ran {
        const r = try std.process.Child.run(.{ .allocator = a, .argv = argv, .max_output_bytes = 64 << 20 });
        const outcome: Outcome = switch (r.term) {
            .Exited => |c| .{ .exited = c },
            .Signal => |s| .{ .signalled = s },
            .Stopped => |s| .{ .signalled = s },
            .Unknown => |s| .{ .signalled = s },
        };
        return .{ .outcome = outcome, .stdout = r.stdout, .stderr = r.stderr };
    }
};

const USAGE = "usage: mojo_compile_refusals --label <target> --fixture <path> --expect <text> --out <dir> -- <compile command...>";

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const raw = std.process.argsAlloc(a) catch {
        std.debug.print("mojo_compile_refusals: out of memory reading the arguments\n", .{});
        return 2;
    };
    var args = std.ArrayList([]const u8).empty;
    for (raw[1..]) |s| args.append(a, s) catch return 2;
    const o = parse(args.items) catch |e| {
        std.debug.print("mojo_compile_refusals: {s}\n{s}\n", .{ @errorName(e), USAGE });
        return 2;
    };
    var report = std.ArrayList(u8).empty;
    const ok = check(a, o, Child{}, &report) catch |e| {
        std.debug.print("mojo_compile_refusals: {s}: {s}: {s}\n", .{ o.label, o.fixture, @errorName(e) });
        return 2;
    };
    if (ok) return 0;
    std.debug.print("{s}", .{report.items});
    return 1;
}
