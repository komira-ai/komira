//! ci_cases: the twin of tools/build/ci/cases.bxl:run for the cases that read the graph, read from
//! buildrules queries instead of Buck2's uquery and cquery (README.md).
//!
//! It answers `cases: table and real cases all passed`, or refuses with `<N> case(s) failed:` and
//! the failure of each case, in the order the script lists them:
//!
//!   the EXCLUDED rows       each row of rules.bzl EXCLUDED names a target (`_real_cases`)
//!   the aggregate's side    the checks, the roots and the guard over the fixture package
//!                           tools/build/ci/fixture (`_real_cases`)
//!   darwin_src              `real_cases` of release/darwin_src.bxl (darwin_src.zig `realCases`)
//!   the task trees          the roots, checks and closures of the task fixture trees and of the real
//!                           tasks package (`task_tree_cases` of tools/build/ci/tasks_cases.bzl)
//!
//! The data file holds what the Starlark files declare, one row per line. The keys of the ci_roots
//! twin (roots.zig) are read as it reads them, but for the two that darwin_src.zig reads under the
//! same name (its `excluded` rows hold a reason, its `regenerate` a command):
//!
//!   aggregate, source_kind, registration_kind, naming_kind, platform   as roots.zig
//!   ci_excluded <TAB> <pattern>    the pattern of a row of EXCLUDED (rules.bzl)
//!   ci_regenerate <TAB> <command>  REGENERATE (ci_graph.bzl)
//!   scope, kinds, path, regenerate, excluded, one_of_each   as darwin_src.zig
//!
//! The same remarks as roots.zig hold for the graph: a uquery cannot configure a target, so a
//! `select` counts as compatible and a dependency is every label of `buck.deps`.
const std = @import("std");
const twinkit = @import("twinkit");
const ci = @import("ci_roots");
const darwin_src = @import("darwin_src");
const Ctx = twinkit.Ctx;
const Error = twinkit.Error;
const Query = twinkit.Query;
const Target = twinkit.Target;

/// The scope of the script's fixture (tools/build/ci/cases.bxl `_SCOPE`) and its two aggregates.
const FIXTURE = "komira//tools/build/ci/fixture";
const FIXTURE_ROWS = [_][]const u8{
    FIXTURE ++ ":leaf_src",
    FIXTURE ++ ":lonely_src",
    FIXTURE ++ ":leaf",
    FIXTURE ++ ":mid",
    FIXTURE ++ ":top",
    FIXTURE ++ ":lonely",
};
const AGG_COMPLETE = FIXTURE ++ "/agg:agg_complete";
const AGG_MISSING = FIXTURE ++ "/agg:agg_missing";
const CHECKS = [_][]const u8{ FIXTURE ++ ":leaf", FIXTURE ++ ":lonely", FIXTURE ++ ":mid", FIXTURE ++ ":top" };
const ROOTS = [_][]const u8{ FIXTURE ++ ":lonely", FIXTURE ++ ":top" };
/// How the regeneration command of the guard's message starts (cases.bxl asserts it).
const FAIL_SAFE = "out=$(./buck2 bxl komira//tools/build/ci/targets.bxl:generate) && [ -d \"$out\" ] && [ \"$out\" != / ] && git rm ";
/// What a fail-safe command never holds: the bare command substitution.
const BARE = "\"$(./buck2";

/// The packages and targets of tools/build/ci/tasks_cases.bzl.
const TASKS = "komira//python/docs/tasks";
const BEFORE = "komira//python/docs/task_tree_fixture/before";
const AFTER = "komira//python/docs/task_tree_fixture/after";
const BEFORE_CHECKS = [_][]const u8{ "1-a", "2-b", "2-b__probe_x", "examples" };
const AFTER_CHECKS = [_][]const u8{ "1-a", "2-b", "2-b__probe_x", "3-c", "examples" };
const REAL_ROOTS = [_][]const u8{
    "examples_py311",
    "examples_py312",
    "examples_py314",
    "frames_only",
    "llms",
    "refuses_example_that_calls_sql",
    "refuses_example_that_is_not_python",
    "refuses_example_that_raises",
    "refuses_example_that_registers_a_table",
    "refuses_probe_that_runs",
    "refuses_probe_with_another_error",
    "refuses_wrong_expected_output",
};

/// The names of the queries.
pub const FIXTURE_SCOPE = "fixture_scope";
pub const FIXTURE_GRAPH = "fixture_graph";
pub const TASKS_BEFORE = "tasks_before";
pub const TASKS_AFTER = "tasks_after";
pub const TASKS_SCOPE = "tasks_scope";
pub const TASKS_GRAPH = "tasks_graph";
/// The query of the row `i` of EXCLUDED is `excluded_<i>`.
pub const EXCLUDED_PREFIX = "excluded_";

/// What the script prints when no case fails.
pub const PASSED = "cases: table and real cases all passed\n";

const Failures = std.ArrayList([]const u8);

/// The queries besides one per row of EXCLUDED: the fixture's two, the task trees' two, the real
/// package's two, the macOS list's and the platform's.
const FIXED_QUERIES = 8;
/// The most failures the cases besides the EXCLUDED rows and the macOS list give: five of the
/// fixture package, and of the task trees one for the root files, one root and two reach cases for
/// each of the two trees, and four of the real package.
const MOST_FAILURES = 5 + 1 + 2 * 3 + 4;

fn print(c: *Ctx, comptime fmt: []const u8, args: anytype) Error![]const u8 {
    return std.fmt.allocPrint(c.a, fmt, args);
}

fn contains(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

fn same(x: []const []const u8, y: []const []const u8) bool {
    if (x.len != y.len) return false;
    for (x, y) |a, b| if (!std.mem.eql(u8, a, b)) return false;
    return true;
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// `items` as Starlark prints a list of strings: `["a", "b"]`.
fn repr(c: *Ctx, items: []const []const u8) Error![]const u8 {
    const quoted = try c.a.alloc([]const u8, items.len);
    for (items, quoted) |s, *q| q.* = try print(c, "\"{s}\"", .{s});
    return print(c, "[{s}]", .{try join(c, quoted, ", ")});
}

fn join(c: *Ctx, items: []const []const u8, sep: []const u8) Error![]const u8 {
    return std.mem.join(c.a, sep, items);
}

/// The labels of `cs`, in their order.
fn labelsOf(c: *Ctx, cs: []const Target) Error![]const []const u8 {
    const out = try c.a.alloc([]const u8, cs.len);
    for (cs, out) |t, *o| o.* = t.label;
    return out;
}

/// The labels of `roots`, in their order.
fn rootLabels(c: *Ctx, rs: []const ci.Root) Error![]const []const u8 {
    const out = try c.a.alloc([]const u8, rs.len);
    for (rs, out) |r, *o| o.* = r.label;
    return out;
}

/// `<package>:<name>` for each of `names`.
fn named(c: *Ctx, package: []const u8, names: []const []const u8) Error![]const []const u8 {
    const out = try c.a.alloc([]const u8, names.len);
    for (names, out) |n, *o| o.* = try print(c, "{s}:{s}", .{ package, n });
    return out;
}

/// The name part of a label, after its colon.
fn nameOf(label: []const u8) []const u8 {
    const colon = std.mem.indexOfScalar(u8, label, ':') orelse return "";
    return label[colon + 1 ..];
}

/// `cs` without the package's `doc_tree` (tasks_cases.bzl `_without_doc_tree`).
fn withoutDocTree(c: *Ctx, cs: []const Target) Error![]const Target {
    var out = try std.ArrayList(Target).initCapacity(c.a, cs.len);
    for (cs) |t| if (!std.mem.eql(u8, nameOf(t.label), "doc_tree")) out.appendAssumeCapacity(t);
    return out.items;
}

fn renamed(qs: []const Query, name: []const u8) Query {
    var q = qs[0];
    q.name = name;
    return q;
}

fn queries(c: *Ctx) Error![]const Query {
    const aggregate = try c.one("aggregate");
    const excluded = try c.values("ci_excluded");
    var out = try std.ArrayList(Query).initCapacity(c.a, excluded.len + FIXED_QUERIES);
    out.appendAssumeCapacity(renamed(try ci.scopeQueries(c, &FIXTURE_ROWS, AGG_COMPLETE, &.{}), FIXTURE_SCOPE));
    out.appendAssumeCapacity(.{
        .name = FIXTURE_GRAPH,
        .cell = "komira",
        .attrs = "^(buck\\.type|buck\\.deps)$",
        .expr = "deps(" ++ AGG_COMPLETE ++ " + " ++ AGG_MISSING ++ ")",
    });
    out.appendAssumeCapacity(renamed(try ci.scopeQueries(c, &.{BEFORE ++ ":"}, aggregate, &.{}), TASKS_BEFORE));
    out.appendAssumeCapacity(renamed(try ci.scopeQueries(c, &.{AFTER ++ ":"}, aggregate, &.{}), TASKS_AFTER));
    out.appendAssumeCapacity(renamed(try ci.scopeQueries(c, &.{TASKS ++ ":"}, aggregate, excluded), TASKS_SCOPE));
    out.appendAssumeCapacity(.{ .name = TASKS_GRAPH, .cell = "komira", .attrs = ci.SCOPE_ATTRS, .expr = TASKS ++ ":" });
    for (excluded, 0..) |p, i| {
        out.appendAssumeCapacity(.{
            .name = try print(c, EXCLUDED_PREFIX ++ "{d}", .{i}),
            .cell = ci.cellOf(p) orelse return c.bad("the excluded pattern `{s}` names no cell", .{p}),
            .attrs = "",
            .expr = p,
        });
    }
    out.appendAssumeCapacity(try darwin_src.libraryQuery(c));
    out.appendAssumeCapacity(try ci.platformQuery(c, try c.one("platform")));
    return out.items;
}

/// The guard's failure text for the labels of `required` that `reached` lacks, or "" (ci_graph.bzl
/// `findings`).
fn findings(c: *Ctx, required: []const []const u8, reached: []const []const u8, aggregate: []const u8) Error![]const u8 {
    var missing = try std.ArrayList([]const u8).initCapacity(c.a, required.len);
    for (required) |l| if (!contains(reached, l)) missing.appendAssumeCapacity(l);
    if (missing.items.len == 0) return "";
    std.mem.sort([]const u8, missing.items, {}, lessThan);
    const shown = missing.items[0..@min(missing.items.len, 25)];
    return print(c, "{d} check target(s) are outside {s} (first {d}): {s}. Regenerate its list: {s}", .{
        missing.items.len,
        aggregate,
        shown.len,
        try join(c, shown, ", "),
        try c.one("ci_regenerate"),
    });
}

/// Each row of EXCLUDED names a target.
fn excludedRows(c: *Ctx, excluded: []const []const u8, out: *Failures) Error!void {
    for (excluded, 0..) |p, i| {
        if ((try c.labels(try print(c, EXCLUDED_PREFIX ++ "{d}", .{i}))).len == 0) {
            out.appendAssumeCapacity(try print(c, "real: the EXCLUDED row '{s}' names no target", .{p}));
        }
    }
}

/// The checks, roots and guard over the fixture package (`_real_cases`, its aggregate's side).
fn aggregateSide(c: *Ctx, constraints: []const []const u8, out: *Failures) Error!void {
    const cs = try ci.checks(c, &.{FIXTURE_SCOPE}, constraints);
    const got_checks = try labelsOf(c, cs);
    if (!same(got_checks, &CHECKS)) {
        out.appendAssumeCapacity(try print(c, "real: the checks of the scope (sources are none): {s}, wanted {s}", .{ try repr(c, got_checks), try repr(c, &CHECKS) }));
    }
    const got_roots = try rootLabels(c, try ci.roots(c, cs));
    if (!same(got_roots, &ROOTS)) {
        out.appendAssumeCapacity(try print(c, "real: roots of the checks: {s}, wanted {s}", .{ try repr(c, got_roots), try repr(c, &ROOTS) }));
    }
    const graph = try c.targets(FIXTURE_GRAPH);
    const complete = try findings(c, got_checks, try ci.closure(c, graph, AGG_COMPLETE, "komira//"), AGG_COMPLETE);
    if (complete.len > 0) out.appendAssumeCapacity(try print(c, "real: guard over the complete aggregate failed: {s}", .{complete}));
    const text = try findings(c, got_checks, try ci.closure(c, graph, AGG_MISSING, "komira//"), AGG_MISSING);
    if (std.mem.indexOf(u8, text, FIXTURE ++ ":lonely") == null or std.mem.indexOf(u8, text, "1 check target(s)") == null or std.mem.indexOf(u8, text, "targets.bxl:generate") == null) {
        out.appendAssumeCapacity(try print(c, "real: guard over an aggregate that leaves `lonely` out did not name it and the regeneration: '{s}'", .{text}));
    }
    // The command must assign the generator's output, check it is a directory other than `/`, and
    // delete the committed files only after that.
    const regenerate = try c.one("ci_regenerate");
    if (std.mem.indexOf(u8, text, regenerate) == null or !std.mem.startsWith(u8, regenerate, FAIL_SAFE) or std.mem.indexOf(u8, text, BARE) != null) {
        out.appendAssumeCapacity(try print(c, "real: the regeneration command in the guard message is not the fail-safe form: '{s}'", .{text}));
    }
}

/// The paths of the files only one of `x` and `y` names, sorted, each under `ci/` as roots.bzl names it.
fn filesDiffer(c: *Ctx, x: []const []const u8, y: []const []const u8) Error![]const []const u8 {
    var out = try std.ArrayList([]const u8).initCapacity(c.a, x.len + y.len);
    for (x) |p| if (!contains(y, p)) out.appendAssumeCapacity(try print(c, "ci/{s}", .{p}));
    for (y) |p| if (!contains(x, p)) out.appendAssumeCapacity(try print(c, "ci/{s}", .{p}));
    std.mem.sort([]const u8, out.items, {}, lessThan);
    return out.items;
}

/// The root files of the roots `labels` of `package`, written as the labels of the real tasks
/// package (`_as_real` and `root_files`), all as plain roots.
fn realFiles(c: *Ctx, package: []const u8, labels: []const []const u8) Error![]const []const u8 {
    const rs = try c.a.alloc(ci.Root, labels.len);
    for (labels, rs) |l, *r| r.* = .{ .label = try print(c, "{s}{s}", .{ TASKS, l[@min(l.len, package.len)..] }), .test_root = false };
    return ci.rootFiles(c, rs);
}

/// The checks of a query of a task tree, without its doc_tree.
fn treeChecks(c: *Ctx, query: []const u8, constraints: []const []const u8) Error![]const Target {
    return withoutDocTree(c, try ci.checks(c, &.{query}, constraints));
}

/// The tree of `package` has `:examples` for its one root.
fn treeRoots(c: *Ctx, package: []const u8, checks: []const Target, out: *Failures) Error!void {
    const examples = try print(c, "{s}:examples", .{package});
    const roots = try rootLabels(c, try ci.roots(c, checks));
    if (!same(roots, &.{examples})) {
        out.appendAssumeCapacity(try print(c, "tasks: the roots of {s} are {s}, wanted only {s}", .{ package, try repr(c, roots), examples }));
    }
}

/// The tree of `package` holds the checks `names`, and `:examples` reaches each of them.
fn treeReach(c: *Ctx, package: []const u8, query: []const u8, checks: []const Target, names: []const []const u8, out: *Failures) Error!void {
    const want = try named(c, package, names);
    const got = try labelsOf(c, checks);
    if (!same(got, want)) {
        out.appendAssumeCapacity(try print(c, "tasks: the checks of {s} are {s}, wanted {s}", .{ package, try repr(c, got), try repr(c, want) }));
    }
    const examples = try print(c, "{s}:examples", .{package});
    const reached = try ci.closure(c, try c.targets(query), examples, try print(c, "{s}:", .{package}));
    var lost = try std.ArrayList([]const u8).initCapacity(c.a, want.len);
    for (want) |l| if (!contains(reached, l)) lost.appendAssumeCapacity(l);
    if (lost.items.len > 0) {
        out.appendAssumeCapacity(try print(c, "tasks: {s} does not reach {s}", .{ examples, try join(c, lost.items, ", ") }));
    }
}

/// The roots, checks and closures of the task fixture trees and of the real tasks package
/// (`task_tree_cases`, but its selector part).
fn taskCases(c: *Ctx, constraints: []const []const u8, out: *Failures) Error!void {
    const before = try treeChecks(c, TASKS_BEFORE, constraints);
    const after = try treeChecks(c, TASKS_AFTER, constraints);
    const before_roots = try rootLabels(c, try ci.roots(c, before));
    const after_roots = try rootLabels(c, try ci.roots(c, after));
    const differ = try filesDiffer(c, try realFiles(c, BEFORE, before_roots), try realFiles(c, AFTER, after_roots));
    if (differ.len > 0) {
        out.appendAssumeCapacity(try print(c, "tasks: adding the task directory 3-c changed the root files {s}: the roots were {s}, then {s}", .{
            try join(c, differ, ", "),
            try repr(c, before_roots),
            try repr(c, after_roots),
        }));
    }
    try treeRoots(c, BEFORE, before, out);
    try treeRoots(c, AFTER, after, out);
    try treeReach(c, BEFORE, TASKS_BEFORE, before, &BEFORE_CHECKS, out);
    try treeReach(c, AFTER, TASKS_AFTER, after, &AFTER_CHECKS, out);

    const real = try treeChecks(c, TASKS_SCOPE, constraints);
    const got = try rootLabels(c, try ci.roots(c, real));
    const want = try named(c, TASKS, &REAL_ROOTS);
    if (!same(got, want)) {
        out.appendAssumeCapacity(try print(c, "tasks: the roots of {s} are {s}, wanted {s}: a task's target must be reached from :examples, not be a row of its own", .{ TASKS, try repr(c, got), try repr(c, want) }));
    }
    // :examples and :pages are not roots of their own: the root :llms reaches both.
    const graph = try c.targets(TASKS_GRAPH);
    const prefix = TASKS ++ ":";
    const via_llms = try ci.closure(c, graph, TASKS ++ ":llms", prefix);
    var unreached = try std.ArrayList([]const u8).initCapacity(c.a, 2);
    for ([_][]const u8{ TASKS ++ ":examples", TASKS ++ ":pages" }) |l| if (!contains(via_llms, l)) unreached.appendAssumeCapacity(l);
    if (unreached.items.len > 0) {
        out.appendAssumeCapacity(try print(c, "tasks: {s}:llms does not reach {s}, which then is no root of the check set", .{ TASKS, try join(c, unreached.items, ", ") }));
    }
    const reached = try ci.closure(c, graph, TASKS ++ ":examples", prefix);
    var lost = try std.ArrayList([]const u8).initCapacity(c.a, real.len);
    var per_task: usize = 0;
    for (real) |t| {
        const name = nameOf(t.label);
        if (name.len == 0 or !std.ascii.isDigit(name[0])) continue;
        per_task += 1;
        if (!contains(reached, t.label)) lost.appendAssumeCapacity(t.label);
    }
    if (per_task == 0) out.appendAssumeCapacity(try print(c, "tasks: {s} has no target of a task directory", .{TASKS}));
    if (lost.items.len > 0) {
        std.mem.sort([]const u8, lost.items, {}, lessThan);
        out.appendAssumeCapacity(try print(c, "tasks: {s}:examples does not reach {s}", .{ TASKS, try join(c, lost.items, ", ") }));
    }
}

fn answer(c: *Ctx) Error!twinkit.Verdict {
    const constraints = try ci.platformConstraints(c, ci.PLATFORM_QUERY, try c.one("platform"));
    const excluded = try c.values("ci_excluded");
    const darwin = try darwin_src.realCases(c);
    var out = try Failures.initCapacity(c.a, excluded.len + darwin.len + MOST_FAILURES);
    try excludedRows(c, excluded, &out);
    try aggregateSide(c, constraints, &out);
    out.appendSliceAssumeCapacity(darwin);
    try taskCases(c, constraints, &out);
    if (out.items.len == 0) return .{ .accepted = PASSED };
    return .{ .refused = try print(c, "{d} case(s) failed:\n  {s}", .{ out.items.len, try join(c, out.items, "\n  ") }) };
}

/// The twin of tools/build/ci/cases.bxl:run.
pub const twin: twinkit.Twin = .{ .name = "ci_cases", .queries = queries, .answer = answer };
