//! side_by_side: runs check.bxl and no_gate.bxl, and their twins over a buildrules query of the
//! graph, on the same checkout, and fails on any difference the exclusions do not list (README.md).
//!
//!   side_by_side --tools <dir> --buck2 <path> --exclusions <file> --work <dir>
//!
//! <tools> holds `buildrules` (the pinned release), `rerun_check`, `no_gate_check` and
//! `no_gate_ledger.tsv` (`:tools`). The current directory is the checkout. Each case is one
//! configuration: the BXL script runs under it, and so does `buck2 uquery --output-all-attributes
//! --json '//...'`, whose output `buildrules graph from-buck2` turns into a graph store that
//! `buildrules uquery` reads for the twin. The outcomes compared are what the scripts' callers
//! read: exit 0 and the lines on stdout, or exit 3 and the one message (for a BXL script, its
//! `error:` line, without `error: ` and `fail: `). Any other exit of any command fails the run.
//!
//! The rerun cases are chosen from the graph (`select`), one per rule that takes KOMIRA_RERUN, and
//! the refusals check.bxl makes. Exit 0: every case agrees, and each excluded case differs. Exit 1:
//! a case differs, an exclusion agrees (it is stale), or a command failed. Exit 2: usage.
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

/// What a script or its twin said: the lines it printed, or the message it was refused with.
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

/// The outcome of a twin's run: stdout on exit 0; on exit 3 its message, the one line on stderr.
/// Null for anything else.
pub fn newOutcome(e: Exec) ?Outcome {
    const code = e.code orelse return null;
    if (code == 0) return .{ .accepted = e.stdout };
    if (code != 3) return null;
    return .{ .refused = std.mem.trimRight(u8, e.stderr, "\n") };
}

pub fn same(x: Outcome, y: Outcome) bool {
    return switch (x) {
        .accepted => |s| y == .accepted and std.mem.eql(u8, s, y.accepted),
        .refused => |s| y == .refused and std.mem.eql(u8, s, y.refused),
    };
}

/// A rule whose targets the two may judge differently, with why.
pub const Exclusion = struct { kind: []const u8, reason: []const u8 };

/// The exclusions file: `rule<TAB><buck.type><TAB><reason>` lines; blank lines and lines starting
/// with `#` are skipped. Null when a line is of another form.
pub fn parseExclusions(a: std.mem.Allocator, text: []const u8) !?[]const Exclusion {
    var out: std.ArrayList(Exclusion) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        var cols = std.mem.splitScalar(u8, line, '\t');
        const what = cols.first();
        const kind = cols.next() orelse return null;
        const reason = cols.rest();
        if (!std.mem.eql(u8, what, "rule") or kind.len == 0 or reason.len == 0) return null;
        try out.append(a, .{ .kind = kind, .reason = reason });
    }
    return out.items;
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

pub const Config = struct {
    tools: []const u8,
    buck2: []const u8,
    work: []const u8,
};

/// A command that did not end as it must: the run fails, saying which and how.
pub const Failed = error{CommandFailed};

const Ctx = struct {
    a: std.mem.Allocator,
    cfg: Config,
    runner: Runner,
    out: *std.Io.Writer,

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

    /// The JSON of `buildrules uquery 'komira//...'` printing `attrs`, over the graph of the
    /// checkout under `config`, made in `dir`; its path.
    fn graphQuery(c: *Ctx, dir: []const u8, config: []const u8, attrs: []const u8) ![]const u8 {
        try std.fs.cwd().makePath(dir);
        const uquery = try c.path(dir, "uquery.json");
        const store = try c.path(dir, "store");
        const query = try c.path(dir, "query.json");
        const buildrules = try c.tool("buildrules");
        try std.fs.cwd().writeFile(.{ .sub_path = uquery, .data = try c.must(&.{ c.cfg.buck2, "uquery", "--output-all-attributes", "--json", "//...", "-c", config }) });
        _ = try c.must(&.{ buildrules, "graph", "from-buck2", "--uquery", uquery, "--cell", CELL, "--trunk", "1", "--out", store, "--repo", "." });
        try std.fs.cwd().writeFile(.{ .sub_path = query, .data = try c.must(&.{ buildrules, "uquery", "komira//...", "--store", store, "--cell", CELL, "--json", "--output-attribute", attrs }) });
        return query;
    }

    fn outcome(c: *Ctx, e: Exec, which: []const u8, argv0: []const u8, f: *const fn (Exec) ?Outcome) !Outcome {
        return f(e) orelse {
            const code: i32 = if (e.code) |x| x else -1;
            try c.out.print("FAILED: {s} ({s}) exited {d}, neither a verdict nor a refusal; its stderr:\n{s}\n", .{ which, argv0, code, e.stderr });
            return error.CommandFailed;
        };
    }

    /// Prints the case's result; true when it is as it must be.
    fn report(c: *Ctx, name: []const u8, value: []const u8, old: Outcome, new: Outcome, exclusion: ?[]const u8) !bool {
        const agree = same(old, new);
        const ok = agree != (exclusion != null);
        const tag = if (exclusion != null) (if (agree) "STALE EXCLUSION" else "excluded") else (if (agree) "same" else "DIFFERS");
        try c.out.print("{s}: {s} ({s})\n", .{ tag, name, value });
        if (exclusion) |why| try c.out.print("  exclusion: {s}\n", .{why});
        if (!agree or exclusion != null) {
            try c.out.print("  BXL:        {s}: {s}\n", .{ @tagName(old), std.mem.trimRight(u8, switch (old) {
                inline else => |s| s,
            }, "\n") });
            try c.out.print("  buildrules: {s}: {s}\n", .{ @tagName(new), std.mem.trimRight(u8, switch (new) {
                inline else => |s| s,
            }, "\n") });
        }
        return ok;
    }
};

/// The whole check; true when every case is as it must be.
pub fn check(a: std.mem.Allocator, cfg: Config, exclusions: []const Exclusion, runner: Runner, out: *std.Io.Writer) !bool {
    var c: Ctx = .{ .a = a, .cfg = cfg, .runner = runner, .out = out };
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
        ok = (try c.report(k.name, k.value, old, new, k.exclusion)) and ok;
    }

    const coverage = "komira.coverage=true";
    const no_gate_check = try c.tool("no_gate_check");
    const old = try c.outcome(try c.exec(&.{ cfg.buck2, "bxl", NO_GATE_BXL, "-c", coverage }), "no_gate.bxl", cfg.buck2, oldOutcome);
    const query = try c.graphQuery(try c.path(cfg.work, "no_gate"), coverage, NO_GATE_ATTRS);
    const new = try c.outcome(try c.exec(&.{ no_gate_check, "--query", query, "--ledger", try c.tool("no_gate_ledger.tsv") }), "no_gate_check", no_gate_check, newOutcome);
    ok = (try c.report("the coverage gate's ledger", coverage, old, new, null)) and ok;
    return ok;
}

pub const USAGE = "usage: side_by_side --tools <dir> --buck2 <path> --exclusions <file> --work <dir>\n";

/// The four flags' values (tools, buck2, exclusions, work), each given once, and nothing else; or null.
pub fn flags(args: []const []const u8) ?[4][]const u8 {
    const names = [4][]const u8{ "--tools", "--buck2", "--exclusions", "--work" };
    var got: [4][]const u8 = .{ "", "", "", "" };
    var seen = [4]bool{ false, false, false, false };
    if (args.len != 8) return null;
    var i: usize = 0;
    while (i < 8) : (i += 2) {
        const k = for (names, 0..) |n, j| {
            if (std.mem.eql(u8, args[i], n)) break j;
        } else return null;
        if (seen[k]) return null;
        seen[k] = true;
        got[k] = args[i + 1];
    }
    return got;
}

/// The command line (without the program name) to an exit code.
pub fn run(a: std.mem.Allocator, args: []const []const u8, runner: Runner, out: *std.Io.Writer) !u8 {
    const f = flags(args) orelse {
        try out.writeAll(USAGE);
        return EXIT_USAGE;
    };
    const text = std.fs.cwd().readFileAlloc(a, f[2], 1 << 20) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try out.print("FAILED: cannot read {s}: {s}\n", .{ f[2], @errorName(e) });
            return EXIT_DIFFERS;
        },
    };
    const exclusions = (try parseExclusions(a, text)) orelse {
        try out.print("FAILED: {s}: each line is `rule<TAB><buck.type><TAB><reason>`\n", .{f[2]});
        return EXIT_DIFFERS;
    };
    const cfg: Config = .{ .tools = f[0], .buck2 = f[1], .work = f[3] };
    const ok = check(a, cfg, exclusions, runner, out) catch |e| switch (e) {
        error.CommandFailed => false,
        else => return e,
    };
    try out.writeAll(if (ok) "side_by_side: every case agrees\n" else "side_by_side: FAILED\n");
    return if (ok) EXIT_SAME else EXIT_DIFFERS;
}
