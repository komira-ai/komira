//! `run-task-example`: one task example of the Mojo tree, or one of its
//! probes, compiled, run from an empty folder and judged
//! (docs/design/task_examples_languages.md, section 4; the rule is
//! tools/build/mojo/task_examples.bzl).
//!
//!   tool run-task-example --tree <dir> --display <tree name>
//!       (--task <rank>-<slug> | --probe <rank>-<slug>/<name>)
//!       --compile <file> --run <file> --work <dir> --out <file>
//!       [--lib-dir <dir>]... [--expect-failure <line>] [--store <file>]
//!
//! The program (`example.mojo`, or `probe_<name>.mojo`) of <tree>/<task> is
//! copied to `<work>/p/<tree name>/<task>/`, so the compiler names it by its
//! path in the repository. --compile is a file of words, one per line: the
//! compile of a program against the Mojo packages it may import, up to the
//! program and the output (`mojo_compile_cmd` of tools/build/mojo, ending in
//! `--` and the compiler's own arguments). The tool adds the source root
//! `<work>/p` before the `--`, then the program, `-o` and the executable.
//! --run is a file of words too: the gate that runs every welded test
//! (`gate mojo` of tools/build/run) up to its label; the tool adds the label,
//! the test, its marker, `--stdout` and each --lib-dir. The gate starts the
//! program in an empty folder. A task is held to its expected_output.txt
//! byte for byte (output.zig); a probe is held to the one line of its
//! probe_<name>.error.txt, the message of the error its `main` raised.
//!
//! --store is a file of words too: the command of an object-store stand-in
//! the program reads from (Mojo has no HTTP server to start one with). After
//! the compile, the tool creates the folder the gate runs the program from
//! (`<work>/root/share`) and starts the store as
//! `<words> --root <that folder, absolute>`, with its standard error in
//! `<work>/store.log`. The store prints one line, the endpoints separated by
//! spaces, and serves until it is killed; the tool reads that line (for as
//! long as the store is never silent for `store_start_s` seconds, and at
//! most `store_line_max` bytes) and gives each endpoint to the gate as one
//! `--arg`, last, so the program receives them as its arguments in order. The
//! store is killed (SIGKILL) and reaped once the gate returns, on every path.
//! A store that cannot be run, exits, prints an empty line or prints no line
//! in time is refused:
//! `D/<file>: the object store stand-in did not start: <reason>`, with the
//! store's log as the detail.
//!
//! The verdict is one line, a refusal, or none. With D the display name and
//! the task folder, `D/<task>`:
//!
//!   D/<file>:<line>:<col>: error: <message>   the program does not compile
//!                                               (the compiler's first error)
//!   D/<file>: does not compile (exit <code>)    it does not, and names no error
//!   D/example.mojo: main raised "<message>"     the example raised
//!   D/<file>: exited <code>                     it exited non-zero, raising nothing
//!   D/expected_output.txt:<n>: expected "<line>", printed "<line>"
//!   D/probe_<name>.mojo: ran to the end, but probe_<name>.error.txt says ...
//!   D/probe_<name>.error.txt:1: expected "<line>", raised "<line>"
//!   D/probe_<name>.mojo:<line>:<col>: error: <message>, and a probe fails ...
//!   D/<file>: the object store stand-in did not start: <reason>
//!
//! The detail (the compiler's output, the gate's, both texts of a differing
//! output) is printed before the verdict, which is the last line. Without
//! --expect-failure the run writes <out> and exits 0 when there is no
//! refusal, and exits 1 otherwise. With it, the run passes only when the
//! refusal is exactly that line. The verdicts are pure (no I/O); `command`
//! runs the compile and the gate.

const std = @import("std");
const Allocator = std.mem.Allocator;
const output = @import("output.zig");

pub const example_file = "example.mojo";
pub const expected_file = "expected_output.txt";

/// The line the Mojo runtime writes to standard error when `main` raises,
/// up to the error's message.
pub const raised_prefix = "Unhandled exception caught during execution: ";

/// A refusal: its line, and the detail printed before it.
pub const Verdict = struct { line: []const u8, detail: []const u8 = "" };

/// `s` with each line feed and carriage return written out (`\n`, `\r`), so
/// that a verdict stays one line.
pub fn oneLine(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    if (std.mem.indexOfAny(u8, s, "\r\n") == null) return s;
    var out = std.ArrayList(u8).empty;
    for (s) |c| switch (c) {
        '\n' => try out.appendSlice(a, "\\n"),
        '\r' => try out.appendSlice(a, "\\r"),
        else => try out.append(a, c),
    };
    return out.toOwnedSlice(a);
}

/// `text` with every `prefix` taken out, each of `prefixes` in turn (the
/// directory the program was compiled from, as the compiler may name it).
pub fn unprefixed(a: Allocator, text: []const u8, prefixes: []const []const u8) Allocator.Error![]const u8 {
    var cur = text;
    for (prefixes) |p| {
        if (p.len == 0) continue;
        cur = try std.mem.replaceOwned(u8, a, cur, p, "");
    }
    return cur;
}

/// The first line of `text` that holds `: error: `, the compiler's first
/// error, less a carriage return; null when there is none.
pub fn firstError(text: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimRight(u8, raw, "\r");
        if (std.mem.indexOf(u8, line, ": error: ") != null) return line;
    }
    return null;
}

/// The refusal of a compile of `file` that exited `code` printing `text`
/// (its paths already relative to the repository), or null when it exited
/// 0. The compiler names the file by its path in the repository, which is
/// `<display>/<file>`; its first error is the verdict. A probe's refusal says
/// that a probe must compile.
pub fn compileVerdict(a: Allocator, display: []const u8, file: []const u8, probe: bool, code: u32, text: []const u8) Allocator.Error!?Verdict {
    if (code == 0) return null;
    const line = if (firstError(text)) |e|
        e
    else
        try std.fmt.allocPrint(a, "{s}/{s}: does not compile (exit {d})", .{ display, file, code });
    if (!probe) return .{ .line = line, .detail = text };
    return .{
        .line = try std.fmt.allocPrint(a, "{s}, and a probe fails for what komira cannot do yet, when it runs, never for a compile error", .{line}),
        .detail = text,
    };
}

/// The message of the error the program's `main` raised: the rest of the
/// last line of `log` that starts with `raised_prefix`; null when it raised
/// nothing.
pub fn raisedMessage(log: []const u8) ?[]const u8 {
    var found: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimRight(u8, raw, "\r");
        if (std.mem.startsWith(u8, line, raised_prefix)) found = line[raised_prefix.len..];
    }
    return found;
}

/// What the run of the program left: the gate's exit status, what the
/// program printed to standard output, and the gate's log (the program's
/// standard error, and the gate's banner when it failed).
pub const Run = struct { code: u32, stdout: []const u8, log: []const u8 };

fn exited(a: Allocator, display: []const u8, file: []const u8, code: u32) Allocator.Error!Verdict {
    return .{ .line = try std.fmt.allocPrint(a, "{s}/{s}: exited {d}", .{ display, file, code }) };
}

/// The refusal of the run of a task's example, or null when it exited 0 and
/// printed `want` byte for byte. `display` is `<tree>/<task>`.
pub fn exampleVerdict(a: Allocator, display: []const u8, run: Run, want: []const u8) Allocator.Error!?Verdict {
    if (run.code != 0) {
        if (raisedMessage(run.log)) |m| {
            return .{ .line = try std.fmt.allocPrint(a, "{s}/{s}: main raised \"{s}\"", .{ display, example_file, m }) };
        }
        return try exited(a, display, example_file, run.code);
    }
    const shown = try std.fmt.allocPrint(a, "{s}/{s}", .{ display, expected_file });
    const text = (try output.compare(a, shown, want, run.stdout)) orelse return null;
    // The first line of the compare is the verdict; the rest is the detail.
    const end = std.mem.indexOfScalar(u8, text, '\n') orelse text.len;
    return .{ .line = text[0..end], .detail = if (end < text.len) text[end + 1 ..] else "" };
}

/// The one line of a probe's `.error.txt`: the file less its final line feed.
pub fn probeWant(text: []const u8) []const u8 {
    return if (std.mem.endsWith(u8, text, "\n")) text[0 .. text.len - 1] else text;
}

/// The refusal of the run of probe `name` of the task `display`, or null when
/// its `main` raised `want`. A probe that ran to the end is refused, and so is
/// one that exited non-zero without raising.
pub fn probeVerdict(a: Allocator, display: []const u8, name: []const u8, run: Run, want: []const u8) Allocator.Error!?Verdict {
    const file = try std.fmt.allocPrint(a, "probe_{s}.mojo", .{name});
    const want_line = try oneLine(a, want);
    if (run.code == 0) {
        return .{ .line = try std.fmt.allocPrint(a, "{s}/{s}: ran to the end, but probe_{s}.error.txt says it fails with \"{s}\": if komira does this now, update the page, its catalogue status and the probe", .{ display, file, name, want_line }) };
    }
    const got = raisedMessage(run.log) orelse return try exited(a, display, file, run.code);
    if (std.mem.eql(u8, got, want)) return null;
    return .{ .line = try std.fmt.allocPrint(a, "{s}/probe_{s}.error.txt:1: expected \"{s}\", raised \"{s}\"", .{ display, name, want_line, got }) };
}

/// What a run comes to: the text of the marker file to write, or the line
/// that ends the run with exit status 1.
pub const Decision = union(enum) { pass: []const u8, fail: []const u8 };

/// The decision for `verdict` (null: no refusal). Without `expected` the run
/// passes when there is none. With it, the run passes only when the refusal is
/// exactly that line.
pub fn decide(a: Allocator, expected: ?[]const u8, verdict: ?[]const u8) Allocator.Error!Decision {
    const want = expected orelse {
        const line = verdict orelse return .{ .pass = "PASS\n" };
        return .{ .fail = line };
    };
    const got = verdict orelse return .{ .fail = try std.fmt.allocPrint(a, "run-task-example: was expected to fail with \"{s}\", and it passed", .{want}) };
    if (std.mem.eql(u8, got, want)) return .{ .pass = try std.fmt.allocPrint(a, "PASS (failed as expected: {s})\n", .{want}) };
    return .{ .fail = try std.fmt.allocPrint(a, "run-task-example: was expected to fail with \"{s}\", and it failed with \"{s}\"", .{ want, got }) };
}

/// Whether `s` names one folder: not empty, not `.` or `..`, no `/`.
pub fn isName(s: []const u8) bool {
    return s.len > 0 and !std.mem.eql(u8, s, ".") and !std.mem.eql(u8, s, "..") and std.mem.indexOfScalar(u8, s, '/') == null and std.mem.indexOfScalar(u8, s, 0) == null;
}

/// A probe flag `<rank>-<slug>/<name>` in its two names; null for any other text.
pub fn splitProbe(s: []const u8) ?struct { task: []const u8, name: []const u8 } {
    const slash = std.mem.indexOfScalar(u8, s, '/') orelse return null;
    const task = s[0..slash];
    const name = s[slash + 1 ..];
    if (!isName(task) or !isName(name)) return null;
    return .{ .task = task, .name = name };
}

/// The words of a command file: one per non-empty line.
pub fn words(a: Allocator, text: []const u8) Allocator.Error![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| {
        if (l.len > 0) try out.append(a, l);
    }
    return out.toOwnedSlice(a);
}

/// `compile` (a compile command, its compiler's arguments after `--`) with
/// `--source-root=<root>` before the `--`, so the compiler names a file by its
/// path below `root`; then the program and its output.
pub fn compileArgv(a: Allocator, compile: []const []const u8, root: []const u8, program: []const u8, exe: []const u8) error{ OutOfMemory, NoSeparator }![]const []const u8 {
    const at = for (compile, 0..) |w, i| {
        if (std.mem.eql(u8, w, "--")) break i;
    } else return error.NoSeparator;
    const option = try std.fmt.allocPrint(a, "--source-root={s}", .{root});
    return std.mem.concat(a, []const u8, &.{ compile[0..at], &.{option}, compile[at..], &.{ program, "-o", exe } });
}

/// `run` (the gate up to its label) with the label, the test, its marker, its
/// stdout file and a `--lib-dir` for each of `lib_dirs`, then `args` (the
/// gate's `--arg`s, which follow the `--lib-dir`s).
pub fn runArgv(a: Allocator, run: []const []const u8, label: []const u8, test_exe: []const u8, marker: []const u8, stdout_file: []const u8, lib_dirs: []const []const u8, args: []const []const u8) Allocator.Error![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    try out.appendSlice(a, run);
    try out.appendSlice(a, &.{ "--label", label, "--test", test_exe, "--marker", marker, "--stdout", stdout_file });
    for (lib_dirs) |d| try out.appendSlice(a, &.{ "--lib-dir", d });
    try out.appendSlice(a, args);
    return out.toOwnedSlice(a);
}

/// How long the tool waits for the store's endpoint line, in seconds.
pub const store_start_s: u32 = 60;

/// `--arg <word>` for each space-separated word of the first line of `text`
/// (the store's endpoints); `text` must hold a line feed, and the line a word.
pub fn storeArgs(a: Allocator, text: []const u8) error{ OutOfMemory, NoLineFeed, EmptyLine }![]const []const u8 {
    const end = std.mem.indexOfScalar(u8, text, '\n') orelse return error.NoLineFeed;
    const line = std.mem.trimRight(u8, text[0..end], "\r");
    var out = std.ArrayList([]const u8).empty;
    var parts = std.mem.splitScalar(u8, line, ' ');
    while (parts.next()) |w| {
        if (w.len == 0) continue;
        try out.appendSlice(a, &.{ "--arg", w });
    }
    if (out.items.len == 0) return error.EmptyLine;
    return out.toOwnedSlice(a);
}

/// The refusal of a store that did not start, for `reason`, with the store's
/// `log` as the detail. `display` is `<tree>/<task>`.
pub fn storeVerdict(a: Allocator, display: []const u8, file: []const u8, reason: []const u8, log: []const u8) Allocator.Error!Verdict {
    return .{
        .line = try std.fmt.allocPrint(a, "{s}/{s}: the object store stand-in did not start: {s}", .{ display, file, reason }),
        .detail = log,
    };
}

/// What the wait for the store's first line came to.
pub const Wait = union(enum) {
    /// The bytes read, up to and including the first line feed.
    line: []const u8,
    /// The pipe closed before a line feed.
    eof,
    /// No byte within the budget of one wait.
    timeout,
};

/// The most the store may print before its first line feed: more is read
/// as a line without one, which `storeArgs` refuses.
pub const store_line_max: usize = 4096;

/// Reads `fd` until its first line feed. Each wait for more bytes is at most
/// `budget_ms`, so a store silent that long is a timeout, and one that prints
/// `store_line_max` bytes with no line feed ends the read: no clock is read.
pub fn awaitLine(a: Allocator, fd: std.posix.fd_t, budget_ms: u64) Allocator.Error!Wait {
    var got = std.ArrayList(u8).empty;
    while (true) {
        var fds = [1]std.posix.pollfd{.{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 }};
        const ready = std.posix.poll(&fds, @intCast(@min(budget_ms, std.math.maxInt(i32)))) catch return .eof;
        if (ready == 0) return .timeout;
        var buf: [1024]u8 = undefined;
        const room = store_line_max - got.items.len;
        const n = std.posix.read(fd, buf[0..@min(buf.len, room)]) catch return .eof;
        if (n == 0) return .eof;
        if (std.mem.indexOfScalar(u8, buf[0..n], '\n')) |at| {
            try got.appendSlice(a, buf[0 .. at + 1]);
            return .{ .line = try got.toOwnedSlice(a) };
        }
        try got.appendSlice(a, buf[0..n]);
        if (got.items.len == store_line_max) return .{ .line = try got.toOwnedSlice(a) };
    }
}

/// A running store, and what it took to stop it.
const Store = struct {
    child: std.process.Child,
    /// The read end of the store's standard error, owned here, not by `child`.
    err: std.fs.File,
    log: std.fs.File,
    drain: std.Thread,
    exit: ?u32 = null,
    /// Why the store could not be run, when the wait names it (its command
    /// was not found or could not be executed).
    failed: ?[]const u8 = null,

    fn copyLog(src: std.fs.File, dst: std.fs.File) void {
        var buf: [4096]u8 = undefined;
        var keep = true;
        while (true) {
            const n = src.read(&buf) catch return;
            if (n == 0) return;
            // A log that cannot be written is left behind; the pipe is still
            // read, so the store never blocks on it.
            if (keep) dst.writeAll(buf[0..n]) catch {
                keep = false;
            };
        }
    }

    /// Kills the store (SIGKILL), waits for it and for its log; the exit status (of the
    /// process, if it had already exited). Safe to call again.
    fn stop(self: *Store) u32 {
        if (self.exit) |e| return e;
        // SIGKILL, not Child.kill's SIGTERM: a store that handles SIGTERM
        // would keep the wait below from ending. A store already gone is
        // reaped all the same.
        std.posix.kill(self.child.id, std.posix.SIG.KILL) catch {};
        const term = self.child.wait() catch |e| blk: {
            self.failed = @errorName(e);
            break :blk std.process.Child.Term{ .Unknown = 0 };
        };
        self.drain.join();
        self.err.close();
        self.log.close();
        self.exit = exitCode(term);
        return self.exit.?;
    }
};

fn startStore(dir: std.fs.Dir, argv: []const []const u8, log_path: []const u8, a: Allocator) !Store {
    const log = try dir.createFile(log_path, .{});
    errdefer log.close();
    var child = std.process.Child.init(argv, a);
    child.cwd_dir = dir;
    child.stdin_behavior = .Ignore;
    child.stdout_behavior = .Pipe;
    child.stderr_behavior = .Pipe;
    try child.spawn();
    // The pipe of the store's standard error is read by a thread of ours, so
    // `child` does not close it under that thread.
    const err = child.stderr.?;
    child.stderr = null;
    const drain = std.Thread.spawn(.{}, Store.copyLog, .{ err, log }) catch |e| {
        _ = child.kill() catch {};
        err.close();
        return e;
    };
    return .{ .child = child, .err = err, .log = log, .drain = drain };
}

/// The flags of the command, or why they are refused.
pub const Flags = struct {
    tree: []const u8,
    display: []const u8,
    task: []const u8,
    /// The probe's name; null for the task's example.
    probe: ?[]const u8,
    compile: []const u8,
    run: []const u8,
    work: []const u8,
    out: []const u8,
    lib_dirs: []const []const u8,
    expect_failure: ?[]const u8,
    /// The file of words that is the object store stand-in's command; null for none.
    store: ?[]const u8,
};

pub const Parsed = union(enum) { flags: Flags, refused: []const u8 };

const ONCE = [_][]const u8{ "tree", "display", "task", "probe", "compile", "run", "work", "out", "expect-failure", "store" };
const REQUIRED = [_][]const u8{ "tree", "display", "compile", "run", "work", "out" };

/// The flags of argv (after the subcommand): each `--name value` or
/// `--name=value`, `--lib-dir` repeated, every other once.
pub fn parse(a: Allocator, argv: []const []const u8) Allocator.Error!Parsed {
    var once: [ONCE.len]?[]const u8 = .{null} ** ONCE.len;
    var lib_dirs = std.ArrayList([]const u8).empty;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (!std.mem.startsWith(u8, arg, "--")) return .{ .refused = try std.fmt.allocPrint(a, "run-task-example: {s} is not a flag", .{arg}) };
        var name = arg[2..];
        var value: []const u8 = undefined;
        if (std.mem.indexOfScalar(u8, name, '=')) |eq| {
            value = name[eq + 1 ..];
            name = name[0..eq];
        } else if (i + 1 < argv.len) {
            i += 1;
            value = argv[i];
        } else {
            return .{ .refused = try std.fmt.allocPrint(a, "run-task-example: --{s} needs a value", .{name}) };
        }
        if (value.len == 0) return .{ .refused = try std.fmt.allocPrint(a, "run-task-example: --{s} is empty", .{name}) };
        if (std.mem.eql(u8, name, "lib-dir")) {
            try lib_dirs.append(a, value);
            continue;
        }
        const k = for (ONCE, 0..) |n, j| {
            if (std.mem.eql(u8, n, name)) break j;
        } else return .{ .refused = try std.fmt.allocPrint(a, "run-task-example: unknown flag --{s}", .{name}) };
        if (once[k] != null) return .{ .refused = try std.fmt.allocPrint(a, "run-task-example: --{s} given twice", .{name}) };
        once[k] = value;
    }
    for (REQUIRED) |r| {
        const k = for (ONCE, 0..) |n, j| {
            if (std.mem.eql(u8, n, r)) break j;
        } else unreachable;
        if (once[k] == null) return .{ .refused = try std.fmt.allocPrint(a, "run-task-example needs --{s}", .{r}) };
    }
    const task_flag = once[2];
    const probe_flag = once[3];
    if (task_flag == null and probe_flag == null) return .{ .refused = "run-task-example needs --task or --probe" };
    if (task_flag != null and probe_flag != null) return .{ .refused = "run-task-example takes --task or --probe, not both" };
    var task: []const u8 = undefined;
    var probe: ?[]const u8 = null;
    if (task_flag) |t| {
        if (!isName(t)) return .{ .refused = try std.fmt.allocPrint(a, "run-task-example: --task is <rank>-<slug>, not {s}", .{t}) };
        task = t;
    } else {
        const parts = splitProbe(probe_flag.?) orelse return .{ .refused = try std.fmt.allocPrint(a, "run-task-example: --probe is <rank>-<slug>/<name>, not {s}", .{probe_flag.?}) };
        task = parts.task;
        probe = parts.name;
    }
    return .{ .flags = .{
        .tree = once[0].?,
        .display = once[1].?,
        .task = task,
        .probe = probe,
        .compile = once[4].?,
        .run = once[5].?,
        .work = once[6].?,
        .out = once[7].?,
        .lib_dirs = try lib_dirs.toOwnedSlice(a),
        .expect_failure = once[8],
        .store = once[9],
    } };
}

/// What the command does: its exit status and the text it prints.
pub const Outcome = struct { code: u8, stdout: []const u8 };

fn refused(a: Allocator, comptime f: []const u8, args: anytype) Outcome {
    const text = std.fmt.allocPrint(a, "readme-examples: " ++ f ++ "\n", args) catch "readme-examples: out of memory\n";
    return .{ .code = 2, .stdout = text };
}

/// The end of a run: on a pass, `out` written; on a refusal, the detail and
/// the line printed, exit 1.
pub fn finish(a: Allocator, dir: std.fs.Dir, out: []const u8, expected: ?[]const u8, verdict: ?Verdict) Outcome {
    const decision = decide(a, expected, if (verdict) |v| v.line else null) catch return refused(a, "out of memory", .{});
    switch (decision) {
        .pass => |text| {
            dir.writeFile(.{ .sub_path = out, .data = text }) catch |e| return refused(a, "cannot write {s}: {s}", .{ out, @errorName(e) });
            return .{ .code = 0, .stdout = "" };
        },
        .fail => |line| {
            const detail = if (verdict) |v| v.detail else "";
            const sep: []const u8 = if (detail.len > 0 and detail[detail.len - 1] != '\n') "\n" else "";
            const text = std.fmt.allocPrint(a, "{s}{s}{s}\n", .{ detail, sep, line }) catch return refused(a, "out of memory", .{});
            return .{ .code = 1, .stdout = text };
        },
    }
}

fn exitCode(term: std.process.Child.Term) u32 {
    return switch (term) {
        .Exited => |c| c,
        .Signal => |s| 128 + s,
        else => 255,
    };
}

/// Runs the compile and the gate for `argv` (after the subcommand), paths
/// relative to `dir`, the directory the action runs in.
pub fn command(a: Allocator, dir: std.fs.Dir, argv: []const []const u8) Outcome {
    const f = switch (parse(a, argv) catch return refused(a, "out of memory", .{})) {
        .flags => |f| f,
        .refused => |why| return refused(a, "{s}", .{why}),
    };
    const file: []const u8 = if (f.probe) |n| (std.fmt.allocPrint(a, "probe_{s}.mojo", .{n}) catch return refused(a, "out of memory", .{})) else example_file;
    const held: []const u8 = if (f.probe) |n| (std.fmt.allocPrint(a, "probe_{s}.error.txt", .{n}) catch return refused(a, "out of memory", .{})) else expected_file;
    const p = struct {
        fn join(al: Allocator, parts: []const []const u8) []const u8 {
            return std.fs.path.join(al, parts) catch @panic("out of memory");
        }
    };
    const program_path = p.join(a, &.{ f.tree, f.task, file });
    const held_path = p.join(a, &.{ f.tree, f.task, held });
    const program = dir.readFileAlloc(a, program_path, 1 << 24) catch |e| return refused(a, "cannot read {s}: {s}", .{ program_path, @errorName(e) });
    const want = dir.readFileAlloc(a, held_path, 1 << 24) catch |e| return refused(a, "cannot read {s}: {s}", .{ held_path, @errorName(e) });
    const compile_text = dir.readFileAlloc(a, f.compile, 1 << 24) catch |e| return refused(a, "cannot read {s}: {s}", .{ f.compile, @errorName(e) });
    const run_text = dir.readFileAlloc(a, f.run, 1 << 24) catch |e| return refused(a, "cannot read {s}: {s}", .{ f.run, @errorName(e) });
    const run_words = words(a, run_text) catch return refused(a, "out of memory", .{});
    if (run_words.len == 0) return refused(a, "{s} is empty: it is the gate's command", .{f.run});
    const display = std.fmt.allocPrint(a, "{s}/{s}", .{ f.display, f.task }) catch return refused(a, "out of memory", .{});

    // The program at its path in the repository, below the source root.
    const root = p.join(a, &.{ f.work, "p" });
    const staged_dir = p.join(a, &.{ root, f.display, f.task });
    dir.makePath(staged_dir) catch |e| return refused(a, "cannot create {s}: {s}", .{ staged_dir, @errorName(e) });
    const staged = p.join(a, &.{ staged_dir, file });
    dir.writeFile(.{ .sub_path = staged, .data = program }) catch |e| return refused(a, "cannot write {s}: {s}", .{ staged, @errorName(e) });
    const bin = p.join(a, &.{ f.work, "root", "bin" });
    dir.makePath(bin) catch |e| return refused(a, "cannot create {s}: {s}", .{ bin, @errorName(e) });
    const stem = file[0 .. file.len - ".mojo".len];
    const exe = p.join(a, &.{ bin, stem });
    const root_abs = dir.realpathAlloc(a, root) catch |e| return refused(a, "cannot resolve {s}: {s}", .{ root, @errorName(e) });

    const compile_words = words(a, compile_text) catch return refused(a, "out of memory", .{});
    const compile_argv = compileArgv(a, compile_words, root, staged, exe) catch |e| switch (e) {
        error.NoSeparator => return refused(a, "{s} holds no `--`: it is a compile command, up to the compiler's arguments", .{f.compile}),
        error.OutOfMemory => return refused(a, "out of memory", .{}),
    };
    const built = std.process.Child.run(.{ .allocator = a, .argv = compile_argv, .cwd_dir = dir, .max_output_bytes = 1 << 26 }) catch |e| {
        return refused(a, "cannot run {s}: {s}", .{ compile_argv[0], @errorName(e) });
    };
    const compile_out = std.mem.concat(a, u8, &.{ built.stdout, built.stderr }) catch return refused(a, "out of memory", .{});
    const prefixes = [_][]const u8{
        std.fmt.allocPrint(a, "{s}/", .{root_abs}) catch return refused(a, "out of memory", .{}),
        std.fmt.allocPrint(a, "{s}/", .{root}) catch return refused(a, "out of memory", .{}),
    };
    const compile_shown = unprefixed(a, compile_out, &prefixes) catch return refused(a, "out of memory", .{});
    if (compileVerdict(a, display, file, f.probe != null, exitCode(built.term), compile_shown) catch return refused(a, "out of memory", .{})) |v| {
        return finish(a, dir, f.out, f.expect_failure, v);
    }

    // The object store stand-in, when there is one: started in the folder the
    // gate runs the program from, and stopped on every path out.
    var store: ?Store = null;
    defer if (store) |*s| {
        _ = s.stop();
    };
    var store_args: []const []const u8 = &.{};
    if (f.store) |store_file| {
        const store_text = dir.readFileAlloc(a, store_file, 1 << 24) catch |e| return refused(a, "cannot read {s}: {s}", .{ store_file, @errorName(e) });
        const store_words = words(a, store_text) catch return refused(a, "out of memory", .{});
        if (store_words.len == 0) return refused(a, "{s} is empty: it is the object store stand-in's command", .{store_file});
        const share = p.join(a, &.{ f.work, "root", "share" });
        dir.makePath(share) catch |e| return refused(a, "cannot create {s}: {s}", .{ share, @errorName(e) });
        const share_abs = dir.realpathAlloc(a, share) catch |e| return refused(a, "cannot resolve {s}: {s}", .{ share, @errorName(e) });
        const store_argv = std.mem.concat(a, []const u8, &.{ store_words, &.{ "--root", share_abs } }) catch return refused(a, "out of memory", .{});
        const log_path = p.join(a, &.{ f.work, "store.log" });
        store = startStore(dir, store_argv, log_path, a) catch |e| return refused(a, "cannot run {s}: {s}", .{ store_argv[0], @errorName(e) });
        const waited = awaitLine(a, store.?.child.stdout.?.handle, @as(u64, store_start_s) * 1000) catch return refused(a, "out of memory", .{});
        const reason: []const u8 = switch (waited) {
            .line => |l| blk: {
                if (storeArgs(a, l)) |args| {
                    store_args = args;
                    break :blk "";
                } else |e| switch (e) {
                    error.OutOfMemory => return refused(a, "out of memory", .{}),
                    error.NoLineFeed, error.EmptyLine => break :blk "it printed an empty line of endpoints",
                }
            },
            .eof => eof: {
                const code = store.?.stop();
                if (store.?.failed) |why| break :eof std.fmt.allocPrint(a, "it could not be run ({s})", .{why}) catch return refused(a, "out of memory", .{});
                break :eof std.fmt.allocPrint(a, "it exited (exit {d}) before printing its endpoints", .{code}) catch return refused(a, "out of memory", .{});
            },
            .timeout => std.fmt.allocPrint(a, "it printed no endpoints, and nothing for {d} s", .{store_start_s}) catch return refused(a, "out of memory", .{}),
        };
        if (reason.len > 0) {
            _ = store.?.stop();
            const log = dir.readFileAlloc(a, log_path, 1 << 20) catch "";
            const v = storeVerdict(a, display, file, reason, log) catch return refused(a, "out of memory", .{});
            return finish(a, dir, f.out, f.expect_failure, v);
        }
    }

    // The run, through the gate, from an empty folder.
    const marker = p.join(a, &.{ f.work, "gate.passed" });
    const stdout_file = p.join(a, &.{ f.work, "stdout.txt" });
    const label = std.fmt.allocPrint(a, "{s}/{s}", .{ display, file }) catch return refused(a, "out of memory", .{});
    const run_argv = runArgv(a, run_words, label, exe, marker, stdout_file, f.lib_dirs, store_args) catch return refused(a, "out of memory", .{});
    const ran = std.process.Child.run(.{ .allocator = a, .argv = run_argv, .cwd_dir = dir, .max_output_bytes = 1 << 26 }) catch |e| {
        return refused(a, "cannot run {s}: {s}", .{ run_argv[0], @errorName(e) });
    };
    const code = exitCode(ran.term);
    const printed = dir.readFileAlloc(a, stdout_file, 1 << 26) catch |e| switch (e) {
        // A gate that failed before the program ran writes no stdout file;
        // its exit status names the failure.
        error.FileNotFound => if (code == 0) return refused(a, "the gate exited 0 and wrote no {s}", .{stdout_file}) else "",
        else => return refused(a, "cannot read {s}: {s}", .{ stdout_file, @errorName(e) }),
    };
    const log = std.mem.concat(a, u8, &.{ ran.stdout, ran.stderr }) catch return refused(a, "out of memory", .{});
    const run = Run{ .code = code, .stdout = printed, .log = log };
    const found = if (f.probe) |n|
        (probeVerdict(a, display, n, run, probeWant(want)) catch return refused(a, "out of memory", .{}))
    else
        (exampleVerdict(a, display, run, want) catch return refused(a, "out of memory", .{}));
    if (found) |v| {
        const detail = std.mem.concat(a, u8, &.{ log, v.detail }) catch return refused(a, "out of memory", .{});
        return finish(a, dir, f.out, f.expect_failure, .{ .line = v.line, .detail = detail });
    }
    return finish(a, dir, f.out, f.expect_failure, null);
}
