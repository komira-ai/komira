//! The helper library's unit tests of the budget (budget.zig) and of how
//! the runner holds a command to it (runner.zig, `supervise`), over lines of
//! the event log `--event-log` of buck2 2026-11-15 writes. Imported by
//! lib_test.zig, so they run in `:lib`.
const std = @import("std");
const lib = @import("lib.zig");
const t = std.testing;

// ---- The budget (budget.zig), over event-log lines of buck2 2026-11-15 ----
// The spans' data are the lines `--event-log` wrote for an action of
// komira//src/objectstore and a test of komira//src/sql_shell, cut to the
// fields the watch reads; their times are the cases'.

/// The time `ms` milliseconds after the command started, in nanoseconds.
fn at(ms: u64) u64 {
    return (START_S * 1000 + ms) * std.time.ns_per_ms;
}

const START_S: u64 = 1798504181;
const BUDGET = 540 * std.time.ns_per_s;
const MIN = 60 * 1000;

const ACTION =
    \\{"ActionExecution":{"key":{"id":"0100000000000000","key":"_1","owner":{"TargetLabel":{"label":{"package":"komira//src/objectstore","name":"objectstore"},"configuration":{"full_name":"komira//tools/build/platforms:linux-x86_64#03cc1a891c89e4be"},"execution_configuration":null}}},"kind":"Run","name":{"category":"mojo_precompile","identifier":""}}}
;
const ACTION_END =
    \\{"ActionExecution":{"key":{"id":"0100000000000000","key":"_1","owner":{"TargetLabel":{"label":{"package":"komira//src/objectstore","name":"objectstore"},"configuration":{"full_name":"komira//tools/build/platforms:linux-x86_64#03cc1a891c89e4be"},"execution_configuration":null}}},"kind":"Run","name":{"category":"mojo_precompile","identifier":""},"failed":false,"execution_kind":2,"commands":[]}}
;
const TEST_RUN =
    \\{"TestRun":{"suite":{"suite_name":"test_sql_join_right","test_names":[],"target_label":{"label":{"package":"komira//src/sql_shell","name":"test_sql_join_right"},"configuration":{"full_name":"komira//tools/build/platforms:linux-x86_64#03cc1a891c89e4be"},"execution_configuration":null}}}}
;
const QUEUE =
    \\{"ExecutorStage":{"stage":{"Re":{"stage":{"Queue":{"action_digest":"70e50ce17193eb3f01a8fc25e7a2c2c8afc4dc90a209ec06d8c56a4d038f61c9:141","use_case":"buck2-default"}}}}}}
;
const OVER_QUOTA =
    \\{"ExecutorStage":{"stage":{"Re":{"stage":{"QueueOverQuota":{"queue_info":{"action_digest":"70e50ce17193eb3f01a8fc25e7a2c2c8afc4dc90a209ec06d8c56a4d038f61c9:141","use_case":"buck2-default"},"exceeded_quotas":["q"]}}}}}}
;
const EXECUTE =
    \\{"ExecutorStage":{"stage":{"Re":{"stage":{"Execute":{"action_digest":"70e50ce17193eb3f01a8fc25e7a2c2c8afc4dc90a209ec06d8c56a4d038f61c9:141","platform":{"properties":[{"name":"OSFamily","value":"Linux"}]},"use_case":"buck2-default","persistent_worker":false}}}}}}
;
const CACHE_QUERY =
    \\{"ExecutorStage":{"stage":{"CacheQuery":{"action_digest":"70e50ce17193eb3f01a8fc25e7a2c2c8afc4dc90a209ec06d8c56a4d038f61c9:141","cache_type":0}}}}
;
const STAGE_END =
    \\{"ExecutorStage":{"cache_query_error":null,"cache_query":null,"cache_hit":null}}
;
const OBJECTSTORE = "komira//src/objectstore:objectstore (mojo_precompile)";
const SQL_TEST = "test komira//src/sql_shell:test_sql_join_right";

/// One line of the event log: a span's start or end at `ms`.
fn ev(a: std.mem.Allocator, ms: u64, comptime kind: []const u8, span: u64, parent: u64, data: []const u8) ![]const u8 {
    const t_ns = at(ms);
    return std.fmt.allocPrint(a, "{{\"Event\":{{\"timestamp\":[{d},{d}],\"trace_id\":\"00000000-0000-0000-0000-000000000000\",\"span_id\":{d},\"parent_id\":{d},\"data\":{{\"" ++ kind ++ "\":{{\"data\":{s}}}}}}}}}\n", .{ t_ns / std.time.ns_per_s, t_ns % std.time.ns_per_s, span, parent, data });
}

fn feedAll(w: *lib.budget.Watch, a: std.mem.Allocator, lines: []const []const u8) !void {
    var why: []const u8 = "";
    try w.feed(try std.mem.concat(a, u8, lines), &why);
    try t.expectEqualStrings("", why);
}

test "the budget: actions and a test queued in the farm longer than the budget, then run quickly, are within it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w = lib.budget.Watch.init(a, at(0));
    // The action is queued 30 minutes (the farm full), then executes in 9 s;
    // the test, started while it waits, is queued 40 minutes and runs in 2 s.
    try feedAll(&w, a, &.{
        "{\"command_line_args\":[\"buck2\",\"test\"]}\n",
        try ev(a, 100, "SpanStart", 10, 0, ACTION),
        try ev(a, 150, "SpanStart", 11, 10, CACHE_QUERY),
        try ev(a, 160, "SpanEnd", 11, 10, STAGE_END),
        try ev(a, 200, "SpanStart", 12, 10, QUEUE),
        try ev(a, 500, "SpanStart", 20, 0, TEST_RUN),
        try ev(a, 600, "SpanStart", 21, 20, QUEUE),
        try ev(a, 30 * MIN + 200, "SpanEnd", 12, 10, STAGE_END),
        try ev(a, 30 * MIN + 200, "SpanStart", 13, 10, EXECUTE),
        try ev(a, 30 * MIN + 9200, "SpanEnd", 13, 10, STAGE_END),
        try ev(a, 30 * MIN + 9300, "SpanEnd", 10, 0, ACTION_END),
        try ev(a, 40 * MIN + 600, "SpanEnd", 21, 20, STAGE_END),
        try ev(a, 40 * MIN + 2600, "SpanEnd", 20, 0, TEST_RUN),
    });
    const now = at(40 * MIN + 3000);
    // Counted: the 0.2 s before the action was queued, the 0.1 s before the
    // test was, the 9.1 s the action ran while the test waited, and the 2.4 s
    // after the test left the queue.
    try t.expectEqual(@as(u64, 11_800) * std.time.ns_per_ms, w.own(now));
    try t.expectEqual(@as(u64, 40 * MIN + 3000 - 11_800) * std.time.ns_per_ms, w.waitedAt(now));
    try t.expect(lib.budget.over(&w, 0, BUDGET, now) == null);
    // So is a command that comes after 520 s of the scenario's own time.
    try t.expect(lib.budget.over(&w, 520 * std.time.ns_per_s, BUDGET, now) == null);
    const units = w.units.values();
    try t.expectEqual(@as(usize, 2), units.len);
    try t.expectEqualStrings(OBJECTSTORE, units[0].name);
    try t.expectEqual(@as(u64, 9200) * std.time.ns_per_ms, units[0].own(now));
    try t.expectEqualStrings(SQL_TEST, units[1].name);
    try t.expectEqual(@as(u64, 2100) * std.time.ns_per_ms, units[1].own(now));
}

test "the budget: an action that executes past the budget is over it, named, in flight or ended" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w = lib.budget.Watch.init(a, at(0));
    // Queued 20 minutes, then executing: at 540 s of execution it is within
    // the budget, a second later past it.
    try feedAll(&w, a, &.{
        try ev(a, 0, "SpanStart", 10, 0, ACTION),
        try ev(a, 0, "SpanStart", 12, 10, QUEUE),
        try ev(a, 20 * MIN, "SpanEnd", 12, 10, STAGE_END),
        try ev(a, 20 * MIN, "SpanStart", 13, 10, EXECUTE),
    });
    try t.expect(lib.budget.over(&w, 0, BUDGET, at(20 * MIN + 540_000)) == null);
    const now = at(20 * MIN + 541_000);
    const o = lib.budget.over(&w, 0, BUDGET, now).?;
    try t.expect(o.by_unit);
    try t.expectEqualStrings(OBJECTSTORE, o.unit.?.name);
    try t.expectEqualStrings("komira//src/objectstore:objectstore (mojo_precompile) ran 541 s of its own time, past the budget of 540 s (1200 s it spent in the farm's queue not counted)", try lib.budget.message(a, o, BUDGET, now));
    // An action that ran past the budget and then ended is over it too.
    try feedAll(&w, a, &.{
        try ev(a, 20 * MIN + 600_000, "SpanEnd", 13, 10, STAGE_END),
        try ev(a, 20 * MIN + 600_000, "SpanEnd", 10, 0, ACTION_END),
    });
    const end = at(20 * MIN + 601_000);
    const done = lib.budget.over(&w, 0, BUDGET, end).?;
    try t.expectEqualStrings("komira//src/objectstore:objectstore (mojo_precompile) ran 600 s of its own time, past the budget of 540 s (1200 s it spent in the farm's queue not counted), and then ended", try lib.budget.message(a, done, BUDGET, end));
}

test "the budget: a command with nothing in flight is over it when the scenario's own time is, and says so" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A command that never sends an action (an analysis that never ends,
    // or one with no event log): all of its time is its own.
    var w = lib.budget.Watch.init(a, at(0));
    try t.expect(lib.budget.over(&w, 0, BUDGET, at(540_000)) == null);
    const o = lib.budget.over(&w, 0, BUDGET, at(540_001)).?;
    try t.expect(!o.by_unit);
    try t.expect(o.unit == null);
    try t.expectEqualStrings("the scenario's own time reached 540 s, past the budget of 540 s (the 0 s this command spent with every action in flight in the farm's queue not counted); no action or test was in flight", try lib.budget.message(a, o, BUDGET, at(540_001)));
    // The commands before it count: after 500 s of them, 40 s is all it has.
    try t.expect(lib.budget.over(&w, 500 * std.time.ns_per_s, BUDGET, at(40_000)) == null);
    try t.expect(lib.budget.over(&w, 500 * std.time.ns_per_s, BUDGET, at(40_001)) != null);
}

test "the budget: while one unit runs and another is queued the command's time counts, and it names the one it waits for" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w = lib.budget.Watch.init(a, at(0));
    // The test is queued from the start (over quota, then queued); the action
    // runs from 10 s, never queued, and is still running at 530 s.
    try feedAll(&w, a, &.{
        try ev(a, 0, "SpanStart", 20, 0, TEST_RUN),
        try ev(a, 0, "SpanStart", 21, 20, OVER_QUOTA),
        try ev(a, 5_000, "SpanEnd", 21, 20, STAGE_END),
        try ev(a, 5_000, "SpanStart", 22, 20, QUEUE),
        try ev(a, 10_000, "SpanStart", 10, 0, ACTION),
        try ev(a, 10_000, "SpanStart", 13, 10, EXECUTE),
    });
    // Before the action started every unit in flight was queued: 10 s waited.
    try t.expectEqual(@as(u64, 10) * std.time.ns_per_s, w.waitedAt(at(530_000)));
    try t.expectEqual(@as(u64, 520) * std.time.ns_per_s, w.own(at(530_000)));
    const now = at(530_001);
    const o = lib.budget.over(&w, 20 * std.time.ns_per_s, BUDGET, now).?;
    try t.expect(!o.by_unit);
    try t.expectEqualStrings("the scenario's own time reached 540 s, past the budget of 540 s (the 10 s this command spent with every action in flight in the farm's queue not counted); it was waiting for komira//src/objectstore:objectstore (mojo_precompile), in flight for 520 s of its own time", try lib.budget.message(a, o, BUDGET, now));
    // The queued test has none of its own time.
    try t.expectEqual(@as(u64, 0), w.units.values()[0].own(now));
}

test "the budget: the log is read in whatever pieces it is written, and a line it cannot place fails, naming the line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try std.mem.concat(a, u8, &.{
        "{\"command_line_args\":[\"buck2\",\"build\"]}\n",
        try ev(a, 0, "SpanStart", 10, 0, ACTION),
        try ev(a, 0, "SpanStart", 12, 10, QUEUE),
        // A stage of a span that is no unit, a second end, and an end of
        // nothing it read are not read.
        try ev(a, 1_000, "SpanStart", 31, 30, QUEUE),
        try ev(a, 900 * 1000, "SpanEnd", 12, 10, STAGE_END),
        try ev(a, 900 * 1000, "SpanEnd", 12, 10, STAGE_END),
        try ev(a, 900 * 1000, "SpanEnd", 99, 0, STAGE_END),
    });
    // Byte by byte, the last line not yet ended.
    var w = lib.budget.Watch.init(a, at(0));
    var why: []const u8 = "";
    for (0..text.len - 1) |i| try w.feed(text[i .. i + 1], &why);
    try t.expectEqual(@as(usize, 6), w.lines);
    try w.feed(text[text.len - 1 ..], &why);
    try t.expectEqual(@as(usize, 7), w.lines);
    try t.expectEqual(@as(u64, 900) * std.time.ns_per_s, w.units.values()[0].queued);
    try t.expectEqual(@as(u64, 0), w.own(at(900 * 1000)));
    try t.expect(lib.budget.over(&w, 0, BUDGET, at(900 * 1000 + 540_000)) == null);

    const bad = [_]struct { line: []const u8, why: []const u8 }{
        .{ .line = "{\"Event\":{\"data\":{\"SpanStart\":{\"data\":{\"ActionExecution\":\n", .why = "line 2 of the event log is not JSON" },
        .{ .line = "{\"Event\":{\"span_id\":1,\"data\":{\"SpanStart\":{\"data\":{\"ActionExecution\":{}}}}}}\n", .why = "line 2 of the event log has no timestamp" },
        .{ .line = "{\"Event\":{\"timestamp\":[1,2],\"data\":{\"SpanStart\":{\"data\":{\"TestRun\":{}}}}}}\n", .why = "line 2 of the event log has no span id" },
        .{ .line = "{\"Event\":{\"timestamp\":[1],\"span_id\":1,\"data\":{\"SpanEnd\":{\"data\":{\"ExecutorStage\":{}}}}}}\n", .why = "line 2 of the event log has no timestamp" },
    };
    for (bad) |b| {
        var v = lib.budget.Watch.init(a, at(0));
        why = "";
        try t.expectError(error.EventLog, v.feed(try std.mem.concat(a, u8, &.{ "{}\n", b.line }), &why));
        try t.expectEqualStrings(b.why, why);
    }
}

test "the budget: queue stages that overlap, outlive their unit or follow its end, and stages that are no queue" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w = lib.budget.Watch.init(a, at(0));
    try feedAll(&w, a, &.{
        // Two queue stages of one action that overlap: queued from the
        // first's start to the second's end.
        try ev(a, 0, "SpanStart", 10, 0, ACTION),
        try ev(a, 1_000, "SpanStart", 11, 10, QUEUE),
        try ev(a, 2_000, "SpanStart", 12, 10, OVER_QUOTA),
        try ev(a, 3_000, "SpanEnd", 11, 10, STAGE_END),
    });
    try t.expectEqual(@as(usize, 1), w.queued);
    try feedAll(&w, a, &.{
        try ev(a, 5_000, "SpanEnd", 12, 10, STAGE_END),
        // A queue stage still open when its action ends: closed with it.
        try ev(a, 6_000, "SpanStart", 13, 10, QUEUE),
        try ev(a, 9_000, "SpanEnd", 10, 0, ACTION_END),
    });
    try t.expectEqual(@as(usize, 0), w.queued);
    try t.expectEqual(@as(usize, 0), w.in_flight);
    const u = w.units.values()[0];
    try t.expectEqual(@as(u64, 7) * std.time.ns_per_s, u.queued);
    try t.expectEqual(@as(u64, 2) * std.time.ns_per_s, u.own(at(100_000)));
    try feedAll(&w, a, &.{
        // After its end: a second end, a queue stage and that stage's end
        // change nothing.
        try ev(a, 10_000, "SpanEnd", 10, 0, ACTION_END),
        try ev(a, 11_000, "SpanStart", 14, 10, QUEUE),
        try ev(a, 12_000, "SpanEnd", 13, 10, STAGE_END),
        // Stages of an action in flight that are no queue: an execution, a
        // stage of no known kind, a stage of two kinds, a stage that is no object.
        try ev(a, 20_000, "SpanStart", 20, 0, ACTION),
        try ev(a, 20_000, "SpanStart", 21, 20, EXECUTE),
        try ev(a, 20_000, "SpanStart", 22, 20, "{\"ExecutorStage\":{\"stage\":{\"Re\":{\"stage\":{\"Queue\":{},\"Execute\":{}}}}}}"),
        try ev(a, 20_000, "SpanStart", 23, 20, "{\"ExecutorStage\":{\"stage\":{\"Re\":{\"stage\":\"Queue\"}}}}"),
        try ev(a, 20_000, "SpanStart", 24, 20, "{\"ExecutorStage\":{\"stage\":{\"Re\":{\"stage\":{\"Download\":{}}}}}}"),
    });
    try t.expectEqual(@as(u64, 7) * std.time.ns_per_s, w.units.values()[0].queued);
    try t.expectEqual(@as(usize, 0), w.queued);
    try t.expectEqual(@as(usize, 1), w.in_flight);
    // The command waited the 1 s to 5 s and 6 s to 9 s its one action in flight was queued.
    try t.expectEqual(@as(u64, 7) * std.time.ns_per_s, w.waitedAt(at(30_000)));

    // A timestamp that is no pair of whole numbers places no line.
    var why: []const u8 = "";
    for ([_][]const u8{ "\"x\"", "[1,-2]", "[-1,2]", "[1,2,3]" }) |ts| {
        var v = lib.budget.Watch.init(a, at(0));
        why = "";
        const line = try std.fmt.allocPrint(a, "{{\"Event\":{{\"timestamp\":{s},\"span_id\":1,\"data\":{{\"SpanStart\":{{\"data\":{s}}}}}}}}}\n", .{ ts, ACTION });
        try t.expectError(error.EventLog, v.feed(line, &why));
        try t.expectEqualStrings("line 1 of the event log has no timestamp", why);
    }
}

test "the budget: a test with no target is named by its suite, an action with no target by its kind" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w = lib.budget.Watch.init(a, at(0));
    try feedAll(&w, a, &.{
        try ev(a, 0, "SpanStart", 1, 0, "{\"TestRun\":{\"suite\":{\"suite_name\":\"s\"}}}"),
        try ev(a, 0, "SpanStart", 2, 0, "{\"TestRun\":{}}"),
        try ev(a, 0, "SpanStart", 3, 0, "{\"ActionExecution\":{\"key\":{\"owner\":{\"AnonTarget\":{}}},\"name\":{\"category\":\"k\",\"identifier\":\"i\"}}}"),
        // A unit's span started twice is one unit.
        try ev(a, 5, "SpanStart", 3, 0, ACTION),
    });
    const u = w.units.values();
    try t.expectEqual(@as(usize, 3), u.len);
    try t.expectEqualStrings("test s", u[0].name);
    try t.expectEqualStrings("test (no name)", u[1].name);
    try t.expectEqualStrings("(no target) (k i)", u[2].name);
    try t.expectEqual(@as(usize, 3), w.in_flight);
}

/// A command for runner.supervise, scripted: its clock moves a minute at
/// each poll, its event log gains `chunks[i]` at its (i+1)-th poll (and all
/// of them once it ends), and its output ends after `polls` polls.
const FakeCommand = struct {
    clock: u64,
    polls: usize,
    chunks: []const []const u8,
    big: bool = false,
    polled: usize = 0,
    ended: bool = false,
    fed: usize = 0,
    kills: usize = 0,
    waits: usize = 0,

    pub fn poll(f: *FakeCommand) !bool {
        if (f.polled == f.polls) {
            f.ended = true;
            return false;
        }
        f.polled += 1;
        f.clock += MIN * std.time.ns_per_ms;
        return true;
    }

    pub fn tooLong(f: *FakeCommand) bool {
        return f.big;
    }

    pub fn now(f: *FakeCommand) u64 {
        return f.clock;
    }

    pub fn read(f: *FakeCommand, w: *lib.budget.Watch, why: *[]const u8) !void {
        while (f.fed < f.chunks.len and (f.ended or f.fed < f.polled)) {
            const c = f.chunks[f.fed];
            f.fed += 1;
            try w.feed(c, why);
        }
    }

    pub fn kill(f: *FakeCommand) !std.process.Child.Term {
        f.kills += 1;
        return .{ .Signal = 15 };
    }

    pub fn wait(f: *FakeCommand) !std.process.Child.Term {
        f.waits += 1;
        return .{ .Exited = 0 };
    }
};

const STEP = lib.runner.Step{ .n = 3, .words = &.{ "build", "//a:b" }, .log = "/l/003_build.log", .events = "/l/003_build.events.json-lines" };
const HELD = lib.runner.Budget{ .limit = BUDGET, .spent = 0 };

test "the runner: a command whose action waits 30 minutes in the farm's queue, then runs 9 s, runs to its end" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var chunks: [31][]const u8 = @splat("");
    chunks[0] = try std.mem.concat(a, u8, &.{ try ev(a, 0, "SpanStart", 10, 0, ACTION), try ev(a, 0, "SpanStart", 12, 10, QUEUE) });
    chunks[30] = try std.mem.concat(a, u8, &.{
        try ev(a, 30 * MIN, "SpanEnd", 12, 10, STAGE_END),
        try ev(a, 30 * MIN, "SpanStart", 13, 10, EXECUTE),
        try ev(a, 30 * MIN + 9_000, "SpanEnd", 13, 10, STAGE_END),
        try ev(a, 30 * MIN + 9_500, "SpanEnd", 10, 0, ACTION_END),
    });
    var cmd = FakeCommand{ .clock = at(0), .polls = 31, .chunks = &chunks };
    var w = lib.budget.Watch.init(a, at(0));
    const s = try lib.runner.supervise(a, &cmd, &w, STEP, HELD);
    try t.expect(s.stop == null);
    try t.expectEqual(@as(usize, 1), cmd.waits);
    try t.expectEqual(@as(usize, 0), cmd.kills);
    try t.expectEqual(std.process.Child.Term{ .Exited = 0 }, s.term);
    try t.expectEqual(at(31 * MIN), s.end);
    // Its own time: the 9.5 s the action ran and the 50.5 s after it ended.
    try t.expectEqual(@as(u64, 60) * std.time.ns_per_s, w.own(s.end));
}

test "the runner: a command whose action executes past the budget is killed, and the line names the command and the action" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const chunks = [_][]const u8{try std.mem.concat(a, u8, &.{ try ev(a, 0, "SpanStart", 10, 0, ACTION), try ev(a, 0, "SpanStart", 13, 10, EXECUTE) })};
    var cmd = FakeCommand{ .clock = at(0), .polls = 30, .chunks = &chunks };
    var w = lib.budget.Watch.init(a, at(0));
    const s = try lib.runner.supervise(a, &cmd, &w, STEP, HELD);
    // At 9 minutes it has run 540 s, the budget; at 10 it is past it.
    try t.expectEqual(@as(usize, 10), cmd.polled);
    try t.expectEqual(@as(usize, 1), cmd.kills);
    try t.expectEqual(@as(usize, 0), cmd.waits);
    try t.expectEqual(std.process.Child.Term{ .Signal = 15 }, s.term);
    try t.expectEqual(at(10 * MIN), s.end);
    try t.expectEqualStrings("over its budget: command 3 (`buck2 build //a:b`, see /l/003_build.log) stopped: " ++ OBJECTSTORE ++ " ran 600 s of its own time, past the budget of 540 s (0 s it spent in the farm's queue not counted)", s.stop.?);
}

test "the runner: a command that ended with an action past the budget, or whose event log cannot be read, is stopped" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // It ends before its first poll; the event log, read at its end, holds
    // an action that ran 600 s.
    const ran = [_][]const u8{try std.mem.concat(a, u8, &.{ try ev(a, 0, "SpanStart", 10, 0, ACTION), try ev(a, 600_000, "SpanEnd", 10, 0, ACTION_END) })};
    var done = FakeCommand{ .clock = at(601_000), .polls = 0, .chunks = &ran };
    var w = lib.budget.Watch.init(a, at(0));
    const s = try lib.runner.supervise(a, &done, &w, STEP, HELD);
    try t.expectEqual(@as(usize, 1), done.waits);
    try t.expectEqual(@as(usize, 0), done.kills);
    try t.expectEqualStrings("over its budget: command 3 (`buck2 build //a:b`, see /l/003_build.log) stopped: " ++ OBJECTSTORE ++ " ran 600 s of its own time, past the budget of 540 s (0 s it spent in the farm's queue not counted), and then ended", s.stop.?);

    const bad = [_][]const u8{"{\"Event\":{\"data\":{\"SpanStart\":{\"data\":{\"ActionExecution\":\n"};
    var torn = FakeCommand{ .clock = at(0), .polls = 30, .chunks = &bad };
    var v = lib.budget.Watch.init(a, at(0));
    const u = try lib.runner.supervise(a, &torn, &v, STEP, HELD);
    try t.expectEqual(@as(usize, 1), torn.polled);
    try t.expectEqual(@as(usize, 1), torn.kills);
    try t.expectEqualStrings("command 3 (`buck2 build //a:b`, see /l/003_build.log) stopped: its event log cannot be read, so its time cannot be held to the budget: line 1 of the event log is not JSON (/l/003_build.events.json-lines)", u.stop.?);
}

test "the runner: a command not held to the budget runs to its end, and one that writes too much is killed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const chunks = [_][]const u8{try std.mem.concat(a, u8, &.{ try ev(a, 0, "SpanStart", 10, 0, ACTION), try ev(a, 0, "SpanStart", 13, 10, EXECUTE) })};
    var kill = FakeCommand{ .clock = at(0), .polls = 30, .chunks = &chunks };
    var w = lib.budget.Watch.init(a, at(0));
    const s = try lib.runner.supervise(a, &kill, &w, STEP, null);
    try t.expect(s.stop == null);
    try t.expectEqual(@as(usize, 30), kill.polled);
    try t.expectEqual(@as(usize, 1), kill.waits);
    try t.expectEqual(@as(usize, 0), kill.kills);
    try t.expectEqual(@as(usize, 0), kill.fed);

    var big = FakeCommand{ .clock = at(0), .polls = 30, .chunks = &.{}, .big = true };
    var v = lib.budget.Watch.init(a, at(0));
    try t.expectError(error.StreamTooLong, lib.runner.supervise(a, &big, &v, STEP, HELD));
    try t.expectEqual(@as(usize, 1), big.kills);
    try t.expectEqual(@as(usize, 0), big.waits);
}

test "the runner watches the commands that send work to the farm, and only them" {
    for ([_][]const u8{ "build", "bxl", "test" }) |w| try t.expect(lib.runner.watched(w));
    for ([_][]const u8{ "audit", "cquery", "kill", "log", "root", "targets", "uquery", "builds" }) |w| try t.expect(!lib.runner.watched(w));
}

test "the runner's line for a command it stops names the command, its log and why" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "over its budget: command 3 (`buck2 build --keep-going tests//functional/lib_dirs:consumer`, see /l/003_build.log) stopped: " ++ OBJECTSTORE ++ " ran 541 s of its own time",
        try lib.runner.stopLine(a, .over, 3, &.{ "build", "--keep-going", "tests//functional/lib_dirs:consumer" }, "/l/003_build.log", OBJECTSTORE ++ " ran 541 s of its own time"),
    );
    try t.expectEqualStrings(
        "command 4 (`buck2 test //a:b`, see /l/004_test.log) stopped: its event log cannot be read, so its time cannot be held to the budget: line 2 of the event log is not JSON (/l/004_test.events.json-lines)",
        try lib.runner.stopLine(a, .unreadable, 4, &.{ "test", "//a:b" }, "/l/004_test.log", "line 2 of the event log is not JSON (/l/004_test.events.json-lines)"),
    );
}
