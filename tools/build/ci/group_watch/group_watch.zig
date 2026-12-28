//! group_watch: stops a merge group's run of the pull request's check once the merge queue no longer
//! builds that group (.github/workflows/pr.yml, job `group_watch`; docs/ci.md, "A dropped group's
//! run stops").
//!
//!     group_watch --repo <owner/name> --run <run id> --ref <group ref> --head <sha>
//!                 --every <seconds> --minutes <bound>
//!
//! `--ref` is the group's ref, `refs/heads/gh-readonly-queue/<branch>/pr-<n>-<sha>`, which names the
//! queue's branch and the pull request; `--head` is the group's head commit. The queue builds a pull
//! request in one group at a time: when an entry ahead of it merges out of turn, fails or leaves the
//! queue, the queue drops the groups behind and makes new ones (new refs, new heads, new runs) for
//! as many as it builds at once, and the rest wait with no group. A dropped group's run is never
//! cancelled by GitHub and would build to its bound.
//!
//! Every `--every` seconds the tool asks GitHub, through `gh` (its token in `GH_TOKEN`), and reads
//! the JSON answers itself:
//!   1. the status of this run's job `check`. Once it has completed there is nothing to stop: exit 0.
//!   2. the pull request's entry in the queue: the head of the group the queue builds for it now.
//! This run exists because the queue made this group for the pull request (the `merge_group` event
//! of this head), and the queue keeps one entry per pull request. So once the entry names another
//! head, or none (the pull request waits with no group), or the pull request has no entry, the queue
//! has dropped this group. The tool takes that as gone when two reads in a row say so; then it
//! cancels this run (the job `check` with it) and exits 0. A read that names this group, or that has
//! no answer (gh failed, an answer that is not the JSON asked for, a GraphQL error, or a queue or
//! pull request the token cannot read, which GraphQL answers with null), never counts toward gone
//! and starts the two reads again. When the first reads all have no answer, the tool warns once that
//! this run would not be stopped.
//!
//! After `--minutes` the tool stops watching and exits 0 with a warning: the check's own bounds end it.
//! The bound is checked between reads; a gh that hangs is ended by the step's own timeout-minutes.
//!
//! Exit 0: the check ended, the run was cancelled, or the bound was reached. Exit 1: the cancel
//! failed, or `gh` cannot be started (the reason on stderr as a `::error::` line), or the tool itself
//! failed (out of memory, its log not writable). Exit 2: usage.
const std = @import("std");

/// The job of the run whose end ends the watch.
pub const JOB = "check";

/// The pull request's entry in the queue, and the queue itself: a token that cannot read the queue
/// or the pull request gets nulls, which read as no answer, never as no entry.
pub const QUERY = "query($owner:String!,$name:String!,$number:Int!,$branch:String!){repository(owner:$owner,name:$name){mergeQueue(branch:$branch){id} pullRequest(number:$number){mergeQueueEntry{headCommit{oid}}}}}";

/// What one `gh` command returned: its exit code (null when it did not exit) and its stdout.
pub const Run = struct { code: ?u8, stdout: []const u8 };

/// Runs `gh <args>`. The tool's own runs gh; the cases run a fake.
pub const Gh = struct {
    ctx: *anyopaque,
    runFn: *const fn (ctx: *anyopaque, args: []const []const u8) error{CannotRun}!Run,

    pub fn run(self: Gh, args: []const []const u8) error{CannotRun}!Run {
        return self.runFn(self.ctx, args);
    }
};

/// The time in milliseconds and a wait. The tool's own reads the clock and sleeps; the cases count.
pub const Clock = struct {
    ctx: *anyopaque,
    nowFn: *const fn (ctx: *anyopaque) i64,
    sleepFn: *const fn (ctx: *anyopaque, ms: u64) void,

    pub fn now(self: Clock) i64 {
        return self.nowFn(self.ctx);
    }
    pub fn sleep(self: Clock, ms: u64) void {
        self.sleepFn(self.ctx, ms);
    }
};

pub const Usage = error{ UnknownArgument, MissingValue, MissingArgument, RepeatedArgument, BadValue };

pub const Options = struct {
    owner: []const u8,
    name: []const u8,
    run: []const u8,
    branch: []const u8,
    number: []const u8,
    head: []const u8,
    every_s: u32,
    minutes: u32,
};

/// Whether `s` is a full commit id: 40 (SHA-1) or 64 (SHA-256) lowercase hex digits.
pub fn isCommitId(s: []const u8) bool {
    if (s.len != 40 and s.len != 64) return false;
    for (s) |c| if (!std.ascii.isDigit(c) and !(c >= 'a' and c <= 'f')) return false;
    return true;
}

fn isNumber(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

pub const GroupRef = struct { branch: []const u8, number: []const u8 };

/// The queue's branch and the pull request number of a merge group's ref,
/// `refs/heads/gh-readonly-queue/<branch>/pr-<n>-<sha>`; null for any other ref.
pub fn parseRef(ref: []const u8) ?GroupRef {
    const prefix = "refs/heads/gh-readonly-queue/";
    if (!std.mem.startsWith(u8, ref, prefix)) return null;
    const rest = ref[prefix.len..];
    const at = std.mem.lastIndexOf(u8, rest, "/pr-") orelse return null;
    const branch = rest[0..at];
    const tail = rest[at + "/pr-".len ..];
    const dash = std.mem.indexOfScalar(u8, tail, '-') orelse return null;
    if (branch.len == 0 or !isNumber(tail[0..dash]) or !isCommitId(tail[dash + 1 ..])) return null;
    return .{ .branch = branch, .number = tail[0..dash] };
}

/// The options of `args` (without the program name): each flag once, with a value of its kind.
pub fn parseArgs(args: []const []const u8) Usage!Options {
    const names = [_][]const u8{ "--repo", "--run", "--ref", "--head", "--every", "--minutes" };
    var values = [_]?[]const u8{null} ** names.len;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        const slot = for (names, 0..) |n, k| {
            if (std.mem.eql(u8, args[i], n)) break k;
        } else return error.UnknownArgument;
        if (i + 1 >= args.len) return error.MissingValue;
        if (values[slot] != null) return error.RepeatedArgument;
        values[slot] = args[i + 1];
    }
    for (values) |v| if (v == null) return error.MissingArgument;
    const repo = values[0].?;
    const slash = std.mem.indexOfScalar(u8, repo, '/') orelse return error.BadValue;
    const owner = repo[0..slash];
    const name = repo[slash + 1 ..];
    if (owner.len == 0 or name.len == 0 or std.mem.indexOfScalar(u8, name, '/') != null) return error.BadValue;
    if (!isNumber(values[1].?)) return error.BadValue;
    const group = parseRef(values[2].?) orelse return error.BadValue;
    if (!isCommitId(values[3].?)) return error.BadValue;
    const every = std.fmt.parseInt(u32, values[4].?, 10) catch return error.BadValue;
    const minutes = std.fmt.parseInt(u32, values[5].?, 10) catch return error.BadValue;
    return .{
        .owner = owner,
        .name = name,
        .run = values[1].?,
        .branch = group.branch,
        .number = group.number,
        .head = values[3].?,
        .every_s = every,
        .minutes = minutes,
    };
}

/// The job `check` as one read gives it.
pub const Job = enum { running, ended, unknown };

/// The member `key` of `v` when `v` is an object, else null.
fn field(v: std.json.Value, key: []const u8) ?std.json.Value {
    return switch (v) {
        .object => |o| o.get(key),
        else => null,
    };
}

/// The JSON of a gh call that exited 0, or null.
fn parsed(a: std.mem.Allocator, r: Run) ?std.json.Value {
    if (r.code == null or r.code.? != 0) return null;
    return std.json.parseFromSliceLeaky(std.json.Value, a, r.stdout, .{}) catch null;
}

/// The status of the job `check` from the run's jobs (`GET .../actions/runs/{id}/jobs`, the latest
/// attempt): exactly one job of that name, with a status GitHub gives; anything else is no answer.
pub fn readJob(a: std.mem.Allocator, r: Run) Job {
    const v = parsed(a, r) orelse return .unknown;
    const jobs = switch (field(v, "jobs") orelse return .unknown) {
        .array => |arr| arr.items,
        else => return .unknown,
    };
    var status: ?[]const u8 = null;
    for (jobs) |j| {
        const name = field(j, "name") orelse continue;
        if (name != .string or !std.mem.eql(u8, name.string, JOB)) continue;
        if (status != null) return .unknown;
        const s = field(j, "status") orelse return .unknown;
        if (s != .string) return .unknown;
        status = s.string;
    }
    const s = status orelse return .unknown;
    if (std.mem.eql(u8, s, "completed")) return .ended;
    const running = [_][]const u8{ "queued", "in_progress", "waiting", "requested", "pending" };
    for (running) |w| if (std.mem.eql(u8, s, w)) return .running;
    return .unknown;
}

/// The pull request's entry in the queue as one read gives it.
pub const Entry = enum {
    /// the queue builds this group for it
    ours,
    /// it is queued, and the queue builds another group for it, or none
    other,
    /// it is not in the queue
    none,
    /// no answer
    unknown,
};

/// The entry from the answer to QUERY: no answer unless it has no `errors`, and both the queue and
/// the pull request are objects.
pub fn readEntry(a: std.mem.Allocator, r: Run, head: []const u8) Entry {
    const v = parsed(a, r) orelse return .unknown;
    if (field(v, "errors")) |e| if (e != .null) return .unknown;
    const repo = field(field(v, "data") orelse return .unknown, "repository") orelse return .unknown;
    const queue = field(repo, "mergeQueue") orelse return .unknown;
    const pr = field(repo, "pullRequest") orelse return .unknown;
    if (queue != .object or pr != .object) return .unknown;
    const entry = field(pr, "mergeQueueEntry") orelse return .unknown;
    if (entry == .null) return .none;
    if (entry != .object) return .unknown;
    const commit = field(entry, "headCommit") orelse return .unknown;
    if (commit == .null) return .other;
    const oid = field(commit, "oid") orelse return .unknown;
    if (oid != .string or !isCommitId(oid.string)) return .unknown;
    return if (std.mem.eql(u8, oid.string, head)) .ours else .other;
}

/// How many reads in a row must say gone before the run is cancelled.
pub const GONE_READS = 2;

/// How many first reads with no answer make the tool warn that the queue cannot be read.
pub const UNREAD_WARN = 3;

/// What the reads so far have shown.
pub const Watch = struct {
    gone_reads: u32 = 0,
    reads: u32 = 0,
    answered: bool = false,

    /// Takes one read of the entry; true when the run is to be cancelled now.
    pub fn take(self: *Watch, e: Entry) bool {
        self.reads += 1;
        if (e != .unknown) self.answered = true;
        if (e == .ours or e == .unknown) {
            self.gone_reads = 0;
            return false;
        }
        self.gone_reads += 1;
        return self.gone_reads >= GONE_READS;
    }

    /// True on the one read after which every read so far has had no answer for UNREAD_WARN reads.
    pub fn unread(self: Watch) bool {
        return !self.answered and self.reads == UNREAD_WARN;
    }
};

pub const Outcome = enum { check_ended, cancelled, cancel_failed, bound };

fn describeEntry(e: Entry) []const u8 {
    return switch (e) {
        .ours => "the queue builds this group",
        .other => "the queue builds another group for the pull request, or none",
        .none => "the pull request is not in the queue",
        .unknown => "no answer from the queue",
    };
}

/// One line of the watch, written out at once: the log of a long watch is read while it runs.
fn say(log: *std.Io.Writer, comptime fmt: []const u8, args: anytype) !void {
    try log.print(fmt, args);
    try log.flush();
}

/// The whole watch (see the header). Writes a line to `log` each time the queue's answer changes, and
/// the line of the outcome.
pub fn watch(a: std.mem.Allocator, gh: Gh, clock: Clock, o: Options, log: *std.Io.Writer) !Outcome {
    const jobs = try std.fmt.allocPrint(a, "repos/{s}/{s}/actions/runs/{s}/jobs", .{ o.owner, o.name, o.run });
    const cancel = try std.fmt.allocPrint(a, "repos/{s}/{s}/actions/runs/{s}/cancel", .{ o.owner, o.name, o.run });
    const entry_args = [_][]const u8{
        "api",
        "graphql",
        "-f",
        try std.fmt.allocPrint(a, "query={s}", .{QUERY}),
        "-f",
        try std.fmt.allocPrint(a, "owner={s}", .{o.owner}),
        "-f",
        try std.fmt.allocPrint(a, "name={s}", .{o.name}),
        "-f",
        try std.fmt.allocPrint(a, "branch={s}", .{o.branch}),
        "-F",
        try std.fmt.allocPrint(a, "number={s}", .{o.number}),
    };
    const start = clock.now();
    const bound_ms = @as(i64, o.minutes) * std.time.ms_per_min;
    var w = Watch{};
    var last: ?Entry = null;
    while (true) {
        if (readJob(a, try gh.run(&.{ "api", jobs })) == .ended) {
            try say(log, "the job " ++ JOB ++ " has ended: nothing to stop\n", .{});
            return .check_ended;
        }
        const e = readEntry(a, try gh.run(&entry_args), o.head);
        if (last == null or last.? != e) try say(log, "{s}\n", .{describeEntry(e)});
        last = e;
        const cancel_now = w.take(e);
        if (w.unread()) try say(log, "::warning::the queue could not be read in {d} reads: this run would not be stopped if the queue dropped its group\n", .{UNREAD_WARN});
        if (cancel_now) {
            const r = try gh.run(&.{ "api", "--method", "POST", cancel });
            if (r.code == null or r.code.? != 0) {
                try say(log, "::error::the merge queue no longer builds this group, and the cancel of this run failed\n", .{});
                return .cancel_failed;
            }
            try say(log, "::notice::the merge queue no longer builds this group ({s}): this run is cancelled\n", .{describeEntry(e)});
            return .cancelled;
        }
        if (clock.now() - start >= bound_ms) {
            try say(log, "::warning::the job " ++ JOB ++ " had not ended after {d} minutes: stopped watching\n", .{o.minutes});
            return .bound;
        }
        clock.sleep(@as(u64, o.every_s) * std.time.ms_per_s);
    }
}

pub const USAGE = "usage: group_watch --repo <owner/name> --run <run id> --ref <refs/heads/gh-readonly-queue/<branch>/pr-<n>-<sha>> --head <sha> --every <seconds> --minutes <bound>\n";

const Real = struct {
    a: std.mem.Allocator,

    fn runFn(ctx: *anyopaque, args: []const []const u8) error{CannotRun}!Run {
        const self: *Real = @ptrCast(@alignCast(ctx));
        var argv = std.ArrayList([]const u8).empty;
        argv.append(self.a, "gh") catch return error.CannotRun;
        argv.appendSlice(self.a, args) catch return error.CannotRun;
        const r = std.process.Child.run(.{ .allocator = self.a, .argv = argv.items, .max_output_bytes = 1 << 20 }) catch return error.CannotRun;
        std.fs.File.stderr().writeAll(r.stderr) catch {};
        return .{ .code = switch (r.term) {
            .Exited => |c| c,
            else => null,
        }, .stdout = r.stdout };
    }

    fn nowFn(_: *anyopaque) i64 {
        return std.time.milliTimestamp();
    }

    fn sleepFn(_: *anyopaque, ms: u64) void {
        std.Thread.sleep(ms * std.time.ns_per_ms);
    }
};

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var buf: [1024]u8 = undefined;
    var err = std.fs.File.stderr().writer(&buf);
    const raw = try std.process.argsAlloc(a);
    const args = try a.alloc([]const u8, raw.len -| 1);
    for (args, 0..) |*o, i| o.* = raw[i + 1];
    const opts = parseArgs(args) catch {
        try err.interface.writeAll(USAGE);
        try err.interface.flush();
        return 2;
    };
    var real = Real{ .a = a };
    var line: [1024]u8 = undefined;
    var log = std.fs.File.stderr().writer(&line);
    const outcome = watch(
        a,
        .{ .ctx = &real, .runFn = Real.runFn },
        .{ .ctx = &real, .nowFn = Real.nowFn, .sleepFn = Real.sleepFn },
        opts,
        &log.interface,
    ) catch |e| switch (e) {
        error.CannotRun => {
            try log.interface.flush();
            try err.interface.writeAll("::error::gh cannot be started\n");
            try err.interface.flush();
            return 1;
        },
        else => return e,
    };
    try log.interface.flush();
    return if (outcome == .cancel_failed) 1 else 0;
}
