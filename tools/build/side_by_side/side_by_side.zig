//! side_by_side: runs BXL scripts, and their twins over a buildrules query of the graph, on the same
//! checkout, and fails on any difference the exclusions do not list (README.md).
//!
//!   side_by_side --tools <dir> --buck2 <path> --exclusions <file> --work <dir> [--set pr|macos]
//!
//! <tools> holds `buildrules` (the pinned release), each twin and the data files the twins read
//! (`:tools`). The current directory is the checkout. Each case is one configuration: the BXL script
//! runs under it, and so does `buck2 uquery --output-all-attributes --json <pattern>` of each cell
//! the twin reads, whose output `buildrules graph from-buck2` turns into a graph store that
//! `buildrules uquery` reads for the twin. The outcomes compared are what the scripts' callers
//! read: exit 0 and the lines on stdout, or exit 3 and the one message (for a BXL script, its
//! `error:` line, without `error: ` and `fail: `; for a twin, the first line of its stderr); for a
//! script that writes files, the paths of the files under the directory it prints. Any other exit
//! of any command fails the run. <work> starts empty: the directory a twin writes its files to is
//! made by the run, which ends with PathAlreadyExists where an earlier run left one.
//!
//! The set `pr` (the default; the pull request's check) runs check.bxl, no_gate.bxl and the cases of
//! PR_CASES; `macos` (release-macos.yml, which runs the macOS analysis) runs MACOS_CASES. The rerun
//! cases are chosen from the graph (`select`), one per rule that takes KOMIRA_RERUN, and the
//! refusals check.bxl makes. Exit 0: every case agrees, and each excluded difference occurs. Exit 1:
//! a case differs, an exclusion no longer occurs (it is stale), or a command failed. Exit 2: usage.
const std = @import("std");

pub const EXIT_SAME = 0;
pub const EXIT_DIFFERS = 1;
pub const EXIT_USAGE = 2;

pub const CELL = "komira";
pub const CHECK_BXL = "komira//tools/build/rerun/check.bxl:check";
pub const NO_GATE_BXL = "komira//tools/build/coverage/no_gate.bxl:check";
/// The value of `[komira] rerun` the cases are chosen under: a target whose `_rerun` holds it is
/// of a rule that reads `[komira] rerun`.
pub const SENTINEL = "komira//tools/build/side_by_side:select#1";
pub const RERUN_ATTRS = "^(buck\\.type|_rerun)$";
pub const NO_GATE_ATTRS = "^(buck\\.type|buck\\.deps|coverage_gate)$";

/// What a command did.
pub const Exec = struct { code: ?u8, stdout: []const u8, stderr: []const u8 };

/// How commands are run: the real one spawns them; the tests answer them.
pub const Runner = struct {
    ctx: *anyopaque,
    runFn: *const fn (ctx: *anyopaque, a: std.mem.Allocator, argv: []const []const u8) error{ OutOfMemory, CannotRun }!Exec,

    pub fn run(r: Runner, a: std.mem.Allocator, argv: []const []const u8) error{ OutOfMemory, CannotRun }!Exec {
        return r.runFn(r.ctx, a, argv);
    }
};

/// What a script or its twin said: the lines it printed, or the message it was refused with. Two
/// refusals agree on their first line (see `same`); the lines after it are printed, not compared.
pub const Outcome = union(enum) { accepted: []const u8, refused: []const u8 };

/// The outcome of a BXL script's run: stdout on exit 0; on exit 3 its `error:` line, without
/// `error: ` and the `fail: ` of a fail(). Null for anything else.
pub fn oldOutcome(e: Exec) ?Outcome {
    const code = e.code orelse return null;
    if (code == 0) return .{ .accepted = e.stdout };
    if (code != 3) return null;
    var it = std.mem.splitScalar(u8, e.stderr, '\n');
    while (it.next()) |line| {
        if (!std.mem.startsWith(u8, line, "error: ")) continue;
        const m = line["error: ".len..];
        return .{ .refused = if (std.mem.startsWith(u8, m, "fail: ")) m["fail: ".len..] else m };
    }
    return null;
}

/// The outcome of a twin's run: stdout on exit 0; on exit 3 its whole message, every line on
/// stderr, so a refusal names each case it failed. Null for anything else.
pub fn newOutcome(e: Exec) ?Outcome {
    const code = e.code orelse return null;
    if (code == 0) return .{ .accepted = e.stdout };
    if (code != 3) return null;
    return .{ .refused = std.mem.trimRight(u8, e.stderr, "\n") };
}

/// The first line of a refusal: the line a BXL fail() of the same message shows as its `error:`
/// line, the only line of it the script's run gives.
fn firstLine(s: []const u8) []const u8 {
    var it = std.mem.splitScalar(u8, s, '\n');
    return it.first();
}

/// Whether two outcomes agree: the same stdout, or refusals whose first lines are the same.
pub fn same(x: Outcome, y: Outcome) bool {
    return switch (x) {
        .accepted => |s| y == .accepted and std.mem.eql(u8, s, y.accepted),
        .refused => |s| y == .refused and std.mem.eql(u8, firstLine(s), firstLine(y.refused)),
    };
}

/// A rule whose targets the two may judge differently, with why.
pub const Exclusion = struct { kind: []const u8, reason: []const u8 };

/// A line of a case that writes files (the path of one file) that one side writes and the other
/// does not, with why.
pub const LineExclusion = struct { case: []const u8, line: []const u8, reason: []const u8 };

pub const Exclusions = struct { rules: []const Exclusion = &.{}, lines: []const LineExclusion = &.{} };

pub const EXCLUSIONS_FORM = "each line is `rule<TAB><buck.type><TAB><reason>` or `line<TAB><case><TAB><path><TAB><reason>`";

/// The exclusions file: `rule<TAB><buck.type><TAB><reason>` and
/// `line<TAB><case><TAB><path><TAB><reason>` lines; blank lines and lines starting with `#` are
/// skipped. Null when a line is of another form.
pub fn parseExclusions(a: std.mem.Allocator, text: []const u8) !?Exclusions {
    var rules: std.ArrayList(Exclusion) = .empty;
    var lines: std.ArrayList(LineExclusion) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        var cols = std.mem.splitScalar(u8, line, '\t');
        const what = cols.first();
        const first = cols.next() orelse return null;
        if (std.mem.eql(u8, what, "rule")) {
            const reason = cols.rest();
            if (first.len == 0 or reason.len == 0) return null;
            try rules.append(a, .{ .kind = first, .reason = reason });
            continue;
        }
        if (!std.mem.eql(u8, what, "line")) return null;
        const path = cols.next() orelse return null;
        const reason = cols.rest();
        if (first.len == 0 or path.len == 0 or reason.len == 0) return null;
        try lines.append(a, .{ .case = first, .line = path, .reason = reason });
    }
    return .{ .rules = rules.items, .lines = lines.items };
}

fn excluded(exclusions: []const Exclusion, kind: []const u8) ?[]const u8 {
    for (exclusions) |x| if (std.mem.eql(u8, x.kind, kind)) return x.reason;
    return null;
}

/// One case of check.bxl: a value of `[komira] rerun`. `reuse_graph`: the value is refused before
/// the graph is read (rerun_check parses it first), so the twin reads the first case's query.
pub const RerunCase = struct {
    name: []const u8,
    value: []const u8,
    /// The reason of the exclusion of its rule, for an excluded rule's case.
    exclusion: ?[]const u8 = null,
    /// Its rule, for an excluded rule's case.
    kind: []const u8 = "",
    reuse_graph: bool = false,
};

const Target = struct { label: []const u8, attrs: std.json.Value };

fn byLabel(_: void, x: Target, y: Target) bool {
    return std.mem.lessThan(u8, x.label, y.label);
}

/// The cases of check.bxl, chosen from `query`: the uquery JSON (`buck.type` and `_rerun`) of the
/// cell under `-c komira.rerun=SENTINEL`. Null when it is not a JSON object of objects.
pub fn select(a: std.mem.Allocator, query: []const u8, exclusions: []const Exclusion) error{OutOfMemory}!?[]const RerunCase {
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, a, query, .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    const obj = switch (parsed) {
        .object => |o| o,
        else => return null,
    };
    const targets = try a.alloc(Target, obj.count());
    for (obj.keys(), obj.values(), targets) |label, v, *tg| tg.* = .{ .label = label, .attrs = v };
    std.mem.sort(Target, targets, {}, byLabel);

    var kinds = std.StringArrayHashMap([]const u8).init(a);
    var no_rerun: ?[]const u8 = null;
    var other_cell: ?[]const u8 = null;
    for (targets) |tg| {
        const label = tg.label;
        const attrs = switch (tg.attrs) {
            .object => |o| o,
            else => return null,
        };
        const rerun = attrs.get("_rerun") orelse {
            if (no_rerun == null) no_rerun = label;
            continue;
        };
        const takes = rerun == .string and std.mem.eql(u8, rerun.string, SENTINEL);
        if (!takes) {
            if (other_cell == null) other_cell = label;
            continue;
        }
        const kind = switch (attrs.get("buck.type") orelse continue) {
            .string => |s| s,
            else => continue,
        };
        const slot = try kinds.getOrPut(kind);
        if (!slot.found_existing) slot.value_ptr.* = label;
    }

    // One case per excluded rule, and at most eight more: room for all of them at once.
    var cases = try std.ArrayList(RerunCase).initCapacity(a, kinds.count() + 8);
    var accepted = try std.ArrayList([]const u8).initCapacity(a, kinds.count());
    // The first case: the one whose graph the cases that never read one are given. Its value is
    // set below, once every rule's label is known.
    cases.appendAssumeCapacity(.{ .name = "one target of each rule that takes KOMIRA_RERUN", .value = "" });
    for (kinds.keys(), kinds.values()) |kind, label| {
        const value = try std.fmt.allocPrint(a, "{s}#1", .{label});
        if (excluded(exclusions, kind)) |reason| {
            cases.appendAssumeCapacity(.{ .name = try std.fmt.allocPrint(a, "a target of rule {s}, excluded", .{kind}), .value = value, .exclusion = reason, .kind = kind });
            continue;
        }
        accepted.appendAssumeCapacity(value);
    }
    cases.items[0].value = try std.mem.join(a, ",", accepted.items);
    if (no_rerun) |label| cases.appendAssumeCapacity(.{ .name = "a target whose rule takes no KOMIRA_RERUN", .value = try std.fmt.allocPrint(a, "{s}#1", .{label}) });
    if (other_cell) |label| cases.appendAssumeCapacity(.{ .name = "a target whose rule reads another cell's rerun", .value = try std.fmt.allocPrint(a, "{s}#1", .{label}) });
    cases.appendAssumeCapacity(.{ .name = "a target its package lacks", .value = "komira//tools/build/side_by_side:no_such_target#1" });
    cases.appendAssumeCapacity(.{ .name = "a package the cell lacks", .value = "komira//tools/build/side_by_side/no_such_package:t#1" });
    // The first accepted label without its `#1`.
    if (accepted.items.len > 0) cases.appendAssumeCapacity(.{ .name = "an entry with no #<n>", .value = accepted.items[0][0 .. accepted.items[0].len - "#1".len], .reuse_graph = true });
    cases.appendAssumeCapacity(.{ .name = "no value", .value = "", .reuse_graph = true });
    cases.appendAssumeCapacity(.{ .name = "a label with no cell", .value = "//tools/build/side_by_side:t#1", .reuse_graph = true });
    return cases.items;
}

/// How a case's two outcomes are compared.
pub const Compare = enum {
    /// The script prints a directory of files; the twin writes the same files with `--out`. The
    /// paths under the two directories are compared, each differing path on its own.
    files,
    /// The verdicts and their text: the stdout of an accepted run, the message of a refused one.
    verdict,
    /// The verdicts, and the message of a refused run; not the stdout of an accepted one (the
    /// script's names configured targets and counts what analysis reads, which the twin cannot).
    verdict_only,
};

/// A BXL script and its twin, which speaks twinkit's protocol (twinkit.zig).
pub const ListCase = struct {
    name: []const u8,
    script: []const u8,
    /// Buck2's flags of the case's configuration, for the script and for the graph alike.
    config: []const []const u8 = &.{},
    twin: []const u8,
    compare: Compare,
};

/// The data file every twin reads, in the tools directory: the Starlark constants the scripts load
/// (defs.bzl, `data`).
pub const DATA = "twins_data.tsv";

/// The cases of the pull request's check, beside check.bxl and no_gate.bxl.
pub const PR_CASES = [_]ListCase{
    .{ .name = "targets", .script = "komira//tools/build/ci/targets.bxl:generate", .twin = "ci_roots", .compare = .files },
    .{ .name = "darwin_src", .script = "komira//release/darwin_src.bxl:generate", .twin = "darwin_src_list", .compare = .files },
    .{ .name = "cases", .script = "komira//tools/build/ci/cases.bxl:run", .twin = "ci_cases_check", .compare = .verdict },
    .{ .name = "readme_e2e", .script = "komira//tools/build/readme_e2e/cases.bxl:run", .twin = "readme_e2e_cases_check", .compare = .verdict },
};

/// The cases of release-macos.yml: the macOS analysis, which the pull request's check never runs.
pub const MACOS_CASES = [_]ListCase{
    .{ .name = "darwin_analysis", .script = "komira//release/darwin_analysis.bxl:check", .config = &.{ "--config-file", "release/darwin_analysis.buckconfig" }, .twin = "darwin_analysis_check", .compare = .verdict_only },
};

/// The tree of `buck2 uquery` whose graph a twin's query of `cell` reads: the root cell's every
/// target; of the tests cell, the tree of `UNIVERSE` (tools/build/ci/rules.bzl), as the rest of that
/// cell fails by design. A store also holds each package outside the tree that a query names by a
/// label (storePatternOf).
pub const STORE_PATTERNS = [_][2][]const u8{
    .{ "komira", "//..." },
    .{ "tests", "tests//functional/..." },
};

pub const Set = enum { pr, macos };

pub const Config = struct {
    tools: []const u8,
    buck2: []const u8,
    work: []const u8,
    set: Set = .pr,
};

/// A line of a twin's `queries`: `<name><TAB><cell><TAB><attribute regex><TAB><expression>`.
pub const Query = struct { name: []const u8, cell: []const u8, attrs: []const u8, expr: []const u8 };

/// The queries a twin printed, or null when a line is not of that form or names no store's cell.
pub fn parseQueries(a: std.mem.Allocator, text: []const u8) !?[]const Query {
    var out: std.ArrayList(Query) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        if (line.len == 0) continue;
        var cols = std.mem.splitScalar(u8, line, '\t');
        const name = cols.first();
        const cell = cols.next() orelse return null;
        const attrs = cols.next() orelse return null;
        const expr = cols.rest();
        if (name.len == 0 or expr.len == 0 or storePattern(cell) == null) return null;
        try out.append(a, .{ .name = name, .cell = cell, .attrs = attrs, .expr = expr });
    }
    return out.items;
}

pub fn storePattern(cell: []const u8) ?[]const u8 {
    for (STORE_PATTERNS) |p| if (std.mem.eql(u8, p[0], cell)) return p[1];
    return null;
}

fn isLabelChar(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '-' or ch == '/' or ch == '.' or ch == ':';
}

/// The pattern of the store the queries of `cell` among `queries` read: the cell's tree
/// (storePattern), and ` + <cell>//<package>:` for each package outside that tree which a query
/// names by a label (`<cell>//<package>:<name>`), in the order they first appear. A script
/// subtracts such a label from its scope (a row of EXCLUDED in another tree of the cell) or queries
/// it alone, and Buck2 loads its package to do so; a store without the package has none, and
/// buildrules refuses the query. Null when `cell` has no store.
pub fn storePatternOf(a: std.mem.Allocator, cell: []const u8, queries: []const Query) !?[]const u8 {
    const base = storePattern(cell) orelse return null;
    // `//...` holds every package of the root cell: nothing is outside it.
    if (std.mem.startsWith(u8, base, "//")) return base;
    // `<cell>//<tree>/...`: a package is inside when it is `<tree>` or under `<tree>/`.
    const prefix = base[cell.len + 2 .. base.len - 3];
    const head = try std.fmt.allocPrint(a, "{s}//", .{cell});
    var extra: std.ArrayList([]const u8) = .empty;
    for (queries) |q| {
        if (!std.mem.eql(u8, q.cell, cell)) continue;
        var at: usize = 0;
        while (std.mem.indexOfPos(u8, q.expr, at, head)) |i| {
            at = i + head.len;
            if (i > 0 and (std.ascii.isAlphanumeric(q.expr[i - 1]) or q.expr[i - 1] == '_' or q.expr[i - 1] == '-')) continue;
            var end = at;
            while (end < q.expr.len and isLabelChar(q.expr[end])) end += 1;
            const token = q.expr[at..end];
            const colon = std.mem.indexOfScalar(u8, token, ':') orelse continue;
            const package = token[0..colon];
            const inside = std.mem.eql(u8, package, prefix[0 .. prefix.len - 1]) or std.mem.startsWith(u8, package, prefix);
            if (inside or contains(extra.items, package)) continue;
            try extra.append(a, package);
        }
    }
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, base);
    for (extra.items) |package| try out.print(a, " + {s}{s}:", .{ head, package });
    return out.items;
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn contains(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

/// A command that did not end as it must: the run fails, saying which and how.
pub const Failed = error{CommandFailed};

const Ctx = struct {
    a: std.mem.Allocator,
    cfg: Config,
    runner: Runner,
    out: *std.Io.Writer,
    /// The graph stores made so far: `<cell> <config...>` -> the store's directory.
    stores: std.StringArrayHashMapUnmanaged([]const u8) = .empty,

    fn tool(c: *Ctx, name: []const u8) ![]const u8 {
        return std.fs.path.join(c.a, &.{ c.cfg.tools, name });
    }

    fn path(c: *Ctx, dir: []const u8, name: []const u8) ![]const u8 {
        return std.fs.path.join(c.a, &.{ dir, name });
    }

    /// Runs `argv`; a command that cannot be started is reported and fails the run.
    fn exec(c: *Ctx, argv: []const []const u8) !Exec {
        return c.runner.run(c.a, argv) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.CannotRun => {
                try c.out.print("FAILED: cannot run {s}\n", .{argv[0]});
                return error.CommandFailed;
            },
        };
    }

    /// Runs `argv`, which must exit 0; its stdout.
    fn must(c: *Ctx, argv: []const []const u8) ![]const u8 {
        const e = try c.exec(argv);
        if (e.code) |code| if (code == 0) return e.stdout;
        try c.out.print("FAILED: {s} {s} did not exit 0; its stderr:\n{s}\n", .{ argv[0], argv[1], e.stderr });
        return error.CommandFailed;
    }

    /// Makes in `dir` the graph store of `cell` of the checkout under the Buck2 flags `config`
    /// (`buck2 uquery --output-all-attributes --json <pattern>`, then `buildrules graph
    /// from-buck2`); its path.
    fn makeStore(c: *Ctx, dir: []const u8, cell: []const u8, pattern: []const u8, config: []const []const u8) ![]const u8 {
        try std.fs.cwd().makePath(dir);
        const uquery = try c.path(dir, "uquery.json");
        const store_dir = try c.path(dir, "store");
        const argv = try std.mem.concat(c.a, []const u8, &.{ &.{ c.cfg.buck2, "uquery", "--output-all-attributes", "--json", pattern }, config });
        try std.fs.cwd().writeFile(.{ .sub_path = uquery, .data = try c.must(argv) });
        _ = try c.must(&.{ try c.tool("buildrules"), "graph", "from-buck2", "--uquery", uquery, "--cell", cell, "--trunk", "1", "--out", store_dir, "--repo", "." });
        return store_dir;
    }

    /// The JSON of `buildrules uquery 'komira//...'` printing `attrs`, over the graph of the
    /// checkout under `config`, made in `dir`; its path.
    fn graphQuery(c: *Ctx, dir: []const u8, config: []const u8, attrs: []const u8) ![]const u8 {
        const graph = try c.makeStore(dir, CELL, "//...", &.{ "-c", config });
        const query = try c.path(dir, "query.json");
        try std.fs.cwd().writeFile(.{ .sub_path = query, .data = try c.must(&.{ try c.tool("buildrules"), "uquery", "komira//...", "--store", graph, "--cell", CELL, "--json", "--output-attribute", attrs }) });
        return query;
    }

    /// The store of `cell` under `config` that `queries` read (storePatternOf), made once per run for
    /// each pattern.
    fn storeOf(c: *Ctx, cell: []const u8, config: []const []const u8, queries: []const Query) ![]const u8 {
        // parseQueries admits only the cells of STORE_PATTERNS.
        const pattern = (try storePatternOf(c.a, cell, queries)).?;
        const key = try std.mem.join(c.a, " ", try std.mem.concat(c.a, []const u8, &.{ &.{ cell, pattern }, config }));
        if (c.stores.get(key)) |s| return s;
        const dir = try c.path(try c.path(c.cfg.work, "stores"), try std.fmt.allocPrint(c.a, "{d}", .{c.stores.count()}));
        const s = try c.makeStore(dir, cell, pattern, config);
        try c.stores.put(c.a, key, s);
        return s;
    }

    /// The paths of the files under `root`, sorted, one per line; null when it cannot be listed.
    fn listing(c: *Ctx, root: []const u8) !?[]const []const u8 {
        var d = std.fs.cwd().openDir(root, .{ .iterate = true }) catch return null;
        defer d.close();
        var walker = try d.walk(c.a);
        defer walker.deinit();
        var out: std.ArrayList([]const u8) = .empty;
        while (walker.next() catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return null,
        }) |entry| {
            if (entry.kind != .directory) try out.append(c.a, try c.a.dupe(u8, entry.path));
        }
        std.mem.sort([]const u8, out.items, {}, lessThan);
        return out.items;
    }

    /// The listing of `root`, which a command of `which` printed or wrote; a run that cannot list
    /// it fails, naming it.
    fn mustList(c: *Ctx, root: []const u8, which: []const u8) ![]const []const u8 {
        return (try c.listing(root)) orelse {
            try c.out.print("FAILED: {s}: cannot list the directory {s}\n", .{ which, root });
            return error.CommandFailed;
        };
    }

    /// Runs one ListCase; true when it is as it must be.
    fn listCase(c: *Ctx, k: ListCase, exclusions: []const LineExclusion) !bool {
        const dir = try c.path(c.cfg.work, k.name);
        try std.fs.cwd().makePath(dir);
        const old_argv = try std.mem.concat(c.a, []const u8, &.{ &.{ c.cfg.buck2, "bxl" }, k.config, &.{k.script} });
        const old_exec = try c.exec(old_argv);
        var old_files: []const []const u8 = &.{};
        var old: Outcome = undefined;
        if (k.compare == .files) {
            const printed = std.mem.trim(u8, old_exec.stdout, " \n");
            if (old_exec.code == null or old_exec.code.? != 0 or printed.len == 0) {
                const code: i32 = if (old_exec.code) |x| x else -1;
                try c.out.print("FAILED: {s} exited {d} and printed no directory; its stderr:\n{s}\n", .{ k.script, code, old_exec.stderr });
                return error.CommandFailed;
            }
            old_files = try c.mustList(printed, k.script);
        } else old = try c.outcome(old_exec, k.script, c.cfg.buck2, oldOutcome);

        const twin = try c.tool(k.twin);
        const data = try c.tool(DATA);
        const queries = (try parseQueries(c.a, try c.must(&.{ twin, "queries", "--data", data }))) orelse {
            try c.out.print("FAILED: {s} queries printed a line that is not `<name><TAB><cell><TAB><attributes><TAB><expression>` of a cell with a store\n", .{twin});
            return error.CommandFailed;
        };
        // `<twin> answer --data <data>`, a `--query` of each query, and `--out <dir>` for files.
        const out_dir = try c.path(dir, "out");
        const argv = try c.a.alloc([]const u8, 4 + 2 * queries.len + 2);
        @memcpy(argv[0..4], &[_][]const u8{ twin, "answer", "--data", data });
        for (queries, 0..) |q, i| {
            const st = try c.storeOf(q.cell, k.config, queries);
            const file = try c.path(dir, try std.fmt.allocPrint(c.a, "{s}.json", .{q.name}));
            const query: []const []const u8 = &.{ try c.tool("buildrules"), "uquery", q.expr, "--store", st, "--cell", q.cell, "--json", "--output-attribute", q.attrs };
            // A query with no attribute prints labels: no --output-attribute.
            try std.fs.cwd().writeFile(.{ .sub_path = file, .data = try c.must(query[0 .. query.len - @as(usize, 2) * @intFromBool(q.attrs.len == 0)]) });
            argv[4 + 2 * i] = "--query";
            argv[5 + 2 * i] = try std.fmt.allocPrint(c.a, "{s}={s}", .{ q.name, file });
        }
        argv[argv.len - 2] = "--out";
        argv[argv.len - 1] = out_dir;
        if (k.compare != .files) {
            const new = try c.outcome(try c.exec(argv[0 .. argv.len - 2]), k.twin, twin, newOutcome);
            const agree = switch (k.compare) {
                .verdict_only => switch (old) {
                    .accepted => new == .accepted,
                    .refused => same(old, new),
                },
                else => same(old, new),
            };
            return c.report(k.name, k.script, old, new, null, agree);
        }
        // Made here, so files of an earlier run in the same --work are never counted.
        try std.fs.cwd().makeDir(out_dir);
        _ = try c.must(argv);
        return c.compareFiles(k.name, old_files, try c.mustList(out_dir, twin), exclusions);
    }

    /// Reports the paths only one side wrote; true when each is excluded and each exclusion of the
    /// case names one.
    fn compareFiles(c: *Ctx, name: []const u8, old: []const []const u8, new: []const []const u8, exclusions: []const LineExclusion) !bool {
        var ok = true;
        var differences: usize = 0;
        for ([2][]const []const u8{ old, new }, [2][]const []const u8{ new, old }, [2][]const u8{ "the BXL script", "the buildrules twin" }) |mine, theirs, who| {
            for (mine) |line| {
                if (contains(theirs, line)) continue;
                differences += 1;
                const why = for (exclusions) |x| {
                    if (std.mem.eql(u8, x.case, name) and std.mem.eql(u8, x.line, line)) break x.reason;
                } else null;
                if (why) |reason| {
                    try c.out.print("excluded: {s}: {s} (only {s} writes it)\n  exclusion: {s}\n", .{ name, line, who, reason });
                } else {
                    try c.out.print("DIFFERS: {s}: {s} (only {s} writes it)\n", .{ name, line, who });
                    ok = false;
                }
            }
        }
        for (exclusions) |x| {
            if (!std.mem.eql(u8, x.case, name) or contains(old, x.line) != contains(new, x.line)) continue;
            try c.out.print("STALE EXCLUSION: {s}: {s} is written by both or by neither\n", .{ name, x.line });
            ok = false;
        }
        try c.out.print("{s}: {s} ({d} files by the BXL script, {d} by the twin, {d} differ)\n", .{ if (ok) "same" else "DIFFERS", name, old.len, new.len, differences });
        return ok;
    }

    fn outcome(c: *Ctx, e: Exec, which: []const u8, argv0: []const u8, f: *const fn (Exec) ?Outcome) !Outcome {
        return f(e) orelse {
            const code: i32 = if (e.code) |x| x else -1;
            try c.out.print("FAILED: {s} ({s}) exited {d}, neither a verdict nor a refusal; its stderr:\n{s}\n", .{ which, argv0, code, e.stderr });
            return error.CommandFailed;
        };
    }

    /// Prints the case's result; true when it is as it must be.
    fn report(c: *Ctx, name: []const u8, value: []const u8, old: Outcome, new: Outcome, exclusion: ?[]const u8, agree: bool) !bool {
        const ok = agree != (exclusion != null);
        const tag = if (exclusion != null) (if (agree) "STALE EXCLUSION" else "excluded") else (if (agree) "same" else "DIFFERS");
        try c.out.print("{s}: {s} ({s})\n", .{ tag, name, value });
        if (exclusion) |why| try c.out.print("  exclusion: {s}\n", .{why});
        if (!agree or exclusion != null) {
            try c.side("  BXL:        ", old);
            try c.side("  buildrules: ", new);
        }
        return ok;
    }

    /// Prints one side's outcome after `lead`, every line of it, the lines after the first indented
    /// under it.
    fn side(c: *Ctx, lead: []const u8, o: Outcome) !void {
        const text = std.mem.trimRight(u8, switch (o) {
            inline else => |s| s,
        }, "\n");
        try c.out.print("{s}{s}: ", .{ lead, @tagName(o) });
        var it = std.mem.splitScalar(u8, text, '\n');
        try c.out.print("{s}\n", .{it.first()});
        while (it.next()) |line| try c.out.print("{s}{s}\n", .{ " " ** 14, line });
    }
};

/// The cases of a set, beside check.bxl and no_gate.bxl for `pr`.
pub fn casesOf(set: Set) []const ListCase {
    return switch (set) {
        .pr => &PR_CASES,
        .macos => &MACOS_CASES,
    };
}

/// The whole check of `cfg.set`; true when every case is as it must be.
pub fn check(a: std.mem.Allocator, cfg: Config, exclusions: Exclusions, runner: Runner, out: *std.Io.Writer) !bool {
    var c: Ctx = .{ .a = a, .cfg = cfg, .runner = runner, .out = out };
    var ok = true;
    // A line exclusion of no case compared by files, in either set, is never read: stale.
    for (exclusions.lines) |x| {
        var known = false;
        for ([_]Set{ .pr, .macos }) |set| {
            for (casesOf(set)) |k| known = known or (k.compare == .files and std.mem.eql(u8, k.name, x.case));
        }
        if (!known) {
            try out.print("STALE EXCLUSION: no case compared by files is named {s} ({s})\n", .{ x.case, x.line });
            ok = false;
        }
    }
    if (cfg.set == .pr) ok = (try rerunAndNoGate(&c, exclusions.rules)) and ok;
    for (casesOf(cfg.set)) |k| ok = (try c.listCase(k, exclusions.lines)) and ok;
    return ok;
}

/// check.bxl's cases and no_gate.bxl's; true when each is as it must be.
fn rerunAndNoGate(c: *Ctx, exclusions: []const Exclusion) !bool {
    const a = c.a;
    const cfg = c.cfg;
    const out = c.out;
    var ok = true;

    const sentinel = "komira.rerun=" ++ SENTINEL;
    const chosen = try c.must(&.{ cfg.buck2, "uquery", "--output-attribute", RERUN_ATTRS, "--json", "//...", "-c", sentinel });
    const cases = (try select(a, chosen, exclusions)) orelse {
        try out.print("FAILED: buck2 uquery under -c {s} printed no JSON object of targets\n", .{sentinel});
        return error.CommandFailed;
    };
    for (exclusions) |x| {
        const used = for (cases) |k| {
            if (std.mem.eql(u8, k.kind, x.kind)) break true;
        } else false;
        if (!used) {
            try out.print("STALE EXCLUSION: no target of rule {s} takes KOMIRA_RERUN\n", .{x.kind});
            ok = false;
        }
    }

    const rerun_check = try c.tool("rerun_check");
    // Each case's query; the first case reads a graph of its own (select puts it first).
    const queries = try a.alloc([]const u8, cases.len);
    for (cases, queries, 0..) |k, *query, i| {
        const config = try std.fmt.allocPrint(a, "komira.rerun={s}", .{k.value});
        const old = try c.outcome(try c.exec(&.{ cfg.buck2, "bxl", CHECK_BXL, "-c", config }), "check.bxl", cfg.buck2, oldOutcome);
        query.* = if (k.reuse_graph) queries[0] else try c.graphQuery(try c.path(cfg.work, try std.fmt.allocPrint(a, "rerun_{d}", .{i})), config, RERUN_ATTRS);
        const new = try c.outcome(try c.exec(&.{ rerun_check, "--rerun", k.value, "--query", query.* }), "rerun_check", rerun_check, newOutcome);
        ok = (try c.report(k.name, k.value, old, new, k.exclusion, same(old, new))) and ok;
    }

    const coverage = "komira.coverage=true";
    const no_gate_check = try c.tool("no_gate_check");
    const old = try c.outcome(try c.exec(&.{ cfg.buck2, "bxl", NO_GATE_BXL, "-c", coverage }), "no_gate.bxl", cfg.buck2, oldOutcome);
    const query = try c.graphQuery(try c.path(cfg.work, "no_gate"), coverage, NO_GATE_ATTRS);
    const new = try c.outcome(try c.exec(&.{ no_gate_check, "--query", query, "--ledger", try c.tool("no_gate_ledger.tsv") }), "no_gate_check", no_gate_check, newOutcome);
    ok = (try c.report("the coverage gate's ledger", coverage, old, new, null, same(old, new))) and ok;
    return ok;
}

pub const USAGE = "usage: side_by_side --tools <dir> --buck2 <path> --exclusions <file> --work <dir> [--set pr|macos]\n";

/// The flags' values: tools, buck2, exclusions, work, each given once, and `--set` at most once.
pub const Flags = struct { tools: []const u8, buck2: []const u8, exclusions: []const u8, work: []const u8, set: Set };

/// The flags, or null when one is missing, repeated or unknown, or `--set` is neither `pr` nor `macos`.
pub fn flags(args: []const []const u8) ?Flags {
    const names = [5][]const u8{ "--tools", "--buck2", "--exclusions", "--work", "--set" };
    var got: [5][]const u8 = .{ "", "", "", "", "pr" };
    var seen = [5]bool{ false, false, false, false, false };
    if (args.len % 2 != 0) return null;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        const k = for (names, 0..) |n, j| {
            if (std.mem.eql(u8, args[i], n)) break j;
        } else return null;
        if (seen[k]) return null;
        seen[k] = true;
        got[k] = args[i + 1];
    }
    for (seen[0..4]) |s| if (!s) return null;
    const set = std.meta.stringToEnum(Set, got[4]) orelse return null;
    return .{ .tools = got[0], .buck2 = got[1], .exclusions = got[2], .work = got[3], .set = set };
}

/// The command line (without the program name) to an exit code.
pub fn run(a: std.mem.Allocator, args: []const []const u8, runner: Runner, out: *std.Io.Writer) !u8 {
    const f = flags(args) orelse {
        try out.writeAll(USAGE);
        return EXIT_USAGE;
    };
    const text = std.fs.cwd().readFileAlloc(a, f.exclusions, 1 << 20) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try out.print("FAILED: cannot read {s}: {s}\n", .{ f.exclusions, @errorName(e) });
            return EXIT_DIFFERS;
        },
    };
    const exclusions = (try parseExclusions(a, text)) orelse {
        try out.print("FAILED: {s}: " ++ EXCLUSIONS_FORM ++ "\n", .{f.exclusions});
        return EXIT_DIFFERS;
    };
    const cfg: Config = .{ .tools = f.tools, .buck2 = f.buck2, .work = f.work, .set = f.set };
    const ok = check(a, cfg, exclusions, runner, out) catch |e| switch (e) {
        error.CommandFailed => false,
        else => return e,
    };
    try out.writeAll(if (ok) "side_by_side: every case agrees\n" else "side_by_side: FAILED\n");
    return if (ok) EXIT_SAME else EXIT_DIFFERS;
}
