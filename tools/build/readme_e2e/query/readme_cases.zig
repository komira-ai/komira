//! The twin of tools/build/readme_e2e/cases.bxl:run for the part of it the unconfigured graph
//! shows: the `stage` and `assembled` values of STAGED (release/readme_e2e/staged_choice.bzl) and the
//! direct deps of komira//release/staged_set:taken, judged as `_staged_findings` judges them, with
//! its finding texts. The data file holds STAGED as `staged<TAB><key><TAB><value>` rows.
const std = @import("std");
const Allocator = std.mem.Allocator;
const twinkit = @import("twinkit");

pub const TAKEN = "komira//release/staged_set:taken";
pub const SET = "komira//release/staged_set:set";
pub const STAGE = "//release/staged_set:taken";
pub const ASSEMBLED = "//release/readme_e2e:staged";
pub const PASSED = "readme_e2e cases: all passed\n";

const QUERIES = [_]twinkit.Query{
    .{ .name = "taken", .cell = "komira", .attrs = "^(buck\\.type|buck\\.deps)$", .expr = TAKEN },
};

pub const twin: twinkit.Twin = .{ .name = "readme_e2e_cases_check", .queries = queries, .answer = answer };

fn queries(_: *twinkit.Ctx) twinkit.Error![]const twinkit.Query {
    return &QUERIES;
}

/// Starlark's repr of a string, or `None` when there is none.
pub fn repr(a: Allocator, s: ?[]const u8) Allocator.Error![]const u8 {
    const text = s orelse return "None";
    var len: usize = 2;
    for (text) |ch| len += escape(ch).len;
    const out = try a.alloc(u8, len);
    out[0] = '"';
    var at: usize = 1;
    for (text) |ch| {
        const e = escape(ch);
        @memcpy(out[at .. at + e.len], e.slice());
        at += e.len;
    }
    out[at] = '"';
    return out;
}

/// The bytes Starlark's repr writes for `ch` inside a string's quotes.
const Escape = struct {
    bytes: [4]u8,
    len: usize,

    fn slice(e: *const Escape) []const u8 {
        return e.bytes[0..e.len];
    }
};

fn escape(ch: u8) Escape {
    const hex = "0123456789abcdef";
    return switch (ch) {
        '"' => .{ .bytes = .{ '\\', '"', 0, 0 }, .len = 2 },
        '\\' => .{ .bytes = .{ '\\', '\\', 0, 0 }, .len = 2 },
        '\n' => .{ .bytes = .{ '\\', 'n', 0, 0 }, .len = 2 },
        '\r' => .{ .bytes = .{ '\\', 'r', 0, 0 }, .len = 2 },
        '\t' => .{ .bytes = .{ '\\', 't', 0, 0 }, .len = 2 },
        0...8, 11, 12, 14...31, 127 => .{ .bytes = .{ '\\', 'x', hex[ch >> 4], hex[ch & 15] }, .len = 4 },
        else => .{ .bytes = .{ ch, 0, 0, 0 }, .len = 1 },
    };
}

/// Starlark's repr of a list of strings.
pub fn reprList(a: Allocator, items: []const []const u8) Allocator.Error![]const u8 {
    const parts = try a.alloc([]const u8, items.len);
    for (items, parts) |s, *p| p.* = try repr(a, s);
    return std.fmt.allocPrint(a, "[{s}]", .{try std.mem.join(a, ", ", parts)});
}

/// The value STAGED gives `key`: null when the data has no row for it.
fn staged(c: *twinkit.Ctx, key: []const u8) twinkit.Error!?[]const u8 {
    for (try c.all("staged")) |f| {
        if (f.len != 2) return c.bad("a `staged` row has {d} fields, not <key> and <value>", .{f.len});
        if (std.mem.eql(u8, f[0], key)) return f[1];
    }
    return null;
}

fn isNot(value: ?[]const u8, want: []const u8) bool {
    return if (value) |v| !std.mem.eql(u8, v, want) else true;
}

fn contains(items: []const []const u8, want: []const u8) bool {
    for (items) |i| if (std.mem.eql(u8, i, want)) return true;
    return false;
}

/// The findings of `_staged_findings` that the graph decides, in its order.
pub fn findings(a: Allocator, stage: ?[]const u8, assembled: ?[]const u8, deps: []const []const u8) Allocator.Error![]const []const u8 {
    var out: [3][]const u8 = undefined;
    var n: usize = 0;
    if (isNot(stage, STAGE)) {
        out[n] = try std.fmt.allocPrint(a, "`stage` names {s}, not " ++ STAGE ++ ": each e2e target would upload the files mopm stage wrote itself", .{try repr(a, stage)});
        n += 1;
    }
    if (isNot(assembled, ASSEMBLED)) {
        out[n] = try std.fmt.allocPrint(a, "`assembled` names {s}, not " ++ ASSEMBLED, .{try repr(a, assembled)});
        n += 1;
    }
    if (!contains(deps, SET)) {
        out[n] = try std.fmt.allocPrint(a, TAKEN ++ " does not take " ++ SET ++ " (its direct deps: {s})", .{try reprList(a, deps)});
        n += 1;
    }
    return a.dupe([]const u8, out[0..n]);
}

fn answer(c: *twinkit.Ctx) twinkit.Error!twinkit.Verdict {
    const stage = try staged(c, "stage");
    const assembled = try staged(c, "assembled");
    const t = twinkit.find(try c.targets("taken"), TAKEN) orelse return c.bad("the query taken does not hold " ++ TAKEN, .{});
    const deps = (try c.strings(t, "buck.deps")) orelse return c.bad("the query taken gives " ++ TAKEN ++ " no buck.deps", .{});
    const found = try findings(c.a, stage, assembled, deps);
    if (found.len == 0) return .{ .accepted = PASSED };
    return .{ .refused = try std.fmt.allocPrint(c.a, "{d} case(s) failed:\n  {s}", .{ found.len, try std.mem.join(c.a, "\n  ", found) }) };
}
