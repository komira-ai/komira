//! A scenario's time budget, counted in its own time: the farm's queue is
//! not the scenario's work, so time an inner command spends waiting there is
//! not counted against it.
//!
//! The runner gives every inner command that sends work to the farm (`build`,
//! `test`, `bxl`) an event log of its own (`--event-log <file>.json-lines`,
//! which buck2 writes as it goes, one JSON event per line) and feeds what is
//! written to a `Watch` while the command runs. The watch reads the spans of
//! the command's units of work, its actions (`ActionExecution`) and its
//! tests' runs (`TestRun`), and their farm stages (`ExecutorStage`, a child
//! of the unit's span): a stage `Re` whose own stage is one of buck2's queue
//! stages (`Queue`, `QueueOverQuota`, `QueueNoWorkerAvailable`,
//! `QueueAcquiringDependencies`, `QueueCancelled`) is time in the farm's
//! queue.
//!
//!   - A unit's own time runs from its start to its end, less the time its
//!     queue stages were open.
//!   - A command's own time runs from its start to its end, less the time in
//!     which units were in flight and every one of them was in the farm's
//!     queue. A command with no event log (`audit`, `log`, `kill`, ...)
//!     sends no work to the farm, and its own time is all of its time.
//!   - The scenario's own time is the sum of its commands' own times.
//!
//! The scenario is over its budget when one unit's own time is, or when the
//! scenario's own time is: `over` says which, and names the unit that ran
//! past it or the one in flight the command was waiting for.
//!
//! Every time here is nanoseconds since the epoch, as buck2 stamps its
//! events (`timestamp`: seconds and nanoseconds); the caller passes `now`, so
//! nothing here reads a clock.
const std = @import("std");

const Value = std.json.Value;

pub const Error = error{
    /// A line that names a unit's or a stage's span and is not one (its
    /// JSON does not parse, or it has no time or span id).
    EventLog,
} || std.mem.Allocator.Error;

/// One unit of work of an inner command: an action, or a test's run.
pub const Unit = struct {
    /// `<target> (<category>[ <identifier>])` of an action, as what-ran
    /// names it without the configuration; `test <target>` of a test's run.
    name: []const u8,
    start: u64,
    end: ?u64 = null,
    /// The time its queue stages that ended were open.
    queued: u64 = 0,
    /// Its open queue stages, and when the first of them opened.
    queue_open: u32 = 0,
    queue_since: u64 = 0,

    /// Its own time at `now`: from its start to its end, or to `now` while it
    /// is in flight, less its time in the farm's queue.
    pub fn own(u: Unit, now: u64) u64 {
        const end = u.end orelse now;
        var queued = u.queued;
        if (u.queue_open > 0) queued += sub(now, u.queue_since);
        return sub(sub(end, u.start), queued);
    }

    /// Its time in the farm's queue at `now`.
    pub fn inQueue(u: Unit, now: u64) u64 {
        return u.queued + if (u.queue_open > 0) sub(now, u.queue_since) else 0;
    }
};

/// What one inner command's event log says, read as it is written.
pub const Watch = struct {
    a: std.mem.Allocator,
    /// Each line is parsed here, and the arena is reset for the next.
    line_arena: std.heap.ArenaAllocator,
    start: u64,
    units: std.AutoArrayHashMapUnmanaged(u64, Unit) = .empty,
    /// Each open queue stage's span, and the span of its unit.
    stages: std.AutoHashMapUnmanaged(u64, u64) = .empty,
    in_flight: usize = 0,
    /// The units in flight that are in the farm's queue.
    queued: usize = 0,
    /// The time, up to `last`, in which every unit in flight was queued.
    waited: u64 = 0,
    /// The latest time of an event read.
    last: u64,
    /// The end of the log not yet a whole line.
    pending: std.ArrayList(u8) = .empty,
    lines: usize = 0,

    /// A watch of a command that started at `start`.
    pub fn init(a: std.mem.Allocator, start: u64) Watch {
        return .{ .a = a, .line_arena = std.heap.ArenaAllocator.init(a), .start = start, .last = start };
    }

    pub fn deinit(w: *Watch) void {
        w.line_arena.deinit();
        w.units.deinit(w.a);
        w.stages.deinit(w.a);
        w.pending.deinit(w.a);
    }

    /// Reads `bytes`, the next bytes of the event log: every line they end.
    /// `why` names the line that could not be read.
    pub fn feed(w: *Watch, bytes: []const u8, why: *[]const u8) Error!void {
        var rest = bytes;
        while (std.mem.indexOfScalar(u8, rest, '\n')) |i| {
            if (w.pending.items.len > 0) {
                try w.pending.appendSlice(w.a, rest[0..i]);
                try w.line(w.pending.items, why);
                w.pending.clearRetainingCapacity();
            } else {
                try w.line(rest[0..i], why);
            }
            rest = rest[i + 1 ..];
        }
        try w.pending.appendSlice(w.a, rest);
    }

    fn line(w: *Watch, text: []const u8, why: *[]const u8) Error!void {
        w.lines += 1;
        if (!relevant(text)) return;
        _ = w.line_arena.reset(.retain_capacity);
        const la = w.line_arena.allocator();
        const root = std.json.parseFromSliceLeaky(Value, la, text, .{}) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return w.refuse(why, "is not JSON"),
        };
        const ev = field(root, &.{"Event"}) orelse return;
        const t = time(ev) orelse return w.refuse(why, "has no timestamp");
        const span = int(field(ev, &.{"span_id"})) orelse return w.refuse(why, "has no span id");
        w.advance(t);
        if (field(ev, &.{ "data", "SpanStart", "data" })) |d| {
            const parent = int(field(ev, &.{"parent_id"})) orelse 0;
            try w.started(d, span, parent, t);
        } else if (field(ev, &.{ "data", "SpanEnd", "data" }) != null) {
            w.ended(span, t);
        }
    }

    fn refuse(w: *Watch, why: *[]const u8, what: []const u8) Error {
        why.* = std.fmt.allocPrint(w.a, "line {d} of the event log {s}", .{ w.lines, what }) catch return error.OutOfMemory;
        return error.EventLog;
    }

    /// The time from the last event to `t` in which every unit in flight
    /// was queued is waited time.
    fn advance(w: *Watch, t: u64) void {
        if (t <= w.last) return;
        if (w.allQueued()) w.waited += t - w.last;
        w.last = t;
    }

    fn allQueued(w: *const Watch) bool {
        return w.in_flight > 0 and w.queued == w.in_flight;
    }

    fn started(w: *Watch, d: Value, span: u64, parent: u64, t: u64) Error!void {
        if (field(d, &.{"ActionExecution"})) |act| {
            try w.unit(span, t, try actionName(w.a, act));
        } else if (field(d, &.{"TestRun"})) |run| {
            try w.unit(span, t, try testName(w.a, run));
        } else if (field(d, &.{ "ExecutorStage", "stage", "Re", "stage" })) |stage| {
            if (!queueStage(stage)) return;
            const u = w.units.getPtr(parent) orelse return;
            if (u.end != null) return;
            try w.stages.put(w.a, span, parent);
            if (u.queue_open == 0) {
                u.queue_since = t;
                w.queued += 1;
            }
            u.queue_open += 1;
        }
    }

    fn unit(w: *Watch, span: u64, t: u64, name: []const u8) Error!void {
        const slot = try w.units.getOrPut(w.a, span);
        if (slot.found_existing) return;
        slot.value_ptr.* = .{ .name = name, .start = t };
        w.in_flight += 1;
    }

    fn ended(w: *Watch, span: u64, t: u64) void {
        if (w.stages.fetchRemove(span)) |kv| {
            const u = w.units.getPtr(kv.value) orelse return;
            w.closeQueue(u, t, 1);
            return;
        }
        const u = w.units.getPtr(span) orelse return;
        if (u.end != null) return;
        w.closeQueue(u, t, u.queue_open);
        u.end = t;
        w.in_flight -= 1;
    }

    fn closeQueue(w: *Watch, u: *Unit, t: u64, n: u32) void {
        if (n == 0 or u.queue_open == 0) return;
        u.queue_open -= @min(n, u.queue_open);
        if (u.queue_open > 0) return;
        u.queued += sub(t, u.queue_since);
        w.queued -= 1;
    }

    /// The time, up to `now`, in which every unit in flight was queued.
    pub fn waitedAt(w: *const Watch, now: u64) u64 {
        return w.waited + if (w.allQueued()) sub(now, w.last) else 0;
    }

    /// The command's own time at `now`.
    pub fn own(w: *const Watch, now: u64) u64 {
        return sub(sub(now, w.start), w.waitedAt(now));
    }
};

/// Why a scenario is over its budget.
pub const Over = struct {
    /// The unit that ran past the budget (`by_unit`), or the one in flight
    /// with the most own time, which the command was waiting for; null when
    /// none was in flight.
    unit: ?Unit,
    by_unit: bool,
    /// The unit's own time (`by_unit`), or the scenario's.
    own: u64,
    /// The command's time with every unit in flight queued.
    waited: u64,
};

/// Whether the scenario is over `limit` at `now`, in the command `w`
/// watches, after `spent` of its own time in the commands before it.
pub fn over(w: *const Watch, spent: u64, limit: u64, now: u64) ?Over {
    var worst: ?Unit = null;
    var worst_own: u64 = 0;
    for (w.units.values()) |u| {
        const o = u.own(now);
        if (o > limit and o > worst_own) {
            worst = u;
            worst_own = o;
        }
    }
    if (worst) |u| return .{ .unit = u, .by_unit = true, .own = worst_own, .waited = w.waitedAt(now) };
    const total = spent + w.own(now);
    if (total <= limit) return null;
    var cur: ?Unit = null;
    var cur_own: u64 = 0;
    for (w.units.values()) |u| {
        if (u.end != null) continue;
        const o = u.own(now);
        if (cur == null or o > cur_own) {
            cur = u;
            cur_own = o;
        }
    }
    return .{ .unit = cur, .by_unit = false, .own = total, .waited = w.waitedAt(now) };
}

/// What `o` says, in whole seconds.
pub fn message(a: std.mem.Allocator, o: Over, limit: u64, now: u64) ![]const u8 {
    if (o.by_unit) {
        const u = o.unit.?;
        return std.fmt.allocPrint(a, "{s} ran {d} s of its own time, past the budget of {d} s ({d} s it spent in the farm's queue not counted){s}", .{
            u.name, secs(o.own), secs(limit), secs(u.inQueue(now)), if (u.end == null) "" else ", and then ended",
        });
    }
    const head = try std.fmt.allocPrint(a, "the scenario's own time reached {d} s, past the budget of {d} s (the {d} s this command spent with every action in flight in the farm's queue not counted)", .{ secs(o.own), secs(limit), secs(o.waited) });
    if (o.unit) |u| return std.fmt.allocPrint(a, "{s}; it was waiting for {s}, in flight for {d} s of its own time", .{ head, u.name, secs(u.own(now)) });
    return std.fmt.allocPrint(a, "{s}; no action or test was in flight", .{head});
}

pub fn secs(ns: u64) u64 {
    return ns / std.time.ns_per_s;
}

fn sub(x: u64, y: u64) u64 {
    return if (x > y) x - y else 0;
}

/// Only lines that may start or end a unit or a stage are parsed.
fn relevant(text: []const u8) bool {
    for ([_][]const u8{ "\"ActionExecution\"", "\"TestRun\"", "\"ExecutorStage\"" }) |k| {
        if (std.mem.indexOf(u8, text, k) != null) return true;
    }
    return false;
}

fn queueStage(stage: Value) bool {
    if (stage != .object or stage.object.count() != 1) return false;
    return std.mem.startsWith(u8, stage.object.keys()[0], "Queue");
}

fn actionName(a: std.mem.Allocator, act: Value) Error![]const u8 {
    const category = str(field(act, &.{ "name", "category" })) orelse "";
    const identifier = str(field(act, &.{ "name", "identifier" })) orelse "";
    return std.fmt.allocPrint(a, "{s} ({s}{s}{s})", .{
        try target(a, field(act, &.{ "key", "owner", "TargetLabel", "label" })),
        category,
        if (identifier.len > 0) " " else "",
        identifier,
    });
}

fn testName(a: std.mem.Allocator, run: Value) Error![]const u8 {
    if (field(run, &.{ "suite", "target_label", "label" })) |l| return std.fmt.allocPrint(a, "test {s}", .{try target(a, l)});
    return std.fmt.allocPrint(a, "test {s}", .{str(field(run, &.{ "suite", "suite_name" })) orelse "(no name)"});
}

fn target(a: std.mem.Allocator, label: ?Value) Error![]const u8 {
    const l = label orelse return "(no target)";
    return std.fmt.allocPrint(a, "{s}:{s}", .{ str(field(l, &.{"package"})) orelse "", str(field(l, &.{"name"})) orelse "" });
}

fn time(ev: Value) ?u64 {
    const ts = field(ev, &.{"timestamp"}) orelse return null;
    if (ts != .array or ts.array.items.len != 2) return null;
    const s = int(ts.array.items[0]) orelse return null;
    const ns = int(ts.array.items[1]) orelse return null;
    return s * std.time.ns_per_s + ns;
}

fn int(v: ?Value) ?u64 {
    const x = v orelse return null;
    if (x != .integer or x.integer < 0) return null;
    return @intCast(x.integer);
}

fn field(v: Value, path: []const []const u8) ?Value {
    var cur = v;
    for (path) |p| {
        if (cur != .object) return null;
        cur = cur.object.get(p) orelse return null;
    }
    return cur;
}

fn str(v: ?Value) ?[]const u8 {
    const x = v orelse return null;
    return if (x == .string) x.string else null;
}
