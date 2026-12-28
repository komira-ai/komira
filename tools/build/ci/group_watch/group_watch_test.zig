//! The cases of group_watch (group_watch.zig), //tools/build/ci:group_watch_unit: the tool is built
//! only when they pass. The watch runs against a fake gh that answers each command with the JSON the
//! case gives (the shapes GitHub answers with) and records what it was asked, and a fake clock that
//! moves only when the watch sleeps. Nothing runs a real gh, reads a real clock or sleeps.
//! What the cases catch:
//!  - a group the queue builds is never cancelled, however long it builds, and a run whose job check
//!    has ended is left alone;
//!  - a group the queue dropped (its pull request's entry now names another group, or none, or the
//!    pull request left the queue) is cancelled after two reads in a row say so, not after one, and
//!    also when the first read already says so (a watch that starts after the drop);
//!  - no answer from GitHub (gh failed or was killed, an answer that is not the JSON asked for, a
//!    GraphQL error, a queue or pull request the token cannot read) never counts as gone, and breaks a
//!    run of gone reads; first reads that all have no answer warn once;
//!  - a failed cancel, a gh that cannot be started, and the watch's own bound each end the watch with
//!    their outcome and line;
//!  - the commands asked: the jobs of this run, the entry of this pull request in this queue, and the
//!    cancel of this run, in that order;
//!  - the ref and the flags: only a merge group's ref, each flag once with a value of its kind.
const std = @import("std");
const g = @import("group_watch.zig");
const t = std.testing;

const HEAD = "e9261a08ba90ae1200544c1a26350fb07d07c45f";
const OTHER = "d919df8288176320efd5438ffdb3e736799805c8";
const REF = "refs/heads/gh-readonly-queue/main/pr-2640-4e189e5bd3caa0534392e1d24d187072f359194a";

const JOBS = "api repos/komira-ai/komira/actions/runs/101/jobs";
const ENTRY = "api graphql -f query=" ++ g.QUERY ++ " -f owner=komira-ai -f name=komira -f branch=main -F number=2640";
const CANCEL = "api --method POST repos/komira-ai/komira/actions/runs/101/cancel";

/// The run's jobs as GitHub lists them, with the job check in `status`.
fn jobsJson(comptime status: []const u8) []const u8 {
    return comptime "{\"total_count\":2,\"jobs\":[{\"id\":1,\"name\":\"check\",\"status\":\"" ++ status ++ "\",\"conclusion\":null}," ++
        "{\"id\":2,\"name\":\"group_watch\",\"status\":\"in_progress\",\"conclusion\":null}]}";
}

/// The answer to the query, with `entry` as the value of mergeQueueEntry.
fn entryJson(comptime value: []const u8) []const u8 {
    return comptime "{\"data\":{\"repository\":{\"mergeQueue\":{\"id\":\"MQ_1\"},\"pullRequest\":{\"mergeQueueEntry\":" ++ value ++ "}}}}";
}
const OURS = entryJson("{\"headCommit\":{\"oid\":\"" ++ HEAD ++ "\"}}");
const ANOTHER = entryJson("{\"headCommit\":{\"oid\":\"" ++ OTHER ++ "\"}}");
const NO_HEAD = entryJson("{\"headCommit\":null}");
const NOT_QUEUED = entryJson("null");

/// One answer of the fake gh: the command it expects (the arguments joined by one space), and what it
/// returns. `cannot_run` stands for a gh that could not be started.
const Answer = struct { args: []const u8, code: ?u8 = 0, stdout: []const u8 = "", cannot_run: bool = false };

fn running() Answer {
    return .{ .args = JOBS, .stdout = jobsJson("in_progress") };
}
fn ended() Answer {
    return .{ .args = JOBS, .stdout = jobsJson("completed") };
}
fn entry(stdout: []const u8) Answer {
    return .{ .args = ENTRY, .stdout = stdout };
}

const Fake = struct {
    a: std.mem.Allocator,
    answers: []const Answer,
    asked: std.ArrayList([]const u8) = .empty,
    now_ms: i64 = 1_000_000,
    slept_ms: std.ArrayList(u64) = .empty,

    fn runFn(ctx: *anyopaque, args: []const []const u8) error{CannotRun}!g.Run {
        const self: *Fake = @ptrCast(@alignCast(ctx));
        const joined = std.mem.join(self.a, " ", args) catch return error.CannotRun;
        const n = self.asked.items.len;
        self.asked.append(self.a, joined) catch return error.CannotRun;
        // a command the case did not script: an exit no case scripts, and the commands differ below
        if (n >= self.answers.len or !std.mem.eql(u8, self.answers[n].args, joined)) return .{ .code = 99, .stdout = "" };
        const ans = self.answers[n];
        if (ans.cannot_run) return error.CannotRun;
        return .{ .code = ans.code, .stdout = ans.stdout };
    }
    fn nowFn(ctx: *anyopaque) i64 {
        const self: *Fake = @ptrCast(@alignCast(ctx));
        return self.now_ms;
    }
    fn sleepFn(ctx: *anyopaque, ms: u64) void {
        const self: *Fake = @ptrCast(@alignCast(ctx));
        self.slept_ms.append(self.a, ms) catch @panic("out of memory");
        self.now_ms += @intCast(ms);
    }

    fn gh(self: *Fake) g.Gh {
        return .{ .ctx = self, .runFn = runFn };
    }
    fn clock(self: *Fake) g.Clock {
        return .{ .ctx = self, .nowFn = nowFn, .sleepFn = sleepFn };
    }

    /// The fake was asked exactly the scripted commands, in order.
    fn expectAskedAll(self: *Fake) !void {
        if (self.asked.items.len != self.answers.len) {
            std.debug.print("gh was asked {d} commands, wanted {d}\n", .{ self.asked.items.len, self.answers.len });
            for (self.asked.items) |q| std.debug.print("  asked: {s}\n", .{q});
            return error.WrongCommands;
        }
        for (self.answers, self.asked.items) |want, got| try t.expectEqualStrings(want.args, got);
    }
};

fn options(minutes: u32) g.Options {
    return .{ .owner = "komira-ai", .name = "komira", .run = "101", .branch = "main", .number = "2640", .head = HEAD, .every_s = 120, .minutes = minutes };
}

const Result = struct { outcome: anyerror!g.Outcome, log: []const u8 };

fn runWatch(ar: std.mem.Allocator, fake: *Fake, minutes: u32) !Result {
    var log = std.Io.Writer.Allocating.init(ar);
    const outcome = g.watch(ar, fake.gh(), fake.clock(), options(minutes), &log.writer);
    return .{ .outcome = outcome, .log = log.written() };
}

const L_OURS = "the queue builds this group\n";
const L_OTHER = "the queue builds another group for the pull request, or none\n";
const L_NONE = "the pull request is not in the queue\n";
const L_UNKNOWN = "no answer from the queue\n";
const L_ENDED = "the job check has ended: nothing to stop\n";
const L_UNREAD = "::warning::the queue could not be read in 3 reads: this run would not be stopped if the queue dropped its group\n";
const L_CANCELLED_OTHER = "::notice::the merge queue no longer builds this group (the queue builds another group for the pull request, or none): this run is cancelled\n";
const L_CANCELLED_NONE = "::notice::the merge queue no longer builds this group (the pull request is not in the queue): this run is cancelled\n";

test "a group the queue builds is never cancelled: the watch ends when the job check ends" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    var fake = Fake{ .a = ar, .answers = &.{
        running(),                                           entry(OURS),
        running(),                                           entry(OURS),
        .{ .args = JOBS, .stdout = jobsJson("queued") },     entry(OURS),
        ended(),
    } };
    const r = try runWatch(ar, &fake, 330);
    try t.expectEqual(g.Outcome.check_ended, try r.outcome);
    try fake.expectAskedAll();
    try t.expectEqualStrings(L_OURS ++ L_ENDED, r.log);
    // a round every --every seconds
    try t.expectEqualSlices(u64, &.{ 120_000, 120_000, 120_000 }, fake.slept_ms.items);
}

test "a run whose job check has already ended asks nothing of the queue" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    var fake = Fake{ .a = ar, .answers = &.{ended()} };
    const r = try runWatch(ar, &fake, 330);
    try t.expectEqual(g.Outcome.check_ended, try r.outcome);
    try fake.expectAskedAll();
    try t.expectEqualStrings(L_ENDED, r.log);
}

test "a group whose pull request the queue rebuilt in another group is cancelled after two reads" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    var fake = Fake{ .a = ar, .answers = &.{
        running(),                           entry(OURS),
        running(),                           entry(ANOTHER),
        running(),                           entry(ANOTHER),
        .{ .args = CANCEL, .stdout = "" },
    } };
    const r = try runWatch(ar, &fake, 330);
    try t.expectEqual(g.Outcome.cancelled, try r.outcome);
    try fake.expectAskedAll();
    try t.expectEqualStrings(L_OURS ++ L_OTHER ++ L_CANCELLED_OTHER, r.log);
}

test "a group whose pull request waits in the queue with no group is cancelled after two reads" {
    // the queue builds five groups at once: a pull request behind those waits with no head of its own
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    var fake = Fake{ .a = ar, .answers = &.{
        running(),             entry(OURS),
        running(),             entry(NO_HEAD),
        running(),             entry(NO_HEAD),
        .{ .args = CANCEL },
    } };
    const r = try runWatch(ar, &fake, 330);
    try t.expectEqual(g.Outcome.cancelled, try r.outcome);
    try fake.expectAskedAll();
}

test "a group whose pull request left the queue is cancelled after two reads" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    var fake = Fake{ .a = ar, .answers = &.{
        running(),             entry(OURS),
        running(),             entry(NOT_QUEUED),
        running(),             entry(NOT_QUEUED),
        .{ .args = CANCEL },
    } };
    const r = try runWatch(ar, &fake, 330);
    try t.expectEqual(g.Outcome.cancelled, try r.outcome);
    try fake.expectAskedAll();
    try t.expectEqualStrings(L_OURS ++ L_NONE ++ L_CANCELLED_NONE, r.log);
}

test "a watch that starts after the group was dropped cancels the run after its first two reads" {
    // the job's checkout, farm connection and build of the tool take minutes; the queue may drop the
    // group before the first read
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const dropped = [_][]const u8{ ANOTHER, NO_HEAD, NOT_QUEUED };
    for (dropped) |answer| {
        var fake = Fake{ .a = ar, .answers = &.{ running(), entry(answer), running(), entry(answer), .{ .args = CANCEL } } };
        const r = try runWatch(ar, &fake, 330);
        try t.expectEqual(g.Outcome.cancelled, try r.outcome);
        try fake.expectAskedAll();
        try t.expectEqual(@as(usize, 1), fake.slept_ms.items.len);
    }
    // another group then none: two gone reads of different kinds still make two in a row
    var mixed = Fake{ .a = ar, .answers = &.{ running(), entry(ANOTHER), running(), entry(NOT_QUEUED), .{ .args = CANCEL } } };
    try t.expectEqual(g.Outcome.cancelled, try (try runWatch(ar, &mixed, 330)).outcome);
    try mixed.expectAskedAll();
}

test "one gone read is not enough: a read of this group between two gone reads keeps the run" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    var fake = Fake{ .a = ar, .answers = &.{
        running(), entry(ANOTHER),
        running(), entry(OURS),
        running(), entry(NOT_QUEUED),
        running(), entry(OURS),
        running(), entry(NO_HEAD),
        running(), entry(OURS),
        ended(),
    } };
    const r = try runWatch(ar, &fake, 330);
    try t.expectEqual(g.Outcome.check_ended, try r.outcome);
    try fake.expectAskedAll();
}

test "no answer is never gone, and breaks a run of gone reads" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const no_answer = [_]Answer{
        .{ .args = ENTRY, .code = 1, .stdout = NOT_QUEUED }, // gh failed
        .{ .args = ENTRY, .code = null, .stdout = NOT_QUEUED }, // gh killed before it exited
        entry("not json"),
        entry("{\"data\":null,\"errors\":[{\"message\":\"Resource not accessible by integration\"}]}"),
        entry("{\"data\":{\"repository\":{\"mergeQueue\":{\"id\":\"MQ_1\"},\"pullRequest\":{\"mergeQueueEntry\":null}}},\"errors\":[{\"message\":\"partial\"}]}"),
        // the queue, the pull request or the repository unreadable: nulls, never no entry
        entry("{\"data\":{\"repository\":{\"mergeQueue\":null,\"pullRequest\":{\"mergeQueueEntry\":null}}}}"),
        entry("{\"data\":{\"repository\":{\"mergeQueue\":{\"id\":\"MQ_1\"},\"pullRequest\":null}}}"),
        entry("{\"data\":{\"repository\":null}}"),
        // other shapes
        entry("{\"data\":{\"repository\":{\"mergeQueue\":{\"id\":\"MQ_1\"},\"pullRequest\":{}}}}"),
        entry(entryJson("{}")),
        entry(entryJson("[]")),
        entry(entryJson("{\"headCommit\":{}}")),
        entry(entryJson("{\"headCommit\":{\"oid\":7}}")),
        entry(entryJson("{\"headCommit\":{\"oid\":\"" ++ HEAD[0..12] ++ "\"}}")),
        entry(entryJson("{\"headCommit\":{\"oid\":\"E9261A08BA90AE1200544C1A26350FB07D07C45F\"}}")),
    };
    for (no_answer) |unknown| {
        // ours, gone, no answer, gone, the check ends: never two gone reads in a row
        var fake = Fake{ .a = ar, .answers = &.{
            running(), entry(OURS),
            running(), entry(NOT_QUEUED),
            running(), unknown,
            running(), entry(NOT_QUEUED),
            ended(),
        } };
        const r = try runWatch(ar, &fake, 330);
        try t.expectEqual(g.Outcome.check_ended, try r.outcome);
        try fake.expectAskedAll();
        try t.expectEqualStrings(L_OURS ++ L_NONE ++ L_UNKNOWN ++ L_NONE ++ L_ENDED, r.log);
    }
}

test "an unreadable job status does not end the watch, and the entry is still read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    var fake = Fake{ .a = ar, .answers = &.{
        .{ .args = JOBS, .code = 1 },                                        entry(OURS),
        .{ .args = JOBS, .stdout = "{\"jobs\":[]}" },                        entry(ANOTHER),
        .{ .args = JOBS, .stdout = jobsJson("done") },                       entry(ANOTHER),
        .{ .args = CANCEL },
    } };
    const r = try runWatch(ar, &fake, 330);
    try t.expectEqual(g.Outcome.cancelled, try r.outcome);
    try fake.expectAskedAll();
}

test "first reads that all have no answer warn once that the run would not be stopped" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const denied = entry("{\"data\":{\"repository\":{\"mergeQueue\":null,\"pullRequest\":null}}}");
    var fake = Fake{ .a = ar, .answers = &.{
        running(), denied,
        running(), denied,
        running(), denied,
        running(), denied,
        ended(),
    } };
    const r = try runWatch(ar, &fake, 330);
    try t.expectEqual(g.Outcome.check_ended, try r.outcome);
    try fake.expectAskedAll();
    try t.expectEqualStrings(L_UNKNOWN ++ L_UNREAD ++ L_ENDED, r.log);
    // one answer among the first reads: no warning
    var later = Fake{ .a = ar, .answers = &.{
        running(), entry(OURS),
        running(), denied,
        running(), denied,
        running(), denied,
        ended(),
    } };
    const r2 = try runWatch(ar, &later, 330);
    try t.expectEqualStrings(L_OURS ++ L_UNKNOWN ++ L_ENDED, r2.log);
}

test "a failed cancel ends the watch with its error line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const fails = [_]Answer{ .{ .args = CANCEL, .code = 1 }, .{ .args = CANCEL, .code = null } };
    for (fails) |f| {
        var fake = Fake{ .a = ar, .answers = &.{ running(), entry(NOT_QUEUED), running(), entry(NOT_QUEUED), f } };
        const r = try runWatch(ar, &fake, 330);
        try t.expectEqual(g.Outcome.cancel_failed, try r.outcome);
        try fake.expectAskedAll();
        try t.expectEqualStrings(L_NONE ++ "::error::the merge queue no longer builds this group, and the cancel of this run failed\n", r.log);
    }
}

test "a gh that cannot be started ends the watch with its error" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const cases = [_][]const Answer{
        &.{.{ .args = JOBS, .cannot_run = true }},
        &.{ running(), .{ .args = ENTRY, .cannot_run = true } },
        &.{ running(), entry(NOT_QUEUED), running(), entry(NOT_QUEUED), .{ .args = CANCEL, .cannot_run = true } },
    };
    for (cases) |answers| {
        var fake = Fake{ .a = ar, .answers = answers };
        const r = try runWatch(ar, &fake, 330);
        try t.expectError(error.CannotRun, r.outcome);
        try fake.expectAskedAll();
    }
}

test "the watch stops at its bound, after the read that reaches it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    // a bound of 0: one round
    var once = Fake{ .a = ar, .answers = &.{ running(), entry(OURS) } };
    const r0 = try runWatch(ar, &once, 0);
    try t.expectEqual(g.Outcome.bound, try r0.outcome);
    try once.expectAskedAll();
    try t.expectEqual(@as(usize, 0), once.slept_ms.items.len);
    try t.expectEqualStrings(L_OURS ++ "::warning::the job check had not ended after 0 minutes: stopped watching\n", r0.log);
    // a bound of 4 minutes, a round every 2: the rounds at 0, 2 and 4 minutes
    var three = Fake{ .a = ar, .answers = &.{
        running(), entry(OURS),
        running(), entry(OURS),
        running(), entry(OURS),
    } };
    const r4 = try runWatch(ar, &three, 4);
    try t.expectEqual(g.Outcome.bound, try r4.outcome);
    try three.expectAskedAll();
    try t.expectEqualSlices(u64, &.{ 120_000, 120_000 }, three.slept_ms.items);
}

test "the job's status is read from the run's jobs" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    try t.expectEqual(g.Job.ended, g.readJob(ar, .{ .code = 0, .stdout = jobsJson("completed") }));
    inline for (.{ "queued", "in_progress", "waiting", "requested", "pending" }) |s|
        try t.expectEqual(g.Job.running, g.readJob(ar, .{ .code = 0, .stdout = jobsJson(s) }));
    const unknown = [_][]const u8{
        jobsJson("done"), // a status GitHub does not give
        "{\"jobs\":[]}", // no job check
        "{\"jobs\":[{\"name\":\"check\",\"status\":\"completed\"},{\"name\":\"check\",\"status\":\"completed\"}]}", // two
        "{\"jobs\":[{\"name\":\"check\"}]}", // no status
        "{\"jobs\":[{\"name\":\"check\",\"status\":null}]}",
        "{\"jobs\":{}}",
        "{}",
        "[]",
        "not json",
    };
    for (unknown) |s| try t.expectEqual(g.Job.unknown, g.readJob(ar, .{ .code = 0, .stdout = s }));
    // only the job named check counts: another job's status, or a job with no name, is passed over
    try t.expectEqual(g.Job.running, g.readJob(ar, .{ .code = 0, .stdout = "{\"jobs\":[{\"status\":\"completed\"},{\"name\":7},{\"name\":\"group_watch\",\"status\":\"completed\"},{\"name\":\"check\",\"status\":\"queued\"}]}" }));
    try t.expectEqual(g.Job.unknown, g.readJob(ar, .{ .code = 1, .stdout = jobsJson("completed") }));
    try t.expectEqual(g.Job.unknown, g.readJob(ar, .{ .code = null, .stdout = jobsJson("completed") }));
}

test "the entry is read from the query's answer" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    try t.expectEqual(g.Entry.ours, g.readEntry(ar, .{ .code = 0, .stdout = OURS }, HEAD));
    try t.expectEqual(g.Entry.other, g.readEntry(ar, .{ .code = 0, .stdout = ANOTHER }, HEAD));
    try t.expectEqual(g.Entry.other, g.readEntry(ar, .{ .code = 0, .stdout = NO_HEAD }, HEAD));
    try t.expectEqual(g.Entry.none, g.readEntry(ar, .{ .code = 0, .stdout = NOT_QUEUED }, HEAD));
    // an errors member that is null is no error
    try t.expectEqual(g.Entry.none, g.readEntry(ar, .{ .code = 0, .stdout = "{\"errors\":null,\"data\":{\"repository\":{\"mergeQueue\":{\"id\":\"MQ_1\"},\"pullRequest\":{\"mergeQueueEntry\":null}}}}" }, HEAD));
    try t.expectEqual(g.Entry.unknown, g.readEntry(ar, .{ .code = 1, .stdout = OURS }, HEAD));
    try t.expectEqual(g.Entry.unknown, g.readEntry(ar, .{ .code = 0, .stdout = "{}" }, HEAD));
    try t.expectEqual(g.Entry.unknown, g.readEntry(ar, .{ .code = 0, .stdout = "{\"data\":{}}" }, HEAD));
    try t.expectEqual(g.Entry.unknown, g.readEntry(ar, .{ .code = 0, .stdout = "{\"data\":{\"repository\":{\"pullRequest\":{\"mergeQueueEntry\":null}}}}" }, HEAD));
    try t.expectEqual(g.Entry.unknown, g.readEntry(ar, .{ .code = 0, .stdout = "{\"data\":{\"repository\":{\"mergeQueue\":{\"id\":\"MQ_1\"}}}}" }, HEAD));
}

test "only a merge group's ref names a queue branch and a pull request" {
    const r = g.parseRef(REF).?;
    try t.expectEqualStrings("main", r.branch);
    try t.expectEqualStrings("2640", r.number);
    // a queue of a branch whose name has a slash
    const s = g.parseRef("refs/heads/gh-readonly-queue/release/1.x/pr-7-" ++ HEAD).?;
    try t.expectEqualStrings("release/1.x", s.branch);
    try t.expectEqualStrings("7", s.number);
    const refused = [_][]const u8{
        "",
        "refs/heads/main",
        "refs/pull/2640/merge",
        "refs/heads/gh-readonly-queue/main/pr-2640", // no sha
        "refs/heads/gh-readonly-queue/main/pr--" ++ HEAD, // no number
        "refs/heads/gh-readonly-queue/main/pr-26x0-" ++ HEAD,
        "refs/heads/gh-readonly-queue/main/pr-2640-4e189e5", // a short sha
        "refs/heads/gh-readonly-queue/pr-2640-" ++ HEAD, // no branch
        "refs/heads/gh-readonly-queue//pr-2640-" ++ HEAD,
        "gh-readonly-queue/main/pr-2640-" ++ HEAD, // not a full ref
    };
    for (refused) |ref| try t.expect(g.parseRef(ref) == null);
}

test "each flag is given once, with a value of its kind" {
    const good = [_][]const u8{ "--repo", "komira-ai/komira", "--run", "101", "--ref", REF, "--head", HEAD, "--every", "120", "--minutes", "320" };
    const o = try g.parseArgs(&good);
    try t.expectEqualStrings("komira-ai", o.owner);
    try t.expectEqualStrings("komira", o.name);
    try t.expectEqualStrings("101", o.run);
    try t.expectEqualStrings("main", o.branch);
    try t.expectEqualStrings("2640", o.number);
    try t.expectEqualStrings(HEAD, o.head);
    try t.expectEqual(@as(u32, 120), o.every_s);
    try t.expectEqual(@as(u32, 320), o.minutes);

    try t.expectError(error.MissingArgument, g.parseArgs(&.{}));
    try t.expectError(error.MissingArgument, g.parseArgs(good[0..10]));
    try t.expectError(error.MissingValue, g.parseArgs(good[0..11]));
    try t.expectError(error.UnknownArgument, g.parseArgs(&.{ "--sha", HEAD }));
    try t.expectError(error.RepeatedArgument, g.parseArgs(&(good ++ [_][]const u8{ "--run", "102" })));

    const Bad = struct { at: usize, value: []const u8 };
    const bad = [_]Bad{
        .{ .at = 1, .value = "komira" }, // no owner
        .{ .at = 1, .value = "/komira" },
        .{ .at = 1, .value = "komira-ai/" },
        .{ .at = 1, .value = "komira-ai/komira/x" },
        .{ .at = 3, .value = "" },
        .{ .at = 3, .value = "10a" },
        .{ .at = 5, .value = "refs/heads/main" },
        .{ .at = 7, .value = HEAD[0..12] },
        .{ .at = 9, .value = "-1" },
        .{ .at = 9, .value = "2m" },
        .{ .at = 11, .value = "" },
    };
    for (bad) |b| {
        var args = good;
        args[b.at] = b.value;
        try t.expectError(error.BadValue, g.parseArgs(&args));
    }
}

test "the reads of a watch: gone twice in a row, this group and no answer start again" {
    var w = g.Watch{};
    try t.expect(!w.take(.other));
    try t.expect(!w.take(.ours));
    try t.expect(!w.take(.none));
    try t.expect(!w.take(.unknown));
    try t.expect(!w.take(.other));
    try t.expect(w.take(.none));
}
