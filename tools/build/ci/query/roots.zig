//! ci_roots: the files targets.bxl:generate writes (the committed roots of `//ci:pr`, ci/roots.bzl),
//! read from buildrules queries of the graph instead of Buck2's configured graph (README.md).
//!
//! This file is the twin (`twin`, run by ci_roots_main.zig) and the module `ci_roots` that other
//! twins of the check set import by name. What it exports:
//!
//!   scopeQueries   the query of each cell of a scope, as ci_graph.bzl's check_nodes builds its uquery
//!   platformQuery  the query of the platform's neighbourhood
//!   platformConstraints   the constraint values of the platform the checkout builds for
//!   checks         the targets of the scope queries that are checks (not sources, compatible)
//!   roots          the checks no other check depends on, each marked as a test root or not
//!   isTest         whether a check is a test kind that declares `labels`
//!   rootFiles      the files of the roots, as targets.bxl:generate names them under its directory
//!   closure        the labels a target reaches through `buck.deps` within a cell
//!
//! The data file holds, from tools/build/ci/rules.bzl and ci_graph.bzl:
//!
//!   universe <TAB> <pattern>          a row of UNIVERSE
//!   excluded <TAB> <pattern>          the pattern of a row of EXCLUDED
//!   aggregate <TAB> <label>           AGGREGATE
//!   source_kind <TAB> <kind>          a row of SOURCE_KINDS
//!   registration_kind <TAB> <name>    a row of REGISTRATION_KINDS
//!   naming_kind <TAB> <name>          a row of NAMING_KINDS
//!   platform <TAB> <label>            the platform the checkout's targets are configured for
//!
//! A uquery cannot configure a target, so three things of the BXL script's cquery are read from the
//! unconfigured graph: a target is compatible when its `target_compatible_with` is a list of
//! constraints the platform has, or a `select` (which counts as compatible, whatever branch the
//! platform takes); a dependency is every label of `buck.deps`, every branch of a `select`
//! included; and Buck2 runs a check as a test when its kind holds `test` and it declares `labels`
//! (the test rules of this graph declare it, the other rules whose names hold `test` do not).
const std = @import("std");
const twinkit = @import("twinkit");
const Allocator = std.mem.Allocator;
const Ctx = twinkit.Ctx;
const Error = twinkit.Error;
const Query = twinkit.Query;
const Target = twinkit.Target;

/// The attributes the scope queries print.
pub const SCOPE_ATTRS = "^(buck\\.type|buck\\.deps|labels|target_compatible_with)$";
/// The attributes the platform query prints.
pub const PLATFORM_ATTRS = "^(buck\\.type|actual|constraint_values)$";
/// The name of the platform query.
pub const PLATFORM_QUERY = "platform";
/// The directories of the two trees `root_files` (roots.bzl) fills.
pub const ROOTS_DIR = "roots";
pub const TEST_ROOTS_DIR = "test_roots";

/// A root of the check set and whether Buck2 runs it as a test.
pub const Root = struct { label: []const u8, test_root: bool };

fn contains(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn byLabel(_: void, x: Target, y: Target) bool {
    return std.mem.lessThan(u8, x.label, y.label);
}

fn isCellChar(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '-';
}

/// The cell a pattern names: the name before its first `//`, whatever the pattern holds before it
/// (`attrregexfilter(name, 'x', komira//a:)` names `komira`); null when no cell is there.
pub fn cellOf(pattern: []const u8) ?[]const u8 {
    const sep = std.mem.indexOf(u8, pattern, "//") orelse return null;
    var start = sep;
    while (start > 0 and isCellChar(pattern[start - 1])) start -= 1;
    if (start == sep) return null;
    return pattern[start..sep];
}

/// The rule name of a kind: the part after its last `:` (`prelude//core_rules.bzl:filegroup` and
/// `filegroup` are both `filegroup`).
pub fn shortKind(kind: []const u8) []const u8 {
    const colon = std.mem.lastIndexOfScalar(u8, kind, ':') orelse return kind;
    return kind[colon + 1 ..];
}

fn kindOf(c: *Ctx, t: Target) Error![]const u8 {
    return shortKind(twinkit.stringAttr(t, "buck.type") orelse return c.bad("{s} has no buck.type", .{t.label}));
}

/// The scope queries of `scope` (rows of UNIVERSE): one per cell its rows name, in the order the
/// cells first appear, named `scope_<cell>`. Each is check_nodes' expression restricted to the
/// cell: the cell's rows, each in parentheses, joined by ` + `; less the aggregate's package when
/// the aggregate is in the cell; less each pattern of `excluded` that names the cell.
pub fn scopeQueries(c: *Ctx, scope: []const []const u8, aggregate: []const u8, excluded: []const []const u8) Error![]const Query {
    const colon = std.mem.indexOfScalar(u8, aggregate, ':') orelse return c.bad("the aggregate `{s}` is not a label", .{aggregate});
    const agg_cell = cellOf(aggregate) orelse return c.bad("the aggregate `{s}` names no cell", .{aggregate});
    const package = try std.fmt.allocPrint(c.a, "{s}:", .{aggregate[0..colon]});
    const row_cells = try c.a.alloc([]const u8, scope.len);
    var cells: std.ArrayList([]const u8) = .empty;
    for (scope, row_cells) |row, *rc| {
        rc.* = cellOf(row) orelse return c.bad("the universe row `{s}` names no cell", .{row});
        if (!contains(cells.items, rc.*)) try cells.append(c.a, rc.*);
    }
    var out: std.ArrayList(Query) = .empty;
    for (cells.items) |cell| {
        var terms: std.ArrayList([]const u8) = .empty;
        for (scope, row_cells) |row, rc| if (std.mem.eql(u8, rc, cell)) try terms.append(c.a, try std.fmt.allocPrint(c.a, "({s})", .{row}));
        var expr = try std.fmt.allocPrint(c.a, "({s})", .{try std.mem.join(c.a, " + ", terms.items)});
        if (std.mem.eql(u8, agg_cell, cell)) expr = try std.fmt.allocPrint(c.a, "{s} - {s}", .{ expr, package });
        for (excluded) |p| {
            const pc = cellOf(p) orelse return c.bad("the excluded pattern `{s}` names no cell", .{p});
            if (std.mem.eql(u8, pc, cell)) expr = try std.fmt.allocPrint(c.a, "{s} - ({s})", .{ expr, p });
        }
        try out.append(c.a, .{
            .name = try std.fmt.allocPrint(c.a, "scope_{s}", .{cell}),
            .cell = cell,
            .attrs = SCOPE_ATTRS,
            .expr = expr,
        });
    }
    return out.items;
}

/// The constraint values of `platform`, read from the query `query` of `deps(<platform>, 1)`
/// (PLATFORM_ATTRS): an alias is followed to the platform it names.
pub fn platformConstraints(c: *Ctx, query: []const u8, platform: []const u8) Error![]const []const u8 {
    const all = try c.targets(query);
    var label = platform;
    var hops: usize = 0;
    while (hops <= all.len) : (hops += 1) {
        const t = twinkit.find(all, label) orelse return c.bad("the query {s} holds no {s}", .{ query, label });
        if (std.mem.eql(u8, try kindOf(c, t), "alias")) {
            label = twinkit.stringAttr(t, "actual") orelse return c.bad("the alias {s} has no actual", .{label});
            continue;
        }
        return (try c.strings(t, "constraint_values")) orelse c.bad("{s} has no constraint_values", .{label});
    }
    return c.bad("the aliases of {s} do not end in a platform", .{platform});
}

/// Whether `t` builds for a platform of `constraints`: its `target_compatible_with` is absent, a
/// `select`, or a list of constraints the platform all has.
fn compatible(c: *Ctx, t: Target, constraints: []const []const u8) Error!bool {
    const v = t.attrs.get("target_compatible_with") orelse return true;
    const list = switch (v) {
        .array => |l| l,
        .object => return true,
        else => return c.bad("the target_compatible_with of {s} is neither a list nor a select", .{t.label}),
    };
    for (list.items) |x| {
        const s = switch (x) {
            .string => |s| s,
            else => return c.bad("the target_compatible_with of {s} is not a list of strings", .{t.label}),
        };
        if (!contains(constraints, s)) return false;
    }
    return true;
}

fn isSource(source_kinds: []const []const u8, kind: []const u8) bool {
    for (source_kinds) |s| if (std.mem.eql(u8, shortKind(s), kind)) return true;
    return false;
}

fn depsOf(c: *Ctx, t: Target) Error![]const []const u8 {
    return (try c.strings(t, "buck.deps")) orelse &.{};
}

/// The checks of the scope queries `names`, sorted by label: the targets whose kind is not one of
/// the data's `source_kind` rows and that are compatible with a platform of `constraints`.
pub fn checks(c: *Ctx, names: []const []const u8, constraints: []const []const u8) Error![]const Target {
    const sources = try c.values("source_kind");
    var out: std.ArrayList(Target) = .empty;
    for (names) |name| for (try c.targets(name)) |t| {
        const kind = try kindOf(c, t);
        if (isSource(sources, kind)) continue;
        if (try compatible(c, t, constraints)) try out.append(c.a, t);
    };
    std.mem.sort(Target, out.items, {}, byLabel);
    return out.items;
}

/// Whether Buck2 runs `t` as a test: its kind holds `test` and it declares `labels`.
pub fn isTest(c: *Ctx, t: Target) Error!bool {
    return isTestKind(try kindOf(c, t), t);
}

fn isTestKind(kind: []const u8, t: Target) bool {
    return std.mem.indexOf(u8, kind, "test") != null and t.attrs.contains("labels");
}

/// The roots of `cs` (`checks`' answer), sorted by label: the checks no other check depends on.
/// The dependencies of a check of a `registration_kind` or a `naming_kind` row do not count.
pub fn roots(c: *Ctx, cs: []const Target) Error![]const Root {
    const registrations = try c.values("registration_kind");
    const naming = try c.values("naming_kind");
    var depended = std.StringHashMap(void).init(c.a);
    const kinds = try c.a.alloc([]const u8, cs.len);
    for (cs, kinds) |t, *kind| {
        kind.* = try kindOf(c, t);
        if (contains(registrations, kind.*) or contains(naming, kind.*)) continue;
        for (try depsOf(c, t)) |d| try depended.put(d, {});
    }
    // Room for every check, so adding one cannot fail.
    var out = try std.ArrayList(Root).initCapacity(c.a, cs.len);
    for (cs, kinds) |t, kind| {
        if (depended.contains(t.label)) continue;
        out.appendAssumeCapacity(.{ .label = t.label, .test_root = isTestKind(kind, t) });
    }
    return out.items;
}

/// The paths targets.bxl:generate writes under its directory, sorted: `test_roots/<cell>/<package>:<name>`
/// for a root run as a test, `roots/...` for any other.
pub fn rootFiles(c: *Ctx, rs: []const Root) Error![]const []const u8 {
    const out = try c.a.alloc([]const u8, rs.len);
    for (rs, out) |r, *o| {
        const sep = std.mem.indexOf(u8, r.label, "//") orelse return c.bad("the label {s} names no cell", .{r.label});
        o.* = try std.fmt.allocPrint(c.a, "{s}/{s}/{s}", .{ if (r.test_root) TEST_ROOTS_DIR else ROOTS_DIR, r.label[0..sep], r.label[sep + 2 ..] });
    }
    std.mem.sort([]const u8, out, {}, lessThan);
    return out;
}

/// The labels `start` reaches through `buck.deps`, itself included, sorted, over `targets` (a
/// query's answer): a label outside the cell `prefix` (`komira//`) is not followed, as a store
/// holds one cell.
pub fn closure(c: *Ctx, targets: []const Target, start: []const u8, prefix: []const u8) Error![]const []const u8 {
    // The set keeps the order labels were reached in, which the walk follows.
    var seen = std.StringArrayHashMap(void).init(c.a);
    try seen.put(start, {});
    var i: usize = 0;
    while (i < seen.count()) : (i += 1) {
        const label = seen.keys()[i];
        const t = twinkit.find(targets, label) orelse return c.bad("the query holds no {s}", .{label});
        for (try depsOf(c, t)) |d| {
            if (std.mem.startsWith(u8, d, prefix)) try seen.put(d, {});
        }
    }
    const out = try c.a.dupe([]const u8, seen.keys());
    std.mem.sort([]const u8, out, {}, lessThan);
    return out;
}

/// The query of the platform's neighbourhood, `deps(<platform>, 1)` (PLATFORM_ATTRS), in the
/// platform's cell.
pub fn platformQuery(c: *Ctx, platform: []const u8) Error!Query {
    const cell = cellOf(platform) orelse return c.bad("the platform `{s}` names no cell", .{platform});
    return .{
        .name = PLATFORM_QUERY,
        .cell = cell,
        .attrs = PLATFORM_ATTRS,
        .expr = try std.fmt.allocPrint(c.a, "deps({s}, 1)", .{platform}),
    };
}

fn queries(c: *Ctx) Error![]const Query {
    const platform = try c.one("platform");
    const scope = try scopeQueries(c, try c.values("universe"), try c.one("aggregate"), try c.values("ci_excluded"));
    const out = try c.a.alloc(Query, scope.len + 1);
    @memcpy(out[0..scope.len], scope);
    out[scope.len] = try platformQuery(c, platform);
    return out;
}

fn answer(c: *Ctx) Error!twinkit.Verdict {
    const constraints = try platformConstraints(c, PLATFORM_QUERY, try c.one("platform"));
    const scope = try scopeQueries(c, try c.values("universe"), try c.one("aggregate"), try c.values("ci_excluded"));
    const names = try c.a.alloc([]const u8, scope.len);
    for (scope, names) |q, *n| n.* = q.name;
    const files = try rootFiles(c, try roots(c, try checks(c, names, constraints)));
    var size: usize = 0;
    for (files) |f| size += f.len + 1;
    const text = try c.a.alloc(u8, size);
    var at: usize = 0;
    for (files) |f| {
        @memcpy(text[at..][0..f.len], f);
        text[at + f.len] = '\n';
        at += f.len + 1;
    }
    return .{ .accepted = text };
}

/// The twin of targets.bxl:generate.
pub const twin: twinkit.Twin = .{ .name = "ci_roots", .queries = queries, .answer = answer };
