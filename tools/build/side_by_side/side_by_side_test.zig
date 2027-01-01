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
    /// Files the command writes, each empty, under the value of its `--out`.
    writes: []const []const u8 = &.{},
};

/// The files a script of a `files` case writes, and its twin.
const FILES = [_][]const u8{ "roots/komira/:top", "test_roots/komira/src/a:test" };

/// The queries every twin prints: one of the root cell, with no attribute.
const QUERIES = "q\tkomira\t\tkomira//...\n";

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
            if (ans.writes.len > 0) {
                const out = for (argv, 0..) |arg, i| {
                    if (std.mem.eql(u8, arg, "--out")) break argv[i + 1];
                } else unreachable;
                var dir = std.fs.cwd().makeOpenPath(out, .{}) catch @panic("cannot make --out");
                defer dir.close();
                for (ans.writes) |w| {
                    if (std.fs.path.dirname(w)) |d| dir.makePath(d) catch @panic("cannot make a directory");
                    dir.writeFile(.{ .sub_path = w, .data = "" }) catch @panic("cannot write a file");
                }
            }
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
    /// The directory the scripts of the `files` cases print: it holds FILES.
    printed: []const u8 = "",
    /// What every list case answers unless a test says otherwise: its script and its twin agree.
    lists: []const Answer = &.{},

    fn init() !World {
        var w: World = .{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
        const a = w.arena.allocator();
        const root = try w.tmp.dir.realpathAlloc(a, ".");
        w.work = try std.fs.path.join(a, &.{ root, "work" });
        w.exclusions = try std.fs.path.join(a, &.{ root, "exclusions.tsv" });
        try w.tmp.dir.writeFile(.{ .sub_path = "exclusions.tsv", .data = EXCLUSIONS });
        for (FILES) |f| {
            try w.tmp.dir.makePath(std.fs.path.join(a, &.{ "printed", std.fs.path.dirname(f).? }) catch unreachable);
            try w.tmp.dir.writeFile(.{ .sub_path = try std.fs.path.join(a, &.{ "printed", f }), .data = "" });
        }
        w.printed = try std.fs.path.join(a, &.{ root, "printed" });
        const printed: sbs.Exec = .{ .code = 0, .stdout = try std.fmt.allocPrint(a, "{s}\n", .{w.printed}), .stderr = "" };
        w.lists = try a.dupe(Answer, &.{
            .{ .has = &.{ "bxl", sbs.PR_CASES[0].script }, .exec = printed },
            .{ .has = &.{ "bxl", sbs.PR_CASES[1].script }, .exec = printed },
            .{ .has = &.{"queries"}, .exec = .{ .code = 0, .stdout = QUERIES, .stderr = "" } },
            .{ .has = &.{ "answer", "--out" }, .writes = &FILES },
            .{ .has = &.{"answer"}, .exec = ACCEPTED },
        });
        return w;
    }

    fn deinit(w: *World) void {
        w.tmp.cleanup();
        w.arena.deinit();
    }

    fn args(w: *World) []const []const u8 {
        return w.arena.allocator().dupe([]const u8, &.{ "--tools", "/tools", "--buck2", "./buck2", "--exclusions", w.exclusions, "--work", w.work }) catch @panic("out of memory");
    }

    /// Removes the work directory, as a run starts with none.
    fn fresh(w: *World) void {
        w.tmp.dir.deleteTree("work") catch @panic("cannot remove the work directory");
    }

    /// The list cases' answers and BASE, with `first` answered before them.
    fn answers(w: *World, first: []const Answer) []const Answer {
        return std.mem.concat(w.arena.allocator(), Answer, &.{ first, w.lists, &BASE }) catch @panic("out of memory");
    }

    fn run(w: *World, fake: *Fake, out: *std.Io.Writer) !u8 {
        return sbs.run(w.arena.allocator(), w.args(), fake.runner(), out);
    }

    /// The command line of the set `macos`.
    fn macosArgs(w: *World) []const []const u8 {
        return std.mem.concat(w.arena.allocator(), []const u8, &.{ w.args(), &.{ "--set", "macos" } }) catch @panic("out of memory");
    }

    /// The exit code and the report of a run of the command line `args`, with `first` answered
    /// before the defaults.
    fn reportOf(w: *World, argv: []const []const u8, first: []const Answer) !struct { u8, []const u8, Fake } {
        w.fresh();
        var fake: Fake = .{ .a = w.arena.allocator(), .answers = w.answers(first) };
        var out = std.Io.Writer.Allocating.init(w.arena.allocator());
        const code = try sbs.run(w.arena.allocator(), argv, fake.runner(), &out.writer);
        return .{ code, out.written(), fake };
    }

    /// The exit code and the report of a run with `first` answered before BASE.
    fn report(w: *World, first: []const Answer) !struct { u8, []const u8, Fake } {
        w.fresh();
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
    const ex = (try sbs.parseExclusions(a, EXCLUSIONS)).?.rules;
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
    const ex = (try sbs.parseExclusions(a, EXCLUSIONS)).?.rules;
    const cases = (try sbs.select(a, "{\"komira//c:x\": {\"buck.type\": \"_adopted\", \"_rerun\": \"komira//tools/build/side_by_side:select#1\"}}", ex)).?;
    const want = [_][]const u8{ "", "komira//c:x#1", "komira//tools/build/side_by_side:no_such_target#1", "komira//tools/build/side_by_side/no_such_package:t#1", "", "//tools/build/side_by_side:t#1" };
    try t.expectEqual(want.len, cases.len);
    for (want, cases) |w, c| try t.expectEqualStrings(w, c.value);
    try t.expect((try sbs.select(a, "[", ex)) == null);
    try t.expect((try sbs.select(a, "[]", ex)) == null);
    try t.expect((try sbs.select(a, "{\"komira//a:b\": 1}", ex)) == null);
}

test "the exclusions file: rule and line lines, comments and blank lines; any other line is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ex = (try sbs.parseExclusions(a, EXCLUSIONS ++ "rule\tk\ta\treason with a tab\nline\ttargets\troots/k/:x\twhy\there\n")).?;
    try t.expectEqual(@as(usize, 2), ex.rules.len);
    try t.expectEqualStrings("_adopted", ex.rules[0].kind);
    try t.expectEqualStrings("a\treason with a tab", ex.rules[1].reason);
    try t.expectEqual(@as(usize, 1), ex.lines.len);
    try t.expectEqualStrings("targets", ex.lines[0].case);
    try t.expectEqualStrings("roots/k/:x", ex.lines[0].line);
    try t.expectEqualStrings("why\there", ex.lines[0].reason);
    const bad = [_][]const u8{ "rule", "rule\tk", "rule\tk\t", "rule\t\treason", "label\tk\treason", "line\tc", "line\tc\tp", "line\tc\tp\t", "line\t\tp\tr", "line\tc\t\tr" };
    for (bad) |line| try t.expect((try sbs.parseExclusions(a, line)) == null);
}

test "a twin's queries: name, cell, attributes and expression; a line of another form or a cell with no store is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const qs = (try sbs.parseQueries(a, "s\tkomira\t^(buck\\.type)$\tkomira//... - komira//ci:\n\nl\ttests\t\tset(tests//a:b)\n")).?;
    try t.expectEqual(@as(usize, 2), qs.len);
    try t.expectEqualStrings("^(buck\\.type)$", qs[0].attrs);
    try t.expectEqualStrings("komira//... - komira//ci:", qs[0].expr);
    try t.expectEqualStrings("tests", qs[1].cell);
    try t.expectEqualStrings("", qs[1].attrs);
    try t.expectEqualStrings("tests//functional/...", sbs.storePattern("tests").?);
    try t.expect(sbs.storePattern("prelude") == null);
    const bad = [_][]const u8{ "s", "s\tkomira", "s\tkomira\tattrs", "s\tkomira\tattrs\t", "\tkomira\t\te", "s\tprelude\t\te" };
    for (bad) |line| try t.expect((try sbs.parseQueries(a, line)) == null);
}

test "a store's pattern: the cell's tree, and each package outside it that a query of the cell names by a label" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const qs = (try sbs.parseQueries(a, "s\ttests\t\t((tests//functional/...)) - (tests//functional/m/p:t) - (tests//negative/p/m:f)\n" ++
        "r\ttests\t\ttests//negative/p/m:f + tests//negative/q:g + tests//negative/p/m:h + tests//other/...\n" ++
        "k\tkomira\t\tkomira//x:y - (tests//negative/z:w)\n" ++
        "f\ttests\t\tattrregexfilter(name, 'x', tests//functional:) + set(tests//functional:a) + xtests//nope:b + _tests//nope:c + -tests//nope:d\n" ++
        "c\ttests\t\tset(tests//neg_a/b-c.d:t)\n")).?;
    try t.expectEqualStrings("tests//functional/... + tests//negative/p/m: + tests//negative/q: + tests//neg_a/b-c.d:", (try sbs.storePatternOf(a, "tests", qs)).?);
    // The root cell's tree is every package: its pattern never grows.
    try t.expectEqualStrings("//...", (try sbs.storePatternOf(a, "komira", qs)).?);
    // Queries inside the tree, or of another cell only, leave the tree as it is.
    try t.expectEqualStrings("tests//functional/...", (try sbs.storePatternOf(a, "tests", qs[3..4])).?);
    try t.expectEqualStrings("tests//functional/...", (try sbs.storePatternOf(a, "tests", qs[2..3])).?);
    try t.expect((try sbs.storePatternOf(a, "prelude", qs)) == null);
}

test "a store's pattern: an allocation that fails at any point ends with OutOfMemory" {
    const qs = [_]sbs.Query{.{ .name = "s", .cell = "tests", .attrs = "", .expr = "(tests//functional/...) - (tests//negative/p/m:f) - (tests//negative/q:g)" }};
    // Each allocation fails in turn, the first that does not fail ending the loop with the pattern.
    var i: usize = 0;
    while (true) : (i += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        const got = sbs.storePatternOf(failing.allocator(), "tests", &qs) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try t.expectEqualStrings("tests//functional/... + tests//negative/p/m: + tests//negative/q:", got.?);
        break;
    }
    try t.expect(i > 0);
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
    // A twin's refusal of several lines: every line, the last newline dropped.
    try t.expectEqualStrings("2 case(s) failed:\n  a\n  b", sbs.newOutcome(.{ .code = 3, .stdout = "", .stderr = "2 case(s) failed:\n  a\n  b\n" }).?.refused);
    try t.expect(sbs.newOutcome(.{ .code = 1, .stdout = "", .stderr = "" }) == null);
    try t.expect(sbs.newOutcome(.{ .code = null, .stdout = "", .stderr = "" }) == null);
    try t.expect(sbs.same(.{ .accepted = "a" }, .{ .accepted = "a" }));
    try t.expect(!sbs.same(.{ .accepted = "a" }, .{ .accepted = "b" }));
    try t.expect(!sbs.same(.{ .accepted = "a" }, .{ .refused = "a" }));
    try t.expect(sbs.same(.{ .refused = "a" }, .{ .refused = "a" }));
    try t.expect(!sbs.same(.{ .refused = "a" }, .{ .accepted = "a" }));
    // Refusals agree on their first line, the one a BXL fail() shows; the lines after it do not count.
    try t.expect(sbs.same(.{ .refused = "2 case(s) failed:" }, .{ .refused = "2 case(s) failed:\n  a\n  b" }));
    try t.expect(!sbs.same(.{ .refused = "1 case(s) failed:" }, .{ .refused = "2 case(s) failed:\n  a\n  b" }));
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
        &.{ "--tools", "t", "--buck2", "b", "--exclusions", "e", "--work", "w", "--set", "all" },
        &.{ "--tools", "t", "--buck2", "b", "--exclusions", "e", "--work", "w", "--set", "pr", "--set", "pr" },
        &.{ "--tools", "t", "--buck2", "b", "--exclusions", "e", "--set", "pr" },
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
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "FAILED: {s}: each line is `rule<TAB><buck.type><TAB><reason>` or `line<TAB><case><TAB><path><TAB><reason>`\n", .{w.exclusions}), out.buffered());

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
    return limitedOf(w, a, w.args(), first, limit);
}

/// `limited`, for the command line `argv`.
fn limitedOf(w: *World, a: std.mem.Allocator, argv: []const []const u8, first: []const Answer, limit: usize) !?u8 {
    w.fresh();
    var fake: Fake = .{ .a = w.arena.allocator(), .answers = w.answers(first) };
    const buf = try w.arena.allocator().alloc(u8, limit);
    var out = std.Io.Writer.fixed(buf);
    return sbs.run(a, argv, fake.runner(), &out) catch |e| switch (e) {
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
        &.{.{ .has = &.{ "/tools/ci_roots", "--out" }, .writes = &.{"roots/komira/:extra"} }},
        &.{.{ .has = &.{ "/tools/ci_roots", "--out" } }},
        &.{.{ .has = &.{ "bxl", sbs.PR_CASES[0].script }, .exec = .{ .code = 3, .stdout = "", .stderr = "x" } }},
        &.{.{ .has = &.{ "/tools/ci_roots", "queries" }, .exec = .{ .code = 0, .stdout = "nope", .stderr = "" } }},
    };
    for (scenarios) |s| {
        const full = (try w.report(s))[1].len;
        for (0..full) |n| try t.expect((try limited(&w, a, s, n)) == null);
        try t.expect((try limited(&w, a, s, full)) != null);
    }
    try w.tmp.dir.writeFile(.{ .sub_path = "exclusions.tsv", .data = EXCLUSIONS ++ "rule\tgone_rule\tno target has it\nline\tgone\tx\ty\nline\ttargets\troots/komira/:top\tz\nline\ttargets\troots/komira/:extra\tw\n" });
    for ([_][]const Answer{ &.{}, &.{.{ .has = &.{ "/tools/ci_roots", "--out" }, .writes = &.{ "roots/komira/:extra", "roots/komira/:top", "test_roots/komira/src/a:test" } }} }) |s| {
        const full = (try w.report(s))[1].len;
        for (0..full) |n| try t.expect((try limited(&w, a, s, n)) == null);
    }
    // The set macos, with a refusal of each side.
    for ([_][]const Answer{ &.{}, &.{.{ .has = &.{ "bxl", sbs.MACOS_CASES[0].script }, .exec = REFUSED_OLD }} }) |s| {
        const full = (try w.reportOf(w.macosArgs(), s))[1].len;
        for (0..full) |n| try t.expect((try limitedOf(&w, a, w.macosArgs(), s, n)) == null);
    }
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
    w.fresh();
    var fake: Fake = .{ .a = w.arena.allocator(), .answers = w.answers(first) };
    var out = std.Io.Writer.Allocating.init(w.arena.allocator());
    _ = try sbs.run(owning.allocator(), w.args(), fake.runner(), &out.writer);
}

fn macosUnderFailures(failing: std.mem.Allocator, w: *World) !void {
    var owning = Owning.init(failing);
    defer owning.deinit();
    w.fresh();
    var fake: Fake = .{ .a = w.arena.allocator(), .answers = w.answers(&.{}) };
    var out = std.Io.Writer.Allocating.init(w.arena.allocator());
    _ = try sbs.run(owning.allocator(), w.macosArgs(), fake.runner(), &out.writer);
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
        &.{.{ .has = &.{ "/tools/ci_roots", "--out" }, .writes = &.{"roots/komira/:extra"} }},
        &.{.{ .has = &.{ "/tools/ci_roots", "queries" }, .exec = .{ .code = 0, .stdout = "nope", .stderr = "" } }},
        &.{.{ .has = &.{ "bxl", sbs.PR_CASES[0].script }, .exec = .{ .code = 0, .stdout = "/nonexistent/side_by_side/dir\n", .stderr = "" } }},
        &.{.{ .has = &.{ "/tools/ci_roots", "queries" }, .exec = .{ .code = 0, .stdout = "k\tkomira\t^(a)$\tx\nt\ttests\t\ty\n", .stderr = "" } }},
    };
    for (scenarios) |s| try t.checkAllAllocationFailures(t.allocator, runUnderFailures, .{ &w, s });
    try t.checkAllAllocationFailures(t.allocator, macosUnderFailures, .{&w});
    try w.tmp.dir.writeFile(.{ .sub_path = "exclusions.tsv", .data = EXCLUSIONS ++ "line\tgone\tx\ty\n" });
    try t.checkAllAllocationFailures(t.allocator, runUnderFailures, .{ &w, @as([]const Answer, &.{}) });
    // A runner that runs out of memory: the run ends with it.
    var unused: u8 = 0;
    var out = std.Io.Writer.Allocating.init(w.arena.allocator());
    try t.expectError(error.OutOfMemory, sbs.run(w.arena.allocator(), w.args(), .{ .ctx = &unused, .runFn = failingRunner }, &out.writer));
}

test "the list cases agree: each script beside its twin, over one store per cell and configuration" {
    var w = try World.init();
    defer w.deinit();
    const a = w.arena.allocator();
    var r = try w.report(&.{});
    try t.expectEqual(@as(u8, sbs.EXIT_SAME), r[0]);
    const lines = [_][]const u8{
        "same: targets (2 files by the BXL script, 2 by the twin, 0 differ)\n",
        "same: darwin_src (2 files by the BXL script, 2 by the twin, 0 differ)\n",
        "same: cases (komira//tools/build/ci/cases.bxl:run)\n",
        "same: readme_e2e (komira//tools/build/readme_e2e/cases.bxl:run)\n",
    };
    for (lines) |l| try t.expect(std.mem.indexOf(u8, r[1], l) != null);
    const work = w.work;
    const expect = [_][]const u8{
        "./buck2 bxl komira//tools/build/ci/targets.bxl:generate",
        "/tools/ci_roots queries --data /tools/twins_data.tsv",
        try std.fmt.allocPrint(a, "/tools/buildrules graph from-buck2 --uquery {s}/stores/0/uquery.json --cell komira --trunk 1 --out {s}/stores/0/store --repo .", .{ work, work }),
        try std.fmt.allocPrint(a, "/tools/buildrules uquery komira//... --store {s}/stores/0/store --cell komira --json", .{work}),
        try std.fmt.allocPrint(a, "/tools/ci_roots answer --data /tools/twins_data.tsv --query q={s}/targets/q.json --out {s}/targets/out", .{ work, work }),
        "./buck2 bxl komira//release/darwin_src.bxl:generate",
        try std.fmt.allocPrint(a, "/tools/darwin_src_list answer --data /tools/twins_data.tsv --query q={s}/darwin_src/q.json --out {s}/darwin_src/out", .{ work, work }),
        "./buck2 bxl komira//tools/build/ci/cases.bxl:run",
        try std.fmt.allocPrint(a, "/tools/ci_cases_check answer --data /tools/twins_data.tsv --query q={s}/cases/q.json", .{work}),
        "./buck2 bxl komira//tools/build/readme_e2e/cases.bxl:run",
        try std.fmt.allocPrint(a, "/tools/readme_e2e_cases_check answer --data /tools/twins_data.tsv --query q={s}/readme_e2e/q.json", .{work}),
    };
    for (expect) |e| if (!r[2].called(e)) {
        std.debug.print("not run: {s}\n", .{e});
        return error.TestExpectedCall;
    };
    // One store for the four cases: the same cell, the same configuration.
    try t.expect(!r[2].called("stores/1/"));
    try t.expect(!r[2].called(try std.fmt.allocPrint(a, "--store {s}/stores/0/store --cell komira --json --output-attribute", .{work})));
    try t.expect(!r[2].called("darwin_analysis"));
    // The twin's files, written under --out, are those compared.
    var dir = try std.fs.openDirAbsolute(work, .{});
    defer dir.close();
    try dir.access("targets/out/test_roots/komira/src/a:test", .{});
}

test "a twin's queries of two cells read a store of each, the tests cell's of its tree, with their attributes" {
    var w = try World.init();
    defer w.deinit();
    const a = w.arena.allocator();
    var r = try w.report(&.{.{ .has = &.{ "/tools/ci_roots", "queries" }, .exec = .{ .code = 0, .stdout = "k\tkomira\t\tx\nt\ttests\t^(l)$\ty\n", .stderr = "" } }});
    try t.expectEqual(@as(u8, sbs.EXIT_SAME), r[0]);
    const work = w.work;
    const expect = [_][]const u8{
        "./buck2 uquery --output-all-attributes --json tests//functional/...",
        try std.fmt.allocPrint(a, "/tools/buildrules graph from-buck2 --uquery {s}/stores/1/uquery.json --cell tests --trunk 1 --out {s}/stores/1/store --repo .", .{ work, work }),
        try std.fmt.allocPrint(a, "/tools/buildrules uquery y --store {s}/stores/1/store --cell tests --json --output-attribute ^(l)$", .{work}),
        try std.fmt.allocPrint(a, "/tools/buildrules uquery x --store {s}/stores/0/store --cell komira --json", .{work}),
        try std.fmt.allocPrint(a, "/tools/ci_roots answer --data /tools/twins_data.tsv --query k={s}/targets/k.json --query t={s}/targets/t.json --out {s}/targets/out", .{ work, work, work }),
    };
    for (expect) |e| if (!r[2].called(e)) {
        std.debug.print("not run: {s}\n", .{e});
        return error.TestExpectedCall;
    };
}

test "a query of the tests cell naming a label outside its tree reads a store that holds the label's package" {
    var w = try World.init();
    defer w.deinit();
    const a = w.arena.allocator();
    var r = try w.report(&.{.{ .has = &.{ "/tools/ci_roots", "queries" }, .exec = .{ .code = 0, .stdout = "t\ttests\t\t((tests//functional/...)) - (tests//negative/p/m:f)\n", .stderr = "" } }});
    try t.expectEqual(@as(u8, sbs.EXIT_SAME), r[0]);
    const work = w.work;
    const expect = [_][]const u8{
        "./buck2 uquery --output-all-attributes --json tests//functional/... + tests//negative/p/m:",
        try std.fmt.allocPrint(a, "/tools/buildrules uquery ((tests//functional/...)) - (tests//negative/p/m:f) --store {s}/stores/0/store --cell tests --json", .{work}),
    };
    for (expect) |e| if (!r[2].called(e)) {
        std.debug.print("not run: {s}\n", .{e});
        return error.TestExpectedCall;
    };
}

test "a file only one side writes fails the run, named with its side; listed in the exclusions, it is excluded" {
    var w = try World.init();
    defer w.deinit();
    const other: Answer = .{ .has = &.{ "/tools/ci_roots", "--out" }, .writes = &.{ "roots/komira/:top", "roots/komira/:extra" } };
    var r = try w.report(&.{other});
    try t.expectEqual(@as(u8, sbs.EXIT_DIFFERS), r[0]);
    try t.expect(std.mem.indexOf(u8, r[1], "DIFFERS: targets: test_roots/komira/src/a:test (only the BXL script writes it)\nDIFFERS: targets: roots/komira/:extra (only the buildrules twin writes it)\nDIFFERS: targets (2 files by the BXL script, 2 by the twin, 2 differ)\n") != null);
    try t.expect(std.mem.indexOf(u8, r[1], "same: darwin_src (") != null);
    try t.expect(std.mem.endsWith(u8, r[1], "side_by_side: FAILED\n"));

    try w.tmp.dir.writeFile(.{ .sub_path = "exclusions.tsv", .data = EXCLUSIONS ++ "line\ttargets\ttest_roots/komira/src/a:test\tthe analysis' answer\nline\ttargets\troots/komira/:extra\ta select branch\n" });
    r = try w.report(&.{other});
    try t.expectEqual(@as(u8, sbs.EXIT_SAME), r[0]);
    try t.expect(std.mem.indexOf(u8, r[1], "excluded: targets: test_roots/komira/src/a:test (only the BXL script writes it)\n  exclusion: the analysis' answer\nexcluded: targets: roots/komira/:extra (only the buildrules twin writes it)\n  exclusion: a select branch\nsame: targets (2 files by the BXL script, 2 by the twin, 2 differ)\n") != null);
}

test "a line exclusion whose path both sides write, or that names no case compared by files, is stale and fails the run" {
    var w = try World.init();
    defer w.deinit();
    try w.tmp.dir.writeFile(.{ .sub_path = "exclusions.tsv", .data = EXCLUSIONS ++ "line\ttargets\troots/komira/:top\tonce differed\nline\tgone\troots/x\ta case since deleted\nline\tcases\tcases: x\ta case compared by its verdict\n" });
    const r = try w.report(&.{});
    try t.expectEqual(@as(u8, sbs.EXIT_DIFFERS), r[0]);
    try t.expect(std.mem.startsWith(u8, r[1], "STALE EXCLUSION: no case compared by files is named gone (roots/x)\nSTALE EXCLUSION: no case compared by files is named cases (cases: x)\n"));
    try t.expect(std.mem.indexOf(u8, r[1], "STALE EXCLUSION: targets: roots/komira/:top is written by both or by neither\nDIFFERS: targets (2 files by the BXL script, 2 by the twin, 0 differ)\n") != null);
}

test "a verdict case the two judge differently fails the run, showing both, every line of the twin's refusal" {
    var w = try World.init();
    defer w.deinit();
    const r = try w.report(&.{.{ .has = &.{ "/tools/ci_cases_check", "answer" }, .exec = .{ .code = 3, .stdout = "", .stderr = "1 case(s) failed:\n  real: x\n" } }});
    try t.expectEqual(@as(u8, sbs.EXIT_DIFFERS), r[0]);
    try t.expect(std.mem.indexOf(u8, r[1], "DIFFERS: cases (komira//tools/build/ci/cases.bxl:run)\n  BXL:        accepted: ok\n  buildrules: refused: 1 case(s) failed:\n                real: x\n") != null);
}

test "a list case's command that fails, or a directory that cannot be listed, fails the run, named" {
    var w = try World.init();
    defer w.deinit();
    const targets = sbs.PR_CASES[0].script;
    const cases = [_]struct { Answer, []const u8 }{
        .{ .{ .has = &.{ "bxl", targets }, .exec = .{ .code = 3, .stdout = "", .stderr = "boom" } }, "FAILED: komira//tools/build/ci/targets.bxl:generate exited 3 and printed no directory; its stderr:\nboom\n" },
        .{ .{ .has = &.{ "bxl", targets }, .exec = .{ .code = null, .stdout = "", .stderr = "killed" } }, "FAILED: komira//tools/build/ci/targets.bxl:generate exited -1 and printed no directory; its stderr:\nkilled\n" },
        .{ .{ .has = &.{ "bxl", targets }, .exec = .{ .code = 0, .stdout = "\n", .stderr = "" } }, "FAILED: komira//tools/build/ci/targets.bxl:generate exited 0 and printed no directory; its stderr:\n\n" },
        .{ .{ .has = &.{ "bxl", targets }, .exec = .{ .code = 0, .stdout = "/nonexistent/side_by_side/dir\n", .stderr = "" } }, "FAILED: komira//tools/build/ci/targets.bxl:generate: cannot list the directory /nonexistent/side_by_side/dir\n" },
        .{ .{ .has = &.{ "/tools/ci_roots", "queries" }, .exec = .{ .code = 1, .stdout = "", .stderr = "no data" } }, "FAILED: /tools/ci_roots queries did not exit 0; its stderr:\nno data\n" },
        .{ .{ .has = &.{ "/tools/ci_roots", "queries" }, .exec = .{ .code = 0, .stdout = "q\tprelude\t\tx\n", .stderr = "" } }, "FAILED: /tools/ci_roots queries printed a line that is not `<name><TAB><cell><TAB><attributes><TAB><expression>` of a cell with a store\n" },
        .{ .{ .has = &.{ "/tools/ci_roots", "--out" }, .exec = .{ .code = 1, .stdout = "", .stderr = "bad query" } }, "FAILED: /tools/ci_roots answer did not exit 0; its stderr:\nbad query\n" },
        .{ .{ .has = &.{ "/tools/ci_cases_check", "answer" }, .exec = .{ .code = 1, .stdout = "", .stderr = "bad query" } }, "FAILED: ci_cases_check (/tools/ci_cases_check) exited 1, neither a verdict nor a refusal; its stderr:\nbad query\n" },
        .{ .{ .has = &.{ "bxl", sbs.PR_CASES[2].script }, .exec = .{ .code = 2, .stdout = "", .stderr = "infra" } }, "FAILED: komira//tools/build/ci/cases.bxl:run (./buck2) exited 2, neither a verdict nor a refusal; its stderr:\ninfra\n" },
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
    // A twin that writes nothing under --out: each file of the script differs.
    const r = try w.report(&.{.{ .has = &.{ "/tools/ci_roots", "--out" } }});
    try t.expect(std.mem.indexOf(u8, r[1], "DIFFERS: targets: roots/komira/:top (only the BXL script writes it)\nDIFFERS: targets: test_roots/komira/src/a:test (only the BXL script writes it)\nDIFFERS: targets (2 files by the BXL script, 0 by the twin, 2 differ)\n") != null);
    // A query of the twin that buildrules cannot answer.
    const q = try w.report(&.{
        .{ .has = &.{ "/tools/ci_roots", "queries" }, .exec = .{ .code = 0, .stdout = "q\tkomira\t\tset(k//a:b)\n", .stderr = "" } },
        .{ .has = &.{"set(k//a:b)"}, .exec = .{ .code = 1, .stdout = "", .stderr = "no such package" } },
    });
    try t.expect(std.mem.indexOf(u8, q[1], "FAILED: /tools/buildrules uquery did not exit 0; its stderr:\nno such package\n") != null);
}

test "the set macos: only the macOS analysis, under its config file, compared by its verdict" {
    var w = try World.init();
    defer w.deinit();
    const a = w.arena.allocator();
    const twin = "/tools/darwin_analysis_check";
    // Accepted by both, with different lines: the same verdict.
    var r = try w.reportOf(w.macosArgs(), &.{.{ .has = &.{ twin, "answer" }, .exec = .{ .code = 0, .stdout = "darwin_analysis: komira//release:x configured and analysed\n", .stderr = "" } }});
    try t.expectEqual(@as(u8, sbs.EXIT_SAME), r[0]);
    try t.expectEqualStrings("same: darwin_analysis (komira//release/darwin_analysis.bxl:check)\nside_by_side: every case agrees\n", r[1]);
    const expect = [_][]const u8{
        "./buck2 bxl --config-file release/darwin_analysis.buckconfig komira//release/darwin_analysis.bxl:check",
        "./buck2 uquery --output-all-attributes --json //... --config-file release/darwin_analysis.buckconfig",
        try std.fmt.allocPrint(a, "{s} answer --data /tools/twins_data.tsv --query q={s}/darwin_analysis/q.json", .{ twin, w.work }),
    };
    for (expect) |e| if (!r[2].called(e)) {
        std.debug.print("not run: {s}\n", .{e});
        return error.TestExpectedCall;
    };
    try t.expect(!r[2].called("komira.rerun"));
    try t.expect(!r[2].called("targets.bxl"));

    // Refused by both with one message: the same; with another, or accepted by one side: differs.
    const old_refused: Answer = .{ .has = &.{ "bxl", sbs.MACOS_CASES[0].script }, .exec = REFUSED_OLD };
    r = try w.reportOf(w.macosArgs(), &.{ old_refused, .{ .has = &.{ twin, "answer" }, .exec = REFUSED_NEW } });
    try t.expectEqual(@as(u8, sbs.EXIT_SAME), r[0]);
    r = try w.reportOf(w.macosArgs(), &.{ old_refused, .{ .has = &.{ twin, "answer" }, .exec = .{ .code = 3, .stdout = "", .stderr = "yes\n" } } });
    try t.expectEqual(@as(u8, sbs.EXIT_DIFFERS), r[0]);
    try t.expect(std.mem.indexOf(u8, r[1], "DIFFERS: darwin_analysis (komira//release/darwin_analysis.bxl:check)\n  BXL:        refused: no\n  buildrules: refused: yes\n") != null);
    r = try w.reportOf(w.macosArgs(), &.{old_refused});
    try t.expectEqual(@as(u8, sbs.EXIT_DIFFERS), r[0]);
    r = try w.reportOf(w.macosArgs(), &.{.{ .has = &.{ twin, "answer" }, .exec = REFUSED_NEW }});
    try t.expectEqual(@as(u8, sbs.EXIT_DIFFERS), r[0]);
    try t.expect(std.mem.indexOf(u8, r[1], "  BXL:        accepted: ok\n  buildrules: refused: no\n") != null);
}

test "the flags: --set is optional and pr by default, macos runs the macOS cases" {
    const base = [_][]const u8{ "--work", "w", "--tools", "t", "--exclusions", "e", "--buck2", "b" };
    const f = sbs.flags(&base).?;
    try t.expectEqual(sbs.Set.pr, f.set);
    try t.expectEqualStrings("w", f.work);
    try t.expectEqualStrings("b", f.buck2);
    try t.expectEqual(sbs.Set.macos, sbs.flags(&(base ++ [_][]const u8{ "--set", "macos" })).?.set);
    try t.expectEqual(sbs.Set.pr, sbs.flags(&([_][]const u8{ "--set", "pr" } ++ base)).?.set);
    try t.expectEqual(@as(usize, 4), sbs.casesOf(.pr).len);
    try t.expectEqualStrings("darwin_analysis", sbs.casesOf(.macos)[0].name);
}

test "the files of a twin go to a directory the run makes: a query file or that directory already there ends the run with that error" {
    var w = try World.init();
    defer w.deinit();
    var fake: Fake = .{ .a = w.arena.allocator(), .answers = w.answers(&.{}) };
    var buf: [1 << 16]u8 = undefined;
    for ([_]struct { []const u8, anyerror }{
        .{ "work/targets/out", error.PathAlreadyExists },
        .{ "work/targets/q.json", error.IsDir },
    }) |c| {
        w.fresh();
        try w.tmp.dir.makePath(c[0]);
        var out = std.Io.Writer.fixed(&buf);
        try t.expectError(c[1], w.run(&fake, &out));
    }
}

test "the set macos: a work directory it cannot make, or a script it cannot run, ends the run, named" {
    var w = try World.init();
    defer w.deinit();
    const r = try w.reportOf(w.macosArgs(), &.{.{ .has = &.{ "bxl", sbs.MACOS_CASES[0].script }, .cannot_run = true }});
    try t.expectEqual(@as(u8, sbs.EXIT_DIFFERS), r[0]);
    try t.expectEqualStrings("FAILED: cannot run ./buck2\nside_by_side: FAILED\n", r[1]);

    w.fresh();
    try w.tmp.dir.writeFile(.{ .sub_path = "work", .data = "a file" });
    var fake: Fake = .{ .a = w.arena.allocator(), .answers = w.answers(&.{}) };
    var out = std.Io.Writer.Allocating.init(w.arena.allocator());
    try t.expectError(error.NotDir, sbs.run(w.arena.allocator(), w.macosArgs(), fake.runner(), &out.writer));
}
