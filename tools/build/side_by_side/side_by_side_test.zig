//! The cases of side_by_side (side_by_side.zig), with a runner that answers each command from a
//! script (no buck2, no buildrules: the pull request's check runs them for real).
const std = @import("std");
const t = std.testing;
const sbs = @import("side_by_side.zig");
const Owning = @import("testkit").Owning;

/// The cell as buck2 uquery prints it under `-c komira.rerun=SENTINEL`: two rules that take
/// KOMIRA_RERUN (two targets of the first), one excluded below, two targets with no `_rerun`, two
/// whose `_rerun` is not the sentinel (another cell's key, and a value that is no string), and two
/// with no usable `buck.type`.
const SELECT =
    \\{
    \\ "komira//b:t": {"buck.type": "zig_test_rule", "_rerun": "komira//tools/build/side_by_side:select#1"},
    \\ "komira//a:lib2": {"buck.type": "mojo_library_rule", "_rerun": "komira//tools/build/side_by_side:select#1"},
    \\ "komira//a:lib": {"buck.type": "mojo_library_rule", "_rerun": "komira//tools/build/side_by_side:select#1"},
    \\ "komira//c:x": {"buck.type": "_adopted", "_rerun": "komira//tools/build/side_by_side:select#1"},
    \\ "komira//d:file": {"buck.type": "export_file"},
    \\ "komira//d:file2": {"buck.type": "export_file"},
    \\ "komira//e:br": {"buck.type": "zig_test_rule", "_rerun": ""},
    \\ "komira//e:br2": {"buck.type": "zig_test_rule", "_rerun": 1},
    \\ "komira//f:g": {"_rerun": "komira//tools/build/side_by_side:select#1"},
    \\ "komira//f:h": {"buck.type": 1, "_rerun": "komira//tools/build/side_by_side:select#1"}
    \\}
;

const EXCLUSIONS = "# kind, reason\n\nrule\t_adopted\tits rule returns no RerunInfo\n";

const Answer = struct {
    /// Every one of these is an argument of the command.
    has: []const []const u8,
    exec: sbs.Exec = .{ .code = 0, .stdout = "", .stderr = "" },
    cannot_run: bool = false,
};

const ACCEPTED: sbs.Exec = .{ .code = 0, .stdout = "ok\n", .stderr = "" };
const REFUSED_OLD: sbs.Exec = .{ .code = 3, .stdout = "", .stderr = "[t] Build ID: x\n  * check.bxl:23\nerror: fail: no\n  --> check.bxl\n" };
const REFUSED_NEW: sbs.Exec = .{ .code = 3, .stdout = "", .stderr = "no\n" };

/// What every case answers unless a test says otherwise: the selection JSON, and the same
/// verdict from both sides; the excluded target is accepted by the twin only.
const BASE = [_]Answer{
    .{ .has = &.{ "--output-attribute", sbs.RERUN_ATTRS, "//..." }, .exec = .{ .code = 0, .stdout = SELECT, .stderr = "" } },
    .{ .has = &.{ "bxl", "komira.rerun=komira//c:x#1" }, .exec = REFUSED_OLD },
    .{ .has = &.{"bxl"}, .exec = ACCEPTED },
    .{ .has = &.{"--rerun"}, .exec = ACCEPTED },
    .{ .has = &.{"--ledger"}, .exec = ACCEPTED },
};

const Fake = struct {
    a: std.mem.Allocator,
    answers: []const Answer,
    calls: std.ArrayList([]const u8) = .empty,

    fn runner(f: *Fake) sbs.Runner {
        return .{ .ctx = f, .runFn = answer };
    }

    fn answer(ctx: *anyopaque, _: std.mem.Allocator, argv: []const []const u8) error{ OutOfMemory, CannotRun }!sbs.Exec {
        const f: *Fake = @ptrCast(@alignCast(ctx));
        f.calls.append(f.a, std.mem.join(f.a, " ", argv) catch @panic("out of memory")) catch @panic("out of memory");
        for (f.answers) |ans| {
            const all = for (ans.has) |h| {
                const found = for (argv) |arg| {
                    if (std.mem.eql(u8, arg, h)) break true;
                } else false;
                if (!found) break false;
            } else true;
            if (!all) continue;
            if (ans.cannot_run) return error.CannotRun;
            return ans.exec;
        }
        return .{ .code = 0, .stdout = "", .stderr = "" };
    }

    fn called(f: *Fake, needle: []const u8) bool {
        for (f.calls.items) |c| if (std.mem.indexOf(u8, c, needle) != null) return true;
        return false;
    }
};

const World = struct {
    arena: std.heap.ArenaAllocator,
    tmp: std.testing.TmpDir,
    work: []const u8 = "",
    exclusions: []const u8 = "",

    fn init() !World {
        var w: World = .{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
        const a = w.arena.allocator();
        const root = try w.tmp.dir.realpathAlloc(a, ".");
        w.work = try std.fs.path.join(a, &.{ root, "work" });
        w.exclusions = try std.fs.path.join(a, &.{ root, "exclusions.tsv" });
        try w.tmp.dir.writeFile(.{ .sub_path = "exclusions.tsv", .data = EXCLUSIONS });
        return w;
    }

    fn deinit(w: *World) void {
        w.tmp.cleanup();
        w.arena.deinit();
    }

    fn args(w: *World) []const []const u8 {
        return w.arena.allocator().dupe([]const u8, &.{ "--tools", "/tools", "--buck2", "./buck2", "--exclusions", w.exclusions, "--work", w.work }) catch @panic("out of memory");
    }

    /// BASE with `first` answered before it.
    fn answers(w: *World, first: []const Answer) []const Answer {
        return std.mem.concat(w.arena.allocator(), Answer, &.{ first, &BASE }) catch @panic("out of memory");
    }

    fn run(w: *World, fake: *Fake, out: *std.Io.Writer) !u8 {
        return sbs.run(w.arena.allocator(), w.args(), fake.runner(), out);
    }

    /// The exit code and the report of a run with `first` answered before BASE.
    fn report(w: *World, first: []const Answer) !struct { u8, []const u8, Fake } {
        var fake: Fake = .{ .a = w.arena.allocator(), .answers = w.answers(first) };
        var out = std.Io.Writer.Allocating.init(w.arena.allocator());
        const code = try w.run(&fake, &out.writer);
        return .{ code, out.written(), fake };
    }
};

test "the cases: one target of each rule that takes KOMIRA_RERUN, each exclusion, and check.bxl's refusals" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ex = (try sbs.parseExclusions(a, EXCLUSIONS)).?;
    const cases = (try sbs.select(a, SELECT, ex)).?;
    const want = [_]struct { []const u8, ?[]const u8, bool }{
        .{ "komira//a:lib#1,komira//b:t#1", null, false },
        .{ "komira//c:x#1", "its rule returns no RerunInfo", false },
        .{ "komira//d:file#1", null, false },
        .{ "komira//e:br#1", null, false },
        .{ "komira//tools/build/side_by_side:no_such_target#1", null, false },
        .{ "komira//tools/build/side_by_side/no_such_package:t#1", null, false },
        .{ "komira//a:lib", null, true },
        .{ "", null, true },
        .{ "//tools/build/side_by_side:t#1", null, true },
    };
    try t.expectEqual(want.len, cases.len);
    for (want, cases) |w, c| {
        try t.expectEqualStrings(w[0], c.value);
        try t.expectEqual(w[1] == null, c.exclusion == null);
        if (w[1]) |reason| try t.expectEqualStrings(reason, c.exclusion.?);
        try t.expectEqual(w[2], c.reuse_graph);
    }
    try t.expectEqualStrings("a target of rule _adopted, excluded", cases[1].name);
}

test "the cases: with no target of a kind, its case is left out" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ex = (try sbs.parseExclusions(a, EXCLUSIONS)).?;
    const cases = (try sbs.select(a, "{\"komira//c:x\": {\"buck.type\": \"_adopted\", \"_rerun\": \"komira//tools/build/side_by_side:select#1\"}}", ex)).?;
    const want = [_][]const u8{ "", "komira//c:x#1", "komira//tools/build/side_by_side:no_such_target#1", "komira//tools/build/side_by_side/no_such_package:t#1", "", "//tools/build/side_by_side:t#1" };
    try t.expectEqual(want.len, cases.len);
    for (want, cases) |w, c| try t.expectEqualStrings(w, c.value);
    try t.expect((try sbs.select(a, "[", ex)) == null);
    try t.expect((try sbs.select(a, "[]", ex)) == null);
    try t.expect((try sbs.select(a, "{\"komira//a:b\": 1}", ex)) == null);
}

test "the exclusions file: rule lines, comments and blank lines; any other line is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ex = (try sbs.parseExclusions(a, EXCLUSIONS ++ "rule\tk\ta\treason with a tab\n")).?;
    try t.expectEqual(@as(usize, 2), ex.len);
    try t.expectEqualStrings("_adopted", ex[0].kind);
    try t.expectEqualStrings("a\treason with a tab", ex[1].reason);
    const bad = [_][]const u8{ "rule", "rule\tk", "rule\tk\t", "rule\t\treason", "label\tk\treason" };
    for (bad) |line| try t.expect((try sbs.parseExclusions(a, line)) == null);
}

test "outcomes: a BXL script's verdict, its fail() message, Buck2's error, and what is neither" {
    try t.expectEqualStrings("ok\n", sbs.oldOutcome(ACCEPTED).?.accepted);
    try t.expectEqualStrings("no", sbs.oldOutcome(REFUSED_OLD).?.refused);
    try t.expectEqualStrings("Unknown target `x` from package `komira//a`.", sbs.oldOutcome(.{ .code = 3, .stdout = "", .stderr = "error: Unknown target `x` from package `komira//a`.\n  --> f" }).?.refused);
    try t.expect(sbs.oldOutcome(.{ .code = 3, .stdout = "", .stderr = "Command failed\n" }) == null);
    try t.expect(sbs.oldOutcome(.{ .code = 2, .stdout = "", .stderr = "error: x\n" }) == null);
    try t.expect(sbs.oldOutcome(.{ .code = null, .stdout = "", .stderr = "" }) == null);
    try t.expectEqualStrings("ok\n", sbs.newOutcome(ACCEPTED).?.accepted);
    try t.expectEqualStrings("no", sbs.newOutcome(REFUSED_NEW).?.refused);
    try t.expect(sbs.newOutcome(.{ .code = 1, .stdout = "", .stderr = "" }) == null);
    try t.expect(sbs.newOutcome(.{ .code = null, .stdout = "", .stderr = "" }) == null);
    try t.expect(sbs.same(.{ .accepted = "a" }, .{ .accepted = "a" }));
    try t.expect(!sbs.same(.{ .accepted = "a" }, .{ .accepted = "b" }));
    try t.expect(!sbs.same(.{ .accepted = "a" }, .{ .refused = "a" }));
    try t.expect(sbs.same(.{ .refused = "a" }, .{ .refused = "a" }));
    try t.expect(!sbs.same(.{ .refused = "a" }, .{ .accepted = "a" }));
}

test "every case agrees and the excluded one differs: exit 0, each command run as the README says" {
    var w = try World.init();
    defer w.deinit();
    var r = try w.report(&.{});
    try t.expectEqual(@as(u8, sbs.EXIT_SAME), r[0]);
    try t.expect(std.mem.endsWith(u8, r[1], "side_by_side: every case agrees\n"));
    try t.expect(std.mem.indexOf(u8, r[1], "excluded: a target of rule _adopted, excluded (komira//c:x#1)\n  exclusion: its rule returns no RerunInfo\n  BXL:        refused: no\n  buildrules: accepted: ok\n") != null);
    try t.expect(std.mem.indexOf(u8, r[1], "same: one target of each rule that takes KOMIRA_RERUN (komira//a:lib#1,komira//b:t#1)\n") != null);
    try t.expect(std.mem.indexOf(u8, r[1], "same: the coverage gate's ledger (komira.coverage=true)\n") != null);
    const work = w.work;
    const a = w.arena.allocator();
    const expect = [_][]const u8{
        "./buck2 uquery --output-attribute ^(buck\\.type|_rerun)$ --json //... -c komira.rerun=komira//tools/build/side_by_side:select#1",
        "./buck2 bxl komira//tools/build/rerun/check.bxl:check -c komira.rerun=komira//a:lib#1,komira//b:t#1",
        "./buck2 uquery --output-all-attributes --json //... -c komira.rerun=komira//a:lib#1,komira//b:t#1",
        try std.fmt.allocPrint(a, "/tools/buildrules graph from-buck2 --uquery {s}/rerun_0/uquery.json --cell komira --trunk 1 --out {s}/rerun_0/store --repo .", .{ work, work }),
        try std.fmt.allocPrint(a, "/tools/buildrules uquery komira//... --store {s}/rerun_0/store --cell komira --json --output-attribute ^(buck\\.type|_rerun)$", .{work}),
        try std.fmt.allocPrint(a, "/tools/rerun_check --rerun komira//a:lib#1,komira//b:t#1 --query {s}/rerun_0/query.json", .{work}),
        // A value refused before the graph is read gets the first case's query.
        try std.fmt.allocPrint(a, "/tools/rerun_check --rerun  --query {s}/rerun_0/query.json", .{work}),
        "./buck2 bxl komira//tools/build/coverage/no_gate.bxl:check -c komira.coverage=true",
        "./buck2 uquery --output-all-attributes --json //... -c komira.coverage=true",
        try std.fmt.allocPrint(a, "/tools/buildrules uquery komira//... --store {s}/no_gate/store --cell komira --json --output-attribute ^(buck\\.type|buck\\.deps|coverage_gate)$", .{work}),
        try std.fmt.allocPrint(a, "/tools/no_gate_check --query {s}/no_gate/query.json --ledger /tools/no_gate_ledger.tsv", .{work}),
    };
    for (expect) |e| if (!r[2].called(e)) {
        std.debug.print("not run: {s}\n", .{e});
        return error.TestExpectedCall;
    };
    try t.expect(!r[2].called("rerun_6/"));
    // The graph's uquery output is written where from-buck2 reads it.
    var dir = try std.fs.openDirAbsolute(work, .{});
    defer dir.close();
    try dir.access("rerun_0/uquery.json", .{});
    try dir.access("no_gate/query.json", .{});
}

test "with no exclusions, the known difference of rule _adopted fails the run as any other" {
    var w = try World.init();
    defer w.deinit();
    try w.tmp.dir.writeFile(.{ .sub_path = "exclusions.tsv", .data = "" });
    // Its target joins the first case, which check.bxl then refuses.
    const r = try w.report(&.{.{ .has = &.{ "bxl", "komira.rerun=komira//a:lib#1,komira//b:t#1,komira//c:x#1" }, .exec = REFUSED_OLD }});
    try t.expectEqual(@as(u8, sbs.EXIT_DIFFERS), r[0]);
    try t.expect(std.mem.indexOf(u8, r[1], "DIFFERS: one target of each rule that takes KOMIRA_RERUN (komira//a:lib#1,komira//b:t#1,komira//c:x#1)\n  BXL:        refused: no\n  buildrules: accepted: ok\n") != null);
    try t.expect(std.mem.endsWith(u8, r[1], "side_by_side: FAILED\n"));
}

test "a case the two judge differently fails the run, showing both" {
    var w = try World.init();
    defer w.deinit();
    const r = try w.report(&.{.{ .has = &.{ "--rerun", "komira//d:file#1" }, .exec = REFUSED_NEW }});
    try t.expectEqual(@as(u8, sbs.EXIT_DIFFERS), r[0]);
    try t.expect(std.mem.indexOf(u8, r[1], "DIFFERS: a target whose rule takes no KOMIRA_RERUN (komira//d:file#1)\n  BXL:        accepted: ok\n  buildrules: refused: no\n") != null);
    try t.expect(std.mem.endsWith(u8, r[1], "side_by_side: FAILED\n"));
}

test "the ledger's case differing fails the run" {
    var w = try World.init();
    defer w.deinit();
    const r = try w.report(&.{.{ .has = &.{"--ledger"}, .exec = REFUSED_NEW }});
    try t.expectEqual(@as(u8, sbs.EXIT_DIFFERS), r[0]);
    try t.expect(std.mem.indexOf(u8, r[1], "DIFFERS: the coverage gate's ledger (komira.coverage=true)\n") != null);
}

test "an exclusion the two now agree on, or whose rule no target has, is stale and fails the run" {
    var w = try World.init();
    defer w.deinit();
    var r = try w.report(&.{.{ .has = &.{ "bxl", "komira.rerun=komira//c:x#1" }, .exec = ACCEPTED }});
    try t.expectEqual(@as(u8, sbs.EXIT_DIFFERS), r[0]);
    try t.expect(std.mem.indexOf(u8, r[1], "STALE EXCLUSION: a target of rule _adopted, excluded (komira//c:x#1)\n") != null);

    // The same reason as a live line's: each line is matched by its rule, not its reason.
    try w.tmp.dir.writeFile(.{ .sub_path = "exclusions.tsv", .data = EXCLUSIONS ++ "rule\tgone_rule\tits rule returns no RerunInfo\n" });
    r = try w.report(&.{});
    try t.expectEqual(@as(u8, sbs.EXIT_DIFFERS), r[0]);
    try t.expect(std.mem.indexOf(u8, r[1], "STALE EXCLUSION: no target of rule gone_rule takes KOMIRA_RERUN\n") != null);
}

test "a command that cannot run, exits non-zero, or ends with neither a verdict nor a refusal fails the run, named" {
    var w = try World.init();
    defer w.deinit();
    const cases = [_]struct { Answer, []const u8 }{
        .{ .{ .has = &.{"from-buck2"}, .exec = .{ .code = 1, .stdout = "", .stderr = "bad uquery" } }, "FAILED: /tools/buildrules graph did not exit 0; its stderr:\nbad uquery\n" },
        .{ .{ .has = &.{"from-buck2"}, .exec = .{ .code = null, .stdout = "", .stderr = "killed" } }, "FAILED: /tools/buildrules graph did not exit 0; its stderr:\nkilled\n" },
        .{ .{ .has = &.{"from-buck2"}, .cannot_run = true }, "FAILED: cannot run /tools/buildrules\n" },
        .{ .{ .has = &.{"bxl"}, .cannot_run = true }, "FAILED: cannot run ./buck2\n" },
        .{ .{ .has = &.{"--output-all-attributes"}, .exec = .{ .code = 1, .stdout = "", .stderr = "no graph" } }, "FAILED: ./buck2 uquery did not exit 0; its stderr:\nno graph\n" },
        .{ .{ .has = &.{"--store"}, .exec = .{ .code = 1, .stdout = "", .stderr = "no store" } }, "FAILED: /tools/buildrules uquery did not exit 0; its stderr:\nno store\n" },
        .{ .{ .has = &.{sbs.NO_GATE_BXL}, .exec = .{ .code = 2, .stdout = "", .stderr = "infra" } }, "FAILED: no_gate.bxl (./buck2) exited 2, neither a verdict nor a refusal; its stderr:\ninfra\n" },
        .{ .{ .has = &.{"--ledger"}, .exec = .{ .code = 1, .stdout = "", .stderr = "unreadable" } }, "FAILED: no_gate_check (/tools/no_gate_check) exited 1, neither a verdict nor a refusal; its stderr:\nunreadable\n" },
        .{ .{ .has = &.{sbs.NO_GATE_BXL}, .cannot_run = true }, "FAILED: cannot run ./buck2\n" },
        .{ .{ .has = &.{"--ledger"}, .cannot_run = true }, "FAILED: cannot run /tools/no_gate_check\n" },
        .{ .{ .has = &.{"bxl"}, .exec = .{ .code = 2, .stdout = "", .stderr = "infra" } }, "FAILED: check.bxl (./buck2) exited 2, neither a verdict nor a refusal; its stderr:\ninfra\n" },
        .{ .{ .has = &.{"bxl"}, .exec = .{ .code = null, .stdout = "", .stderr = "" } }, "FAILED: check.bxl (./buck2) exited -1, neither a verdict nor a refusal; its stderr:\n\n" },
        .{ .{ .has = &.{"--rerun"}, .exec = .{ .code = 1, .stdout = "", .stderr = "unreadable" } }, "FAILED: rerun_check (/tools/rerun_check) exited 1, neither a verdict nor a refusal; its stderr:\nunreadable\n" },
        .{ .{ .has = &.{ "--output-attribute", sbs.RERUN_ATTRS, "//..." }, .exec = .{ .code = 0, .stdout = "[]", .stderr = "" } }, "FAILED: buck2 uquery under -c komira.rerun=komira//tools/build/side_by_side:select#1 printed no JSON object of targets\n" },
    };
    for (cases) |c| {
        const r = try w.report(&.{c[0]});
        try t.expectEqual(@as(u8, sbs.EXIT_DIFFERS), r[0]);
        if (std.mem.indexOf(u8, r[1], c[1]) == null) {
            std.debug.print("report:\n{s}\nwanted:\n{s}\n", .{ r[1], c[1] });
            return error.TestExpectedReport;
        }
        try t.expect(std.mem.endsWith(u8, r[1], "side_by_side: FAILED\n"));
    }
}

test "the command line: usage, an exclusions file it cannot read or that is malformed, and a work directory it cannot write" {
    var w = try World.init();
    defer w.deinit();
    const a = w.arena.allocator();
    var fake: Fake = .{ .a = a, .answers = &BASE };
    var buf: [4096]u8 = undefined;
    const usages = [_][]const []const u8{
        &.{},
        &.{ "--tools", "t", "--buck2", "b", "--exclusions", "e", "--work" },
        &.{ "--tools", "t", "--buck2", "b", "--exclusions", "e", "--tools", "w" },
        &.{ "--tools", "t", "--buck2", "b", "--exclusions", "e", "--other", "w" },
    };
    for (usages) |args| {
        var out = std.Io.Writer.fixed(&buf);
        try t.expectEqual(@as(u8, sbs.EXIT_USAGE), try sbs.run(a, args, fake.runner(), &out));
        try t.expectEqualStrings(sbs.USAGE, out.buffered());
    }
    var out = std.Io.Writer.fixed(&buf);
    try t.expectEqual(@as(u8, sbs.EXIT_DIFFERS), try sbs.run(a, &.{ "--tools", "t", "--buck2", "b", "--exclusions", "/nonexistent/side_by_side/x", "--work", "w" }, fake.runner(), &out));
    try t.expectEqualStrings("FAILED: cannot read /nonexistent/side_by_side/x: FileNotFound\n", out.buffered());

    try w.tmp.dir.writeFile(.{ .sub_path = "exclusions.tsv", .data = "nope\n" });
    out = std.Io.Writer.fixed(&buf);
    try t.expectEqual(@as(u8, sbs.EXIT_DIFFERS), try w.run(&fake, &out));
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "FAILED: {s}: each line is `rule<TAB><buck.type><TAB><reason>`\n", .{w.exclusions}), out.buffered());

    // A graph file the run cannot write (a directory is in its place): an error and no verdict.
    try w.tmp.dir.writeFile(.{ .sub_path = "exclusions.tsv", .data = EXCLUSIONS });
    for ([_][]const u8{ "work/rerun_0/uquery.json", "work/rerun_0/query.json" }) |taken| {
        try w.tmp.dir.makePath(taken);
        out = std.Io.Writer.fixed(&buf);
        try t.expectError(error.IsDir, w.run(&fake, &out));
        try w.tmp.dir.deleteTree("work");
    }

    // A work directory under a file: the run cannot write the graph, an error and no verdict.
    try w.tmp.dir.writeFile(.{ .sub_path = "work", .data = "a file" });
    out = std.Io.Writer.fixed(&buf);
    try t.expectError(error.NotDir, w.run(&fake, &out));
}

/// Runs the scenario with a report that holds `limit` bytes; null when the run ended for that.
fn limited(w: *World, a: std.mem.Allocator, first: []const Answer, limit: usize) !?u8 {
    var fake: Fake = .{ .a = w.arena.allocator(), .answers = w.answers(first) };
    const buf = try w.arena.allocator().alloc(u8, limit);
    var out = std.Io.Writer.fixed(buf);
    return sbs.run(a, w.args(), fake.runner(), &out) catch |e| switch (e) {
        error.WriteFailed => null,
        else => e,
    };
}

test "a report that cannot be written ends the run with that error, at every line of it" {
    var w = try World.init();
    defer w.deinit();
    const a = w.arena.allocator();
    const scenarios = [_][]const Answer{
        &.{},
        &.{.{ .has = &.{ "bxl", "komira.rerun=komira//c:x#1" }, .exec = ACCEPTED }},
        &.{.{ .has = &.{"from-buck2"}, .exec = .{ .code = 1, .stdout = "", .stderr = "x" } }},
        &.{.{ .has = &.{"from-buck2"}, .cannot_run = true }},
        &.{.{ .has = &.{"bxl"}, .exec = .{ .code = 2, .stdout = "", .stderr = "x" } }},
        &.{.{ .has = &.{ "--output-attribute", sbs.RERUN_ATTRS, "//..." }, .exec = .{ .code = 0, .stdout = "[]", .stderr = "" } }},
    };
    for (scenarios) |s| {
        const full = (try w.report(s))[1].len;
        for (0..full) |n| try t.expect((try limited(&w, a, s, n)) == null);
        try t.expect((try limited(&w, a, s, full)) != null);
    }
    try w.tmp.dir.writeFile(.{ .sub_path = "exclusions.tsv", .data = EXCLUSIONS ++ "rule\tgone_rule\tno target has it\n" });
    const full = (try w.report(&.{}))[1].len;
    for (0..full) |n| try t.expect((try limited(&w, a, &.{}, n)) == null);
    for ([_][]const []const u8{ &.{}, &.{ "--tools", "t", "--buck2", "b", "--exclusions", "/nonexistent/side_by_side/x", "--work", "w" } }) |args| {
        var fake: Fake = .{ .a = a, .answers = &BASE };
        var none: [0]u8 = .{};
        var out = std.Io.Writer.fixed(&none);
        try t.expectError(error.WriteFailed, sbs.run(a, args, fake.runner(), &out));
    }
    try w.tmp.dir.writeFile(.{ .sub_path = "exclusions.tsv", .data = "nope\n" });
    var fake: Fake = .{ .a = a, .answers = &BASE };
    var none: [0]u8 = .{};
    var out = std.Io.Writer.fixed(&none);
    try t.expectError(error.WriteFailed, w.run(&fake, &out));
}

fn runUnderFailures(failing: std.mem.Allocator, w: *World, first: []const Answer) !void {
    var owning = Owning.init(failing);
    defer owning.deinit();
    var fake: Fake = .{ .a = w.arena.allocator(), .answers = w.answers(first) };
    var out = std.Io.Writer.Allocating.init(w.arena.allocator());
    _ = try sbs.run(owning.allocator(), w.args(), fake.runner(), &out.writer);
}

fn failingRunner(_: *anyopaque, _: std.mem.Allocator, _: []const []const u8) error{ OutOfMemory, CannotRun }!sbs.Exec {
    return error.OutOfMemory;
}

test "an allocation that fails at any point ends the run with OutOfMemory, never a verdict" {
    var w = try World.init();
    defer w.deinit();
    const scenarios = [_][]const Answer{
        &.{},
        &.{.{ .has = &.{"from-buck2"}, .exec = .{ .code = 1, .stdout = "", .stderr = "x" } }},
        &.{.{ .has = &.{ "--output-attribute", sbs.RERUN_ATTRS, "//..." }, .exec = .{ .code = 0, .stdout = "[", .stderr = "" } }},
    };
    for (scenarios) |s| try t.checkAllAllocationFailures(t.allocator, runUnderFailures, .{ &w, s });
    // A runner that runs out of memory: the run ends with it.
    var unused: u8 = 0;
    var out = std.Io.Writer.Allocating.init(w.arena.allocator());
    try t.expectError(error.OutOfMemory, sbs.run(w.arena.allocator(), w.args(), .{ .ctx = &unused, .runFn = failingRunner }, &out.writer));
}
