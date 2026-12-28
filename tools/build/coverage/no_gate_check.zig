//! no_gate_check: the verdict of no_gate.bxl, read from the output of a buildrules query instead of
//! Buck2's configured graph (tools/build/side_by_side/README.md).
//!
//!   no_gate_check --query <file> --ledger <file>
//!
//! <query> is what
//!
//!   buildrules uquery 'komira//...' --json --output-attribute '^(buck\.type|buck\.deps|coverage_gate)$'
//!
//! prints over a graph store that `buildrules graph from-buck2` made from
//! `buck2 uquery --output-all-attributes --json '//...' -c komira.coverage=true`. <ledger> holds a
//! line `ledger<TAB><label>` for each row of COVERAGE_NO_GATE and `ceiling<TAB><label>` for each of
//! COVERAGE_NO_GATE_CEILING (policy.bzl); the side-by-side tools write it.
//!
//! no_gate.bxl takes the Mojo libraries of `cquery deps(cov_gate)`. A graph store holds one cell,
//! and buildrules' deps() stops at the first label of another cell, so here the closure is walked
//! over each target's `buck.deps` within the `komira//` cell. Buck2's own
//! `uquery deps(cov_gate, -1, first_order_deps() intersect komira//...)` gives the same libraries.
//! The checks then run in no_gate.bxl's order, each with its message.
//!
//! Exit 0: no_gate.bxl's line, on stdout. Exit 3 (Buck2's exit for no_gate.bxl's fail()): its
//! message, on stderr. Exit 2: usage. Exit 1: the query or the ledger cannot be read.
const std = @import("std");

pub const EXIT_OK = 0;
pub const EXIT_INPUT = 1;
pub const EXIT_USAGE = 2;
pub const EXIT_REFUSED = 3;

pub const GATE_DIR = "komira//tools/build/coverage:cov_gate";
pub const CELL = "komira//";
pub const LIBRARY_KIND = "mojo_library_rule";

/// A row of the ledger: a library's label and its package (the label up to its last `:`).
pub const Row = struct { label: []const u8, package: []const u8 };

/// The ledger's rows and its frozen list.
pub const Ledger = struct { rows: []const Row, ceiling: []const []const u8 };

/// What no_gate.bxl says: its line, or the message it fails with; or that an input is not what it
/// should be, with why.
pub const Verdict = union(enum) { accepted: []const u8, refused: []const u8, bad_input: []const u8 };

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn rowLessThan(_: void, x: Row, y: Row) bool {
    return std.mem.lessThan(u8, x.label, y.label);
}

fn contains(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

fn join(a: std.mem.Allocator, list: []const []const u8) ![]const u8 {
    return std.mem.join(a, ", ", list);
}

/// The ledger file's lines, or null when one is not `ledger<TAB>label` or `ceiling<TAB>label`, a
/// label being `<cell>//<package>:<name>`.
pub fn parseLedger(a: std.mem.Allocator, text: []const u8) !?Ledger {
    var rows: std.ArrayList(Row) = .empty;
    var ceiling: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        if (line.len == 0) continue;
        const tab = std.mem.indexOfScalar(u8, line, '\t') orelse return null;
        const kind = line[0..tab];
        const label = line[tab + 1 ..];
        const sep = std.mem.indexOf(u8, label, "//") orelse return null;
        const colon = std.mem.lastIndexOfScalar(u8, label, ':') orelse return null;
        if (colon < sep or colon + 1 == label.len) return null;
        if (std.mem.eql(u8, kind, "ledger")) {
            try rows.append(a, .{ .label = label, .package = label[0..colon] });
        } else if (std.mem.eql(u8, kind, "ceiling")) {
            try ceiling.append(a, label);
        } else return null;
    }
    return .{ .rows = rows.items, .ceiling = ceiling.items };
}

/// A target's attributes as an object, or null.
fn attrsOf(v: std.json.Value) ?std.json.ObjectMap {
    return switch (v) {
        .object => |o| o,
        else => null,
    };
}

/// A string attribute, or null when it is absent or not a string.
fn stringAttr(attrs: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = attrs.get(key) orelse return null;
    return switch (v) {
        .string => |s| s,
        else => null,
    };
}

/// The labels of `buck.deps`, or null when it is not a list of strings. An absent one is empty.
fn depsOf(a: std.mem.Allocator, attrs: std.json.ObjectMap) !?[]const []const u8 {
    const v = attrs.get("buck.deps") orelse return &.{};
    const list = switch (v) {
        .array => |l| l,
        else => return null,
    };
    var out: std.ArrayList([]const u8) = .empty;
    for (list.items) |d| switch (d) {
        .string => |s| try out.append(a, s),
        else => return null,
    };
    return out.items;
}

/// A bad input's message: `parts` joined. One function, not one per message format.
fn bad(a: std.mem.Allocator, parts: []const []const u8) error{OutOfMemory}!Verdict {
    return .{ .bad_input = try std.mem.concat(a, u8, parts) };
}

/// A target of the closure and its attributes.
const Node = struct { label: []const u8, attrs: std.json.ObjectMap };

/// no_gate.bxl's verdict over `query`, the JSON of the buildrules query, and the ledger.
pub fn verdict(a: std.mem.Allocator, query: []const u8, ledger: Ledger) error{OutOfMemory}!Verdict {
    const rows = try a.dupe(Row, ledger.rows);
    std.mem.sort(Row, rows, {}, rowLessThan);
    const want = try a.alloc([]const u8, rows.len);
    for (rows, want) |r, *w| w.* = r.label;
    var grown: std.ArrayList([]const u8) = .empty;
    for (want) |k| if (!contains(ledger.ceiling, k)) try grown.append(a, k);
    if (grown.items.len > 0) return .{ .refused = try std.fmt.allocPrint(a, "no_gate: the ledger COVERAGE_NO_GATE (tools/build/coverage/policy.bzl) only shrinks; these rows are not in its frozen list COVERAGE_NO_GATE_CEILING (tools/build/coverage/policy.bzl): {s}. Rather than add one, keep the library out of covcheck's closure", .{try join(a, grown.items)}) };

    const parsed = std.json.parseFromSliceLeaky(std.json.Value, a, query, .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return bad(a, &.{"the query is not JSON"}),
    };
    const obj = attrsOf(parsed) orelse return bad(a, &.{"the query is not a JSON object"});

    // The closure of the gate's directory within the cell, in the order it is reached.
    var closure: std.ArrayList(Node) = .empty;
    var seen = std.StringHashMap(void).init(a);
    const start = obj.get(GATE_DIR) orelse return bad(a, &.{ "the query holds no ", GATE_DIR });
    try closure.append(a, .{ .label = GATE_DIR, .attrs = attrsOf(start) orelse return bad(a, &.{ "the attributes of ", GATE_DIR, " are not an object" }) });
    try seen.put(GATE_DIR, {});
    var i: usize = 0;
    while (i < closure.items.len) : (i += 1) {
        const node = closure.items[i];
        const deps = (try depsOf(a, node.attrs)) orelse return bad(a, &.{ "the buck.deps of ", node.label, " are not a list of labels" });
        for (deps) |d| {
            if (!std.mem.startsWith(u8, d, CELL) or seen.contains(d)) continue;
            const v = obj.get(d) orelse return bad(a, &.{ node.label, " depends on ", d, ", which the query does not hold" });
            try seen.put(d, {});
            try closure.append(a, .{ .label = d, .attrs = attrsOf(v) orelse return bad(a, &.{ "the attributes of ", d, " are not an object" }) });
        }
    }
    var libs: std.ArrayList(Node) = .empty;
    for (closure.items) |node| {
        const kind = stringAttr(node.attrs, "buck.type") orelse "";
        if (std.mem.eql(u8, kind, LIBRARY_KIND)) try libs.append(a, node);
    }
    const got = try a.alloc([]const u8, libs.items.len);
    for (libs.items, got) |n, *g| g.* = n.label;
    std.mem.sort([]const u8, got, {}, lessThan);

    var stale: std.ArrayList([]const u8) = .empty;
    var missing: std.ArrayList([]const u8) = .empty;
    for (want) |w| if (!contains(got, w)) try stale.append(a, w);
    for (got) |g| if (!contains(want, g)) try missing.append(a, g);
    if (stale.items.len > 0 or missing.items.len > 0) {
        const stale_part = if (stale.items.len > 0) try std.fmt.allocPrint(a, "rows naming no library of that closure (delete them): {s}; ", .{try join(a, stale.items)}) else "";
        const missing_part = if (missing.items.len > 0) try std.fmt.allocPrint(a, "libraries of that closure with no row (give each one, with its reason): {s}", .{try join(a, missing.items)}) else "";
        return .{ .refused = try std.fmt.allocPrint(a, "no_gate: the ledger COVERAGE_NO_GATE (tools/build/coverage/policy.bzl) must name exactly the Mojo libraries {s} depends on ({s}); {s}{s}", .{ GATE_DIR, try join(a, got), stale_part, missing_part }) };
    }

    // A library with a gate of its own: its `coverage_gate` is set (present and not null).
    var gated: std.ArrayList([]const u8) = .empty;
    for (libs.items) |node| {
        const gate = node.attrs.get("coverage_gate") orelse continue;
        if (gate != .null) try gated.append(a, node.label);
    }
    std.mem.sort([]const u8, gated.items, {}, lessThan);
    if (gated.items.len > 0) return .{ .refused = try std.fmt.allocPrint(a, "no_gate: these libraries are in the ledger but have a coverage gate of their own: {s}", .{try join(a, gated.items)}) };

    // Each one's gate `<name>_cov_gate` is a dependency of its conda package: rdeps(<package>:, gate, 1).
    var shipped: std.ArrayList([]const u8) = .empty;
    for (rows) |row| {
        const k = row.label;
        const gate = try std.fmt.allocPrint(a, "{s}_cov_gate", .{k});
        if (obj.get(gate) == null) return .{ .refused = try std.fmt.allocPrint(a, "Unknown target `{s}` from package `{s}`.", .{ gate[row.package.len + 1 ..], row.package }) };
        const in_package = try std.fmt.allocPrint(a, "{s}:", .{row.package});
        // Room for every target, so adding one cannot fail.
        var users = try std.ArrayList([]const u8).initCapacity(a, obj.count());
        for (obj.keys(), obj.values()) |label, node| {
            if (!std.mem.startsWith(u8, label, in_package)) continue;
            if (std.mem.eql(u8, label, gate)) {
                users.appendAssumeCapacity(label);
                continue;
            }
            const attrs = attrsOf(node) orelse return bad(a, &.{ "the attributes of ", label, " are not an object" });
            const deps = (try depsOf(a, attrs)) orelse return bad(a, &.{ "the buck.deps of ", label, " are not a list of labels" });
            if (contains(deps, gate)) users.appendAssumeCapacity(label);
        }
        std.mem.sort([]const u8, users.items, {}, lessThan);
        const conda = try std.fmt.allocPrint(a, "{s}_conda", .{k});
        if (!contains(users.items, conda)) return .{ .refused = try std.fmt.allocPrint(a, "no_gate: {s}'s gate {s}_cov_gate has no conda package waiting for it ({s} in its package depend on it); a library of the ledger is gated at what ships", .{ k, k, try join(a, users.items) }) };
        try shipped.append(a, conda);
    }
    return .{ .accepted = try std.fmt.allocPrint(a, "no_gate: the {d} libraries of the ledger are within its frozen list and exactly the Mojo libraries {s} depends on ({s}); none has a gate of its own; each one's `<name>_cov_gate` is waited for by its conda package ({s})\n", .{ want.len, GATE_DIR, try join(a, got), try join(a, shipped.items) }) };
}

pub const USAGE = "usage: no_gate_check --query <file> --ledger <file>\n";

/// The values of `--query` and `--ledger`, in either order, each once, and nothing else; or null.
pub fn flags(args: []const []const u8) ?[2][]const u8 {
    if (args.len != 4) return null;
    if (std.mem.eql(u8, args[0], "--query") and std.mem.eql(u8, args[2], "--ledger")) return .{ args[1], args[3] };
    if (std.mem.eql(u8, args[0], "--ledger") and std.mem.eql(u8, args[2], "--query")) return .{ args[3], args[1] };
    return null;
}

fn readInput(a: std.mem.Allocator, dir: std.fs.Dir, path: []const u8, err: *std.Io.Writer) !?[]const u8 {
    return dir.readFileAlloc(a, path, 1 << 31) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try err.print("no_gate_check: cannot read {s}: {s}\n", .{ path, @errorName(e) });
            return null;
        },
    };
}

/// The command line (without the program name) to an exit code, with stdout and stderr as given.
pub fn run(a: std.mem.Allocator, dir: std.fs.Dir, args: []const []const u8, out: *std.Io.Writer, err: *std.Io.Writer) !u8 {
    const f = flags(args) orelse {
        try err.writeAll(USAGE);
        return EXIT_USAGE;
    };
    const query = (try readInput(a, dir, f[0], err)) orelse return EXIT_INPUT;
    const ledger_text = (try readInput(a, dir, f[1], err)) orelse return EXIT_INPUT;
    const ledger = (try parseLedger(a, ledger_text)) orelse {
        try err.print("no_gate_check: {s}: each line is `ledger<TAB><label>` or `ceiling<TAB><label>`\n", .{f[1]});
        return EXIT_INPUT;
    };
    switch (try verdict(a, query, ledger)) {
        .accepted => |line| {
            try out.writeAll(line);
            return EXIT_OK;
        },
        .refused => |m| {
            try err.print("{s}\n", .{m});
            return EXIT_REFUSED;
        },
        .bad_input => |m| {
            try err.print("no_gate_check: {s}: {s}\n", .{ f[0], m });
            return EXIT_INPUT;
        },
    }
}
