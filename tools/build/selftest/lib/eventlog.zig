//! `buck2 log show` (a command's event log, one JSON event per line) read as
//! the rows `log what-ran` prints (whatran.zig reads them), taken from the
//! record buck2 writes when an action ends.
//!
//! `log what-ran` lists a command when it sees an executor stage start: a
//! cache hit, a local execution, or the farm's report that it is executing
//! the action. A farm that answers a short action without reporting it as
//! executing (queued, then done) leaves no such stage, and what-ran leaves
//! out an action that ran. The end of every action records the commands it
//! ran, executed or answered from a cache, whatever the farm reported on the
//! way: one row per command here. An action that ran no command (a write, a
//! symlinked directory, an output already on disk) has no row, as in
//! what-ran, and neither has a command that errored before it had a kind.
//!
//! A row is `build\t<identity>\t<executor>\t<digest>`: the identity is what
//! what-ran prints (`<target> (<configuration>) (<category>[ <identifier>])`),
//! and the executor is what-ran's word for how the command's result came
//! (`re`, `cache`, `re_served_from_cache`, `local`, ...), without the
//! platform's properties.
const std = @import("std");

const Value = std.json.Value;

pub const Error = error{
    /// A line that names an action's end and is not one (its JSON does not
    /// parse, or the action carries no name or commands).
    EventLog,
} || std.mem.Allocator.Error;

/// The what-ran rows of every action's end in `text`, in the order the
/// actions ended. `why` names the line that could not be read.
pub fn whatRan(a: std.mem.Allocator, text: []const u8, why: *[]const u8) Error![]const u8 {
    var out = std.ArrayList(u8).empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (it.next()) |line| {
        n += 1;
        if (std.mem.indexOf(u8, line, "\"SpanEnd\"") == null or std.mem.indexOf(u8, line, "\"ActionExecution\"") == null) continue;
        const root = std.json.parseFromSliceLeaky(Value, a, line, .{}) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                why.* = try std.fmt.allocPrint(a, "line {d} of the event log is not JSON", .{n});
                return error.EventLog;
            },
        };
        const action = field(root, &.{ "Event", "data", "SpanEnd", "data", "ActionExecution" }) orelse continue;
        rows(a, &out, action) catch |e| switch (e) {
            error.EventLog => {
                why.* = try std.fmt.allocPrint(a, "line {d} of the event log ends an action with no name or commands", .{n});
                return error.EventLog;
            },
            else => |other| return other,
        };
    }
    return out.items;
}

fn rows(a: std.mem.Allocator, out: *std.ArrayList(u8), action: Value) Error!void {
    const category = str(field(action, &.{ "name", "category" })) orelse return error.EventLog;
    const identifier = str(field(action, &.{ "name", "identifier" })) orelse "";
    const commands = field(action, &.{"commands"}) orelse return error.EventLog;
    if (commands != .array) return error.EventLog;
    for (commands.array.items) |c| {
        // A command that errored before it had a kind (buck2 leaves
        // `command_kind` out or null): no row, as what-ran prints none.
        const kind = field(c, &.{ "details", "command_kind", "command" }) orelse continue;
        if (kind == .null) continue;
        if (kind != .object or kind.object.count() != 1) return error.EventLog;
        var kinds = kind.object.iterator();
        const entry = kinds.next() orelse return error.EventLog;
        try out.appendSlice(a, "build\t");
        try owner(a, out, field(action, &.{ "key", "owner" }));
        try out.print(a, " ({s}{s}{s})\t{s}\t{s}\n", .{
            category,
            if (identifier.len > 0) " " else "",
            identifier,
            executor(entry.key_ptr.*, entry.value_ptr.*),
            str(field(entry.value_ptr.*, &.{"action_digest"})) orelse "",
        });
    }
}

/// `<package>:<name> (<configuration>)` of a target's action; the kind of
/// owner otherwise (an anonymous target, a BXL script), which no target's
/// label is.
fn owner(a: std.mem.Allocator, out: *std.ArrayList(u8), o: ?Value) Error!void {
    const v = o orelse return out.appendSlice(a, "(no owner)");
    if (field(v, &.{"TargetLabel"})) |l| {
        try out.print(a, "{s}:{s} ({s})", .{
            str(field(l, &.{ "label", "package" })) orelse "",
            str(field(l, &.{ "label", "name" })) orelse "",
            str(field(l, &.{ "configuration", "full_name" })) orelse "",
        });
        return;
    }
    if (v == .object and v.object.count() == 1) {
        try out.print(a, "({s})", .{v.object.keys()[0]});
        return;
    }
    try out.appendSlice(a, "(no owner)");
}

/// what-ran's executor for one command (buck2_event_observer's what_ran.rs).
fn executor(kind: []const u8, c: Value) []const u8 {
    if (std.mem.eql(u8, kind, "RemoteCommand")) {
        // RemoteCommandOrigin: 0 buck2's action cache, 1 its remote dep-file
        // cache, 2 executed, 3 the farm's own cache, 4 deduplicated against
        // an execution in flight. Absent: cache_hit says which side.
        const origin = field(c, &.{"cache_hit_type"});
        if (origin != null and origin.? == .integer) {
            switch (origin.?.integer) {
                0 => return "cache",
                1 => return "re_dep_file_cache",
                2 => return "re",
                3 => return "re_served_from_cache",
                4 => return "re_deduplicated",
                else => {},
            }
        }
        const hit = field(c, &.{"cache_hit"});
        return if (hit != null and hit.? == .bool and hit.?.bool) "cache" else "re";
    }
    if (std.mem.eql(u8, kind, "LocalCommand") or std.mem.eql(u8, kind, "OmittedLocalCommand")) return "local";
    if (std.mem.eql(u8, kind, "WorkerCommand")) return "worker";
    if (std.mem.eql(u8, kind, "WorkerInitCommand")) return "worker_init";
    // A kind this reader does not know: named as it is, so no reader takes
    // it for the farm.
    return kind;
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
