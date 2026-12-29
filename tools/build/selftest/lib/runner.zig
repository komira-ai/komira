//! The runner: every buck2 command a scenario issues.
//!
//! It adds `--isolation-dir selftest_<scenario>` to every command in the
//! checkout (a scratch tree is its own project root and uses the default
//! isolation dir), and `-c komira_selftest.inner=true` to every command that
//! reads the build configuration. It captures the exit status, stdout and
//! stderr of each command into a log file under the scenario's log
//! directory (its argv and working directory are written before it starts, so
//! a command that never ends is named in the log directory), and stops every
//! daemon it started (`buck2 [--isolation-dir ...] kill`) when the scenario
//! ends, failed or not.
//!
//! It holds the scenario to its budget (`--budget-s`), counted in the
//! scenario's own time (budget.zig): a command that sends work to the farm
//! (`build`, `test`, `bxl`) is given `--event-log <log>.events.json-lines`,
//! and while it runs the runner reads what buck2 has written there, once a
//! second and when the command ends. When an action or a test's run, or the
//! scenario, goes past the budget, or the event log cannot be read, the
//! runner stops the command and fails with error.Stopped; `stopped` says
//! which command (its number, words and log), and which action or test ran
//! past the budget or which one the command was waiting for.
const std = @import("std");
const budget = @import("budget.zig");
const whatran = @import("whatran.zig");

pub const INNER_KEY = "komira_selftest.inner=true";

pub const Opts = struct {
    /// `section.key=value` pairs, each passed as `-c <pair>`.
    cfg: []const []const u8 = &.{},
    target_platforms: ?[]const u8 = null,
    /// Whether the command takes `-c` (`kill`, `log` and `root` do not).
    configured: bool = true,
    /// A scratch tree's root; null is the checkout, under the isolation dir.
    cwd: ?[]const u8 = null,
    /// Whether the daemon this command reaches is stopped at the end (`kill` itself is not tracked).
    track: bool = true,
    /// Whether the command is held to the budget: every command but the
    /// `kill`s that end the scenario, which run after a stop too.
    budgeted: bool = true,
};

/// The subcommands that send work to the farm: each is given an event log,
/// which the runner reads as it is written.
pub fn watched(subcommand: []const u8) bool {
    for ([_][]const u8{ "build", "bxl", "test" }) |w| {
        if (std.mem.eql(u8, subcommand, w)) return true;
    }
    return false;
}

pub const Result = struct {
    /// The exit status, or null when the command was killed or signalled.
    exit: ?u8,
    stdout: []const u8,
    stderr: []const u8,
    log: []const u8,

    pub fn ok(r: Result) bool {
        return r.exit != null and r.exit.? == 0;
    }
};

const Daemon = struct { cwd: ?[]const u8 };

/// The argv of one inner command: buck2, the isolation dir (in the
/// checkout), the subcommand and its words, then the event log, the inner
/// key and the `-c` pairs and target platforms, all before a `--` the words
/// may hold.
pub fn argv(a: std.mem.Allocator, buck2: []const u8, isolation_dir: ?[]const u8, words: []const []const u8, opts: Opts, event_log: ?[]const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    try out.append(a, buck2);
    if (isolation_dir) |d| try out.appendSlice(a, &.{ "--isolation-dir", d });
    var split = words.len;
    for (words, 0..) |w, i| {
        if (std.mem.eql(u8, w, "--")) {
            split = i;
            break;
        }
    }
    try out.appendSlice(a, words[0..split]);
    if (event_log) |e| try out.appendSlice(a, &.{ "--event-log", e });
    if (opts.configured) {
        try out.appendSlice(a, &.{ "-c", INNER_KEY });
        for (opts.cfg) |c| try out.appendSlice(a, &.{ "-c", c });
        if (opts.target_platforms) |p| try out.appendSlice(a, &.{ "--target-platforms", p });
    }
    try out.appendSlice(a, words[split..]);
    return out.toOwnedSlice(a);
}

pub const Runner = struct {
    a: std.mem.Allocator,
    buck2: []const u8,
    /// The checkout's root (the scenario's working directory).
    root: []const u8,
    isolation_dir: []const u8,
    log_dir: []const u8,
    env: std.process.EnvMap,
    n: usize = 0,
    daemons: std.ArrayList(Daemon),
    /// The scenario's budget, and the own time of its commands that ended.
    limit: u64,
    spent: u64 = 0,
    /// Why the runner stopped a command (error.Stopped).
    stopped: []const u8 = "",

    pub fn init(a: std.mem.Allocator, buck2: []const u8, scenario: []const u8, log_dir: []const u8, budget_s: u64) !Runner {
        var env = try std.process.getEnvMap(a);
        // The outer `buck2 test` may export its own BUCK* variables; an inner
        // client must not take them for its own.
        var drop = std.ArrayList([]const u8).empty;
        var it = env.iterator();
        while (it.next()) |e| if (std.mem.startsWith(u8, e.key_ptr.*, "BUCK")) try drop.append(a, try a.dupe(u8, e.key_ptr.*));
        for (drop.items) |k| env.remove(k);
        return .{
            .a = a,
            // Absolute: a command in a scratch tree runs from another directory.
            .buck2 = try std.fs.cwd().realpathAlloc(a, buck2),
            .root = try std.fs.cwd().realpathAlloc(a, "."),
            .isolation_dir = try std.fmt.allocPrint(a, "selftest_{s}", .{scenario}),
            .log_dir = log_dir,
            .env = env,
            .daemons = std.ArrayList(Daemon).empty,
            .limit = budget_s * std.time.ns_per_s,
        };
    }

    fn remember(self: *Runner, cwd: ?[]const u8) !void {
        for (self.daemons.items) |d| {
            if (d.cwd == null and cwd == null) return;
            if (d.cwd != null and cwd != null and std.mem.eql(u8, d.cwd.?, cwd.?)) return;
        }
        try self.daemons.append(self.a, .{ .cwd = cwd });
    }

    /// Runs `buck2 <words>` (see `argv`) and captures it, holding it to the
    /// budget: error.Stopped, with `stopped` saying why, when it went past.
    pub fn run(self: *Runner, words: []const []const u8, opts: Opts) !Result {
        const iso: ?[]const u8 = if (opts.cwd == null) self.isolation_dir else null;
        if (opts.track) try self.remember(opts.cwd);
        self.n += 1;
        const log = try std.fmt.allocPrint(self.a, "{s}/{d:0>3}_{s}.log", .{ self.log_dir, self.n, words[0] });
        const events: ?[]const u8 = if (watched(words[0])) try std.fmt.allocPrint(self.a, "{s}/{d:0>3}_{s}.events.json-lines", .{ self.log_dir, self.n, words[0] }) else null;
        const cmd = try argv(self.a, self.buck2, iso, words, opts, events);

        var child = std.process.Child.init(cmd, self.a);
        child.cwd = opts.cwd orelse self.root;
        child.env_map = &self.env;
        child.stdin_behavior = .Ignore;
        child.stdout_behavior = .Pipe;
        child.stderr_behavior = .Pipe;
        try writeHeader(cmd, child.cwd.?, log);
        try child.spawn();
        var w = budget.Watch.init(self.a, wallClock());
        defer w.deinit();
        var poller = std.Io.poll(self.a, Streams, .{ .stdout = child.stdout.?, .stderr = child.stderr.? });
        defer poller.deinit();
        var io = ChildIo{ .child = &child, .poller = &poller, .tail = .{ .path = events } };
        defer io.tail.close();

        const step = Step{ .n = self.n, .words = words, .log = log, .events = events orelse "" };
        const s = try supervise(self.a, &io, &w, step, if (opts.budgeted) Budget{ .limit = self.limit, .spent = self.spent } else null);
        if (opts.budgeted) self.spent += w.own(s.end);
        const res = Result{
            .exit = switch (s.term) {
                .Exited => |c| c,
                else => null,
            },
            .stdout = try poller.toOwnedSlice(.stdout),
            .stderr = try poller.toOwnedSlice(.stderr),
            .log = log,
        };
        try writeLog(cmd, child.cwd.?, res, s.stop);
        if (s.stop) |why| {
            self.stopped = why;
            return error.Stopped;
        }
        return res;
    }

    /// What the log says while the command runs.
    fn writeHeader(cmd: []const []const u8, cwd: []const u8, log: []const u8) !void {
        var f = try std.fs.cwd().createFile(log, .{});
        defer f.close();
        const w = f.deprecatedWriter();
        try w.print("cwd: {s}\nargv:", .{cwd});
        for (cmd) |c| try w.print(" {s}", .{c});
        try w.writeAll("\nexit: still running\n");
    }

    fn writeLog(cmd: []const []const u8, cwd: []const u8, r: Result, stop: ?[]const u8) !void {
        var f = try std.fs.cwd().createFile(r.log, .{});
        defer f.close();
        const w = f.deprecatedWriter();
        try w.print("cwd: {s}\nargv:", .{cwd});
        for (cmd) |c| try w.print(" {s}", .{c});
        if (stop) |why| {
            try w.print("\nexit: stopped by the runner: {s}\n", .{why});
        } else if (r.exit) |e| {
            try w.print("\nexit: {d}\n", .{e});
        } else {
            try w.writeAll("\nexit: signalled\n");
        }
        try w.print("---- stdout\n{s}\n---- stderr\n{s}\n", .{ r.stdout, r.stderr });
    }

    /// Reads what-ran of the last command in `cwd`: fails (error) when it
    /// lists no action, or an action that did not run on the farm. Returns
    /// the number of actions it listed.
    pub fn checkWhatRan(self: *Runner, cwd: ?[]const u8, why: *[]const u8) !usize {
        const r = try self.run(&.{ "log", "what-ran" }, .{ .configured = false, .cwd = cwd });
        if (!r.ok()) {
            why.* = try std.fmt.allocPrint(self.a, "cannot read what-ran (see {s})", .{r.log});
            return error.WhatRan;
        }
        const v = whatran.read(r.stdout);
        if (v.actions == 0) {
            why.* = try std.fmt.allocPrint(self.a, "what-ran lists no action: the build matched nothing (see {s})", .{r.log});
            return error.WhatRan;
        }
        if (v.first_local) |id| {
            why.* = try std.fmt.allocPrint(self.a, "{d} of {d} actions did not run on the farm, first {s} (see {s})", .{ v.locals, v.actions, id, r.log });
            return error.WhatRan;
        }
        return v.actions;
    }

    /// Stops every daemon this runner started.
    pub fn killAll(self: *Runner) void {
        for (self.daemons.items) |d| {
            _ = self.run(&.{"kill"}, .{ .configured = false, .cwd = d.cwd, .track = false, .budgeted = false }) catch {};
        }
        self.daemons.clearRetainingCapacity();
    }
};

/// One inner command, as the scenario's failure names it.
pub const Step = struct {
    n: usize,
    words: []const []const u8,
    log: []const u8,
    /// Its event log ("" when it has none).
    events: []const u8,
};

/// The scenario's budget and the own time its earlier commands spent.
pub const Budget = struct { limit: u64, spent: u64 };

pub const Supervised = struct {
    term: std.process.Child.Term,
    /// When the command ended or was stopped.
    end: u64,
    /// Why the runner stopped it, or null.
    stop: ?[]const u8,
};

/// Runs one command to its end through `io`, held to `held` (null: not
/// held, as the `kill`s that end a scenario). `io` is the command and its
/// clock (ChildIo for a real one):
///
///   poll() !bool    waits for the command's output, at most a second;
///                   false once its output has ended
///   tooLong() bool  whether it wrote more than MAX_OUTPUT
///   now() u64       the clock, nanoseconds since the epoch
///   read(w, why)    feeds `w` what its event log has gained
///   kill(), wait()  stop it, or wait for its end: its Term
///
/// While the command runs the budget is read at most once a second; it is
/// read again when the command ends. A command past it, or whose event log
/// cannot be read, is killed and `stop` says why, naming the command.
pub fn supervise(a: std.mem.Allocator, io: anytype, w: *budget.Watch, step: Step, held: ?Budget) !Supervised {
    var checked = w.start;
    while (try io.poll()) {
        if (io.tooLong()) {
            _ = try io.kill();
            return error.StreamTooLong;
        }
        const b = held orelse continue;
        // Output wakes the loop too: the budget is read once a second.
        const at = io.now();
        if (at < checked + std.time.ns_per_s) continue;
        checked = at;
        if (try check(a, io, w, step, b, at)) |why| return .{ .term = try io.kill(), .end = io.now(), .stop = why };
    }
    const term = try io.wait();
    const end = io.now();
    const stop = if (held) |b| try check(a, io, w, step, b, end) else null;
    return .{ .term = term, .end = end, .stop = stop };
}

/// Reads what the command's event log has gained and holds the scenario to
/// its budget at `at`: why it is past it (naming the command), or null.
fn check(a: std.mem.Allocator, io: anytype, w: *budget.Watch, step: Step, b: Budget, at: u64) !?[]const u8 {
    var why: []const u8 = "";
    io.read(w, &why) catch |e| switch (e) {
        error.EventLog => return try stopLine(a, .unreadable, step.n, step.words, step.log, try std.fmt.allocPrint(a, "{s} ({s})", .{ why, step.events })),
        else => |other| return other,
    };
    const o = budget.over(w, b.spent, b.limit, at) orelse return null;
    return try stopLine(a, .over, step.n, step.words, step.log, try budget.message(a, o, b.limit, at));
}

const Streams = enum { stdout, stderr };

/// A real command for `supervise`: its child, the poller of its stdout and
/// stderr, and its event log.
const ChildIo = struct {
    child: *std.process.Child,
    poller: *std.Io.Poller(Streams),
    tail: Tail,

    fn poll(self: *ChildIo) !bool {
        return self.poller.pollTimeout(std.time.ns_per_s);
    }

    fn tooLong(self: *ChildIo) bool {
        return self.poller.reader(.stdout).bufferedLen() > MAX_OUTPUT or self.poller.reader(.stderr).bufferedLen() > MAX_OUTPUT;
    }

    fn now(_: *ChildIo) u64 {
        return wallClock();
    }

    fn read(self: *ChildIo, w: *budget.Watch, why: *[]const u8) !void {
        return self.tail.read(w, why);
    }

    fn kill(self: *ChildIo) !std.process.Child.Term {
        return self.child.kill();
    }

    fn wait(self: *ChildIo) !std.process.Child.Term {
        return self.child.wait();
    }
};

pub const Stop = enum { over, unreadable };

/// The scenario's failure when the runner stops its command `n` (`buck2
/// <words>`, logged in `log`): over the budget, or its event log unreadable,
/// for the reason `why`.
pub fn stopLine(a: std.mem.Allocator, stop: Stop, n: usize, words: []const []const u8, log: []const u8, why: []const u8) ![]const u8 {
    const cmd = try std.mem.join(a, " ", words);
    return switch (stop) {
        .over => std.fmt.allocPrint(a, "over its budget: command {d} (`buck2 {s}`, see {s}) stopped: {s}", .{ n, cmd, log, why }),
        .unreadable => std.fmt.allocPrint(a, "command {d} (`buck2 {s}`, see {s}) stopped: its event log cannot be read, so its time cannot be held to the budget: {s}", .{ n, cmd, log, why }),
    };
}

/// The most a command may write to stdout or to stderr.
const MAX_OUTPUT = 1 << 28;

/// The client's clock: nanoseconds since the epoch, as buck2 stamps events.
fn wallClock() u64 {
    const t = std.time.nanoTimestamp();
    return if (t > 0) @intCast(t) else 0;
}

/// The command's event log, read from where the last read ended. buck2
/// creates it when the command starts, so a read before then reads nothing.
const Tail = struct {
    path: ?[]const u8,
    file: ?std.fs.File = null,

    fn read(self: *Tail, w: *budget.Watch, why: *[]const u8) !void {
        const path = self.path orelse return;
        if (self.file == null) {
            self.file = std.fs.cwd().openFile(path, .{}) catch |e| switch (e) {
                error.FileNotFound => return,
                else => return e,
            };
        }
        var buf: [1 << 16]u8 = undefined;
        while (true) {
            const n = try self.file.?.read(&buf);
            if (n == 0) return;
            try w.feed(buf[0..n], why);
        }
    }

    fn close(self: *Tail) void {
        if (self.file) |f| f.close();
    }
};
