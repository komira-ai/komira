//! darwin_analysis: the twin of the part of release/darwin_analysis.bxl:check that needs no
//! configuration, read from a buildrules query of the graph instead of Buck2's configured graph
//! (README.md). What `check` does with a configured target (analysing it, comparing the platform of
//! each Zig tool it runs) stays with the script.
//!
//! It holds, in the script's order: each set label `check` configures is a target of the graph (else
//! Buck2's "Unknown target" message); the committed files of release/darwin_src are the library
//! list's (else the script's refusal with the text of `darwin_src.findings`); and MUST_CHECK is
//! reached from those labels over `buck.deps` within the cell. A graph store holds one cell and
//! buildrules' deps() stops at the first label of another cell, so the closure is walked over each
//! target's `buck.deps`, which holds every branch of a select: a tool the script's configured walk
//! reaches is reached here, and not the other way round.
//!
//! The data file holds what darwin_libs.bzl declares, with the rows of darwin_src.zig:
//!   harness   DARWIN_PYTHON_HARNESS, a label per row
//!   npm       DARWIN_NPM, a label per row
//!   npm_set   DARWIN_NPM_SET
//!
//! `answer` prints, per label in the script's order, the line `check` prints with the label
//! unconfigured.
const std = @import("std");
const tk = @import("twinkit");
const darwin_src = @import("darwin_src");
const Ctx = tk.Ctx;
const Error = tk.Error;

/// The graph: every target of the cell, with its `buck.deps`.
pub const GRAPH = "graph";
const CELL_PREFIX = darwin_src.CELL ++ "//";

// The constants of release/darwin_analysis.bxl.
/// DARWIN_SET.
pub const DARWIN_SET = "komira//release:mopm_darwin_libs";
/// DARWIN_SRC_SET.
pub const DARWIN_SRC_SET = "komira//release:darwin_src_libs";
/// RELEASE_SET.
pub const RELEASE_SET = "komira//release:mopm_release_artifacts";
/// MUST_CHECK.
pub const MUST_CHECK = "komira//tools/build/mojo:so_exports";

fn queries(c: *Ctx) Error![]const tk.Query {
    const q = try c.a.alloc(tk.Query, 2);
    q[0] = try darwin_src.libraryQuery(c);
    q[1] = .{ .name = GRAPH, .cell = darwin_src.CELL, .attrs = "^buck\\.deps$", .expr = CELL_PREFIX ++ "..." };
    return q;
}

/// The message of a label that is no target: Buck2's for a label of a package that holds no such target.
fn unknown(c: *Ctx, label: []const u8) Error!tk.Verdict {
    const colon = std.mem.lastIndexOfScalar(u8, label, ':') orelse return c.bad("the label `{s}` is not `<package>:<name>`", .{label});
    return .{ .refused = try std.fmt.allocPrint(c.a, "Unknown target `{s}` from package `{s}`.", .{ label[colon + 1 ..], label[0..colon] }) };
}

/// Whether `goal` is reached from `roots` over `buck.deps` of the targets within the cell.
fn reaches(c: *Ctx, targets: []const tk.Target, roots: []const []const u8, goal: []const u8) Error!bool {
    // The labels reached, in the order they were first reached: the walk's queue.
    var seen: std.StringArrayHashMapUnmanaged(void) = .empty;
    for (roots) |r| try seen.put(c.a, r, {});
    var i: usize = 0;
    while (i < seen.count()) : (i += 1) {
        const t = tk.find(targets, seen.keys()[i]) orelse continue;
        for ((try c.strings(t, "buck.deps")) orelse continue) |d| {
            if (!std.mem.startsWith(u8, d, CELL_PREFIX)) continue;
            if (std.mem.eql(u8, d, goal)) return true;
            try seen.put(c.a, d, {});
        }
    }
    return false;
}

fn line(c: *Ctx, out: *std.ArrayList(u8), comptime what: []const u8, label: []const u8) Error!void {
    try out.appendSlice(c.a, try std.fmt.allocPrint(c.a, "darwin_analysis: {s} " ++ what ++ "\n", .{label}));
}

fn answer(c: *Ctx) Error!tk.Verdict {
    const t = try darwin_src.table(c);
    const libs = try c.labels(darwin_src.LIBRARIES);
    const targets = try c.targets(GRAPH);
    const harness = try c.values("harness");
    const npm = try c.values("npm");
    const npm_set = try c.one("npm_set");
    var out: std.ArrayList(u8) = .empty;
    // The three sets, the harness, the npm labels and the npm set.
    var roots = try std.ArrayList([]const u8).initCapacity(c.a, 4 + harness.len + npm.len);

    if (tk.find(targets, DARWIN_SET) == null) return unknown(c, DARWIN_SET);
    try line(c, &out, "configured and analysed", DARWIN_SET);
    roots.appendAssumeCapacity(DARWIN_SET);

    const text = try darwin_src.findings(c, t, libs, try c.files(t.path));
    if (text.len > 0) return .{ .refused = try std.fmt.allocPrint(c.a, "darwin_analysis: {s}", .{text}) };
    if (tk.find(targets, DARWIN_SRC_SET) == null) return unknown(c, DARWIN_SRC_SET);
    try line(c, &out, "is current, configured and analysed", DARWIN_SRC_SET);
    roots.appendAssumeCapacity(DARWIN_SRC_SET);

    if (tk.find(targets, RELEASE_SET) == null) return unknown(c, RELEASE_SET);
    try line(c, &out, "configured and analysed", RELEASE_SET);
    roots.appendAssumeCapacity(RELEASE_SET);

    const groups = [_][]const []const u8{ harness, npm };
    for (groups) |labels| {
        for (labels) |l| {
            if (tk.find(targets, l) == null) return unknown(c, l);
            try line(c, &out, "configured and analysed", l);
            roots.appendAssumeCapacity(l);
        }
    }

    if (tk.find(targets, npm_set) == null) return unknown(c, npm_set);
    try line(c, &out, "configured and analysed", npm_set);
    roots.appendAssumeCapacity(npm_set);

    if (!try reaches(c, targets, roots.items, MUST_CHECK)) return .{ .refused = try std.fmt.allocPrint(c.a, "darwin_analysis: the exec deps of the closure do not include {s}: the tool check did not reach the tools the actions run", .{MUST_CHECK}) };
    return .{ .accepted = out.items };
}

/// The twin of darwin_analysis.bxl:check, less what needs a configured target.
pub const twin: tk.Twin = .{ .name = "darwin_analysis_check", .queries = queries, .answer = answer };
