//! The cases of ci_roots (roots.zig). The fixtures of testdata/ are cut from the output of
//! `buildrules uquery` over graph stores `buildrules graph from-buck2` made from `buck2 uquery
//! --output-all-attributes --json` of the cells komira (`//...`) and tests (`//functional/...`):
//!
//!   fixture_scope.json  the query scope_komira over the scope of tools/build/ci/cases.bxl
//!                       (the targets of tools/build/ci/fixture, less its aggregates' package);
//!   graph_komira.json, graph_tests.json  the queries scope_komira and scope_tests over the real
//!                       rows of UNIVERSE and EXCLUDED and the aggregate komira//ci:pr, cut to
//!                       twenty-odd targets and their direct dependencies: a Mojo test, a Zig
//!                       test, a target of macOS alone, an execution-platform registration and
//!                       the platforms it names, a lint that names tests, and a tests-cell
//!                       target that depends on a komira one;
//!   platform.json       the query `deps(komira//tools/build/platforms:host, 1)`.
//!
//! The expected files of the fixture are the roots tools/build/ci/cases.bxl asserts over the same
//! scope (`top` and `lonely`). The expected files of the cut are the lines of the committed
//! ci/roots and ci/test_roots (which `tools/build/ci/guard.bxl:check` holds equal to what
//! targets.bxl:generate writes) for the targets of the cut; the platform linux-x86_64 is left out
//! of the cut because targets of the full graph other than the registration depend on it.
const std = @import("std");
const t = std.testing;
const twinkit = @import("twinkit");
const ci = @import("roots.zig");
const Owning = @import("testkit").Owning;

const FIXTURE_SCOPE = @embedFile("testdata/fixture_scope.json");
const GRAPH_KOMIRA = @embedFile("testdata/graph_komira.json");
const GRAPH_TESTS = @embedFile("testdata/graph_tests.json");
const PLATFORM = @embedFile("testdata/platform.json");

const FIXTURE = "komira//tools/build/ci/fixture";
const AGGREGATE_ROW = "aggregate\tkomira//tools/build/ci/fixture/agg:agg_complete\n";
const PLATFORM_ROW = "platform\tkomira//tools/build/platforms:host\n";
const SOURCES = "source_kind\tprelude//core_rules.bzl:export_file\n" ++
    "source_kind\tprelude//core_rules.bzl:filegroup\n" ++
    "source_kind\tkomira//tools/build/gen/defs.bzl:gen_unmigrated\n" ++
    "source_kind\tkomira//tools/build/gen/defs.bzl@tests:gen_unmigrated\n";
const REGISTRATIONS = "registration_kind\tlocal_execution_platforms\nregistration_kind\tremote_execution_platforms\n";
const NAMING = "naming_kind\t_surface_capability_matrix_rule\n";

const FIXTURE_DATA = "universe\t" ++ FIXTURE ++ ":leaf_src\n" ++
    "universe\t" ++ FIXTURE ++ ":lonely_src\n" ++
    "universe\t" ++ FIXTURE ++ ":leaf\n" ++
    "universe\t" ++ FIXTURE ++ ":mid\n" ++
    "universe\t" ++ FIXTURE ++ ":top\n" ++
    "universe\t" ++ FIXTURE ++ ":lonely\n" ++
    AGGREGATE_ROW ++ SOURCES ++ REGISTRATIONS ++ NAMING ++ PLATFORM_ROW;

const REAL_HEAD = "universe\tkomira//... - komira//tools/build/cells/...\n" ++
    "universe\ttests//functional/...\n" ++
    "ci_excluded\tkomira//third_party/python/...\n" ++
    "ci_excluded\ttests//functional/surface_capability_matrix/src/tests/e2e/pandas_e2e:test_mac\n" ++
    "ci_excluded\tattrregexfilter(name, '_macos_arm64$', komira//python/docs/tasks:)\n" ++
    "aggregate\tkomira//ci:pr\n" ++ SOURCES;
const REAL_DATA = REAL_HEAD ++ REGISTRATIONS ++ NAMING ++ PLATFORM_ROW;

const FIXTURE_ROOTS = "roots/komira/tools/build/ci/fixture:lonely\nroots/komira/tools/build/ci/fixture:top\n";

const CUT_ROOTS = [_][]const u8{
    "roots/komira/:agents_md_cases",
    "roots/komira/tools/build/lint/surface_grounding:surface_grounding",
    "roots/komira/tools/build/platforms/default:default",
    "roots/komira/tools/build/platforms:darwin-arm64",
    "roots/tests/functional/abi_golden:ok",
    "roots/tests/functional/surface_capability_matrix/src/tests/e2e/pandas_e2e:pandas_e2e",
    "roots/tests/functional/surface_capability_matrix:ok",
    "test_roots/komira/src/proto_codec:test_copy_hazard",
    "test_roots/tests/functional/surface_capability_matrix/src/tests/e2e/pandas_e2e:test_filter",
    "test_roots/tests/functional/surface_capability_matrix/src/tests/e2e/polars_e2e:test_filter",
};

/// The lines of CUT_ROOTS but those of `drop`, each ending in a newline.
fn cutRootsWithout(comptime drop: []const []const u8) []const u8 {
    comptime var text: []const u8 = "";
    inline for (CUT_ROOTS) |line| {
        comptime var dropped = false;
        inline for (drop) |d| {
            if (std.mem.eql(u8, d, line)) dropped = true;
        }
        if (!dropped) text = text ++ line ++ "\n";
    }
    return text;
}

const CUT_ANSWER = cutRootsWithout(&.{});

const Input = twinkit.Input;

fn cutInputs(komira: []const u8, tests: []const u8) [3]Input {
    return .{
        .{ .name = "scope_komira", .text = komira },
        .{ .name = "scope_tests", .text = tests },
        .{ .name = "platform", .text = PLATFORM },
    };
}

fn fixtureInputs(scope: []const u8) [2]Input {
    return .{
        .{ .name = "scope_komira", .text = scope },
        .{ .name = "platform", .text = PLATFORM },
    };
}

const Harness = struct {
    arena: std.heap.ArenaAllocator,

    fn init() Harness {
        return .{ .arena = std.heap.ArenaAllocator.init(t.allocator) };
    }
    fn deinit(h: *Harness) void {
        h.arena.deinit();
    }
    fn ctx(h: *Harness, data: []const u8, inputs: []const Input) !twinkit.Ctx {
        const rows = (try twinkit.Data.parse(h.arena.allocator(), data)) orelse return error.TestBadData;
        return .{ .a = h.arena.allocator(), .dir = std.fs.cwd(), .data = rows, .inputs = inputs };
    }
    /// What the twin prints for `data` and the query outputs `inputs`.
    fn accepted(h: *Harness, data: []const u8, inputs: []const Input) ![]const u8 {
        var c = try h.ctx(data, inputs);
        return switch (try ci.twin.answer(&c)) {
            .accepted => |s| s,
            .refused => error.TestExpectedAcceptance,
        };
    }
    /// Why the twin cannot read `data` and `inputs`.
    fn bad(h: *Harness, data: []const u8, inputs: []const Input) ![]const u8 {
        var c = try h.ctx(data, inputs);
        _ = ci.twin.answer(&c) catch |e| switch (e) {
            error.BadInput => return c.why,
            else => return e,
        };
        return error.TestExpectedBadInput;
    }
    /// `text` with its one `from` replaced by `to`.
    fn edit(h: *Harness, text: []const u8, from: []const u8, to: []const u8) ![]const u8 {
        try t.expectEqual(@as(usize, 1), std.mem.count(u8, text, from));
        return std.mem.replaceOwned(u8, h.arena.allocator(), text, from, to);
    }
};

fn expectLabels(want: []const []const u8, got: []const []const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "the fixture's roots are the two aggregates no other check depends on" {
    var h = Harness.init();
    defer h.deinit();
    const inputs = fixtureInputs(FIXTURE_SCOPE);
    try t.expectEqualStrings(FIXTURE_ROOTS, try h.accepted(FIXTURE_DATA, &inputs));
}

test "the fixture's checks are its four aggregates: the two file groups are sources" {
    var h = Harness.init();
    defer h.deinit();
    const inputs = fixtureInputs(FIXTURE_SCOPE);
    var c = try h.ctx(FIXTURE_DATA, &inputs);
    const constraints = try ci.platformConstraints(&c, "platform", "komira//tools/build/platforms:host");
    const cs = try ci.checks(&c, &.{"scope_komira"}, constraints);
    const labels = try c.a.alloc([]const u8, cs.len);
    for (cs, labels) |x, *l| l.* = x.label;
    try expectLabels(&.{ FIXTURE ++ ":leaf", FIXTURE ++ ":lonely", FIXTURE ++ ":mid", FIXTURE ++ ":top" }, labels);
    const rs = try ci.roots(&c, cs);
    try t.expectEqual(@as(usize, 2), rs.len);
    try t.expectEqualStrings(FIXTURE ++ ":lonely", rs[0].label);
    try t.expectEqualStrings(FIXTURE ++ ":top", rs[1].label);
    try t.expect(!rs[0].test_root and !rs[1].test_root);
}

test "the fixture's closure from its top check reaches the chain below it and no other check" {
    var h = Harness.init();
    defer h.deinit();
    const inputs = fixtureInputs(FIXTURE_SCOPE);
    var c = try h.ctx(FIXTURE_DATA, &inputs);
    const targets = try c.targets("scope_komira");
    const got = try ci.closure(&c, targets, FIXTURE ++ ":top", "komira//");
    try expectLabels(&.{ FIXTURE ++ ":leaf", FIXTURE ++ ":leaf_src", FIXTURE ++ ":mid", FIXTURE ++ ":top" }, got);
}

test "a closure follows a dependency cycle once and stays in its cell" {
    var h = Harness.init();
    defer h.deinit();
    const q =
        \\{
        \\ "komira//a:x": {"buck.deps": ["komira//a:y", "other//a:z"]},
        \\ "komira//a:y": {"buck.deps": ["komira//a:x", "komira//a:y"]}
        \\}
    ;
    const inputs = [_]Input{.{ .name = "q", .text = q }};
    var c = try h.ctx("", &inputs);
    const targets = try c.targets("q");
    try expectLabels(&.{ "komira//a:x", "komira//a:y" }, try ci.closure(&c, targets, "komira//a:x", "komira//"));
    try expectLabels(&.{"komira//a:y"}, try ci.closure(&c, targets, "komira//a:y", "komira//a:y"));
}

test "a closure names the label the query does not hold, a start or a dependency" {
    var h = Harness.init();
    defer h.deinit();
    const q =
        \\{
        \\ "komira//a:x": {"buck.deps": ["komira//a:gone"]},
        \\ "komira//a:y": {"buck.deps": "komira//a:x"}
        \\}
    ;
    const inputs = [_]Input{.{ .name = "q", .text = q }};
    var c = try h.ctx("", &inputs);
    const targets = try c.targets("q");
    try t.expectError(error.BadInput, ci.closure(&c, targets, "komira//a:gone", "komira//"));
    try t.expectEqualStrings("the query holds no komira//a:gone", c.why);
    try t.expectError(error.BadInput, ci.closure(&c, targets, "komira//a:x", "komira//"));
    try t.expectEqualStrings("the query holds no komira//a:gone", c.why);
    try t.expectError(error.BadInput, ci.closure(&c, targets, "komira//a:y", "komira//"));
    try t.expectEqualStrings("the buck.deps of komira//a:y is not a list of strings", c.why);
}

test "the cut of the real graph gives the lines of the committed roots and test roots" {
    var h = Harness.init();
    defer h.deinit();
    const inputs = cutInputs(GRAPH_KOMIRA, GRAPH_TESTS);
    try t.expectEqualStrings(CUT_ANSWER, try h.accepted(REAL_DATA, &inputs));
}

test "a target of macOS alone is no check, and a select or an absent compatibility is one" {
    var h = Harness.init();
    defer h.deinit();
    const q =
        \\{
        \\ "komira//a:absent": {"buck.type": "k", "buck.deps": []},
        \\ "komira//a:empty": {"buck.type": "k", "buck.deps": [], "target_compatible_with": []},
        \\ "komira//a:linux": {"buck.type": "k", "buck.deps": [], "target_compatible_with": ["prelude//os/constraints:linux"]},
        \\ "komira//a:macos": {"buck.type": "k", "buck.deps": [], "target_compatible_with": ["prelude//os/constraints:linux", "prelude//os/constraints:macos"]},
        \\ "komira//a:select": {"buck.type": "k", "buck.deps": [], "target_compatible_with": {"__type": "selector", "entries": {"DEFAULT": ["prelude//os/constraints:macos"]}}}
        \\}
    ;
    const inputs = fixtureInputs(q);
    try t.expectEqualStrings(
        "roots/komira/a:absent\nroots/komira/a:empty\nroots/komira/a:linux\nroots/komira/a:select\n",
        try h.accepted(FIXTURE_DATA, &inputs),
    );
}

test "a test kind that declares labels is filed under test_roots, one that does not under roots" {
    var h = Harness.init();
    defer h.deinit();
    const q =
        \\{
        \\ "komira//a:declares": {"buck.type": "mojo_test_rule", "buck.deps": [], "labels": []},
        \\ "komira//a:not_a_test": {"buck.type": "filegroup_like", "buck.deps": [], "labels": []},
        \\ "komira//a:undeclared": {"buck.type": "zig_test_rule", "buck.deps": []}
        \\}
    ;
    const inputs = [_]Input{ .{ .name = "scope_komira", .text = q }, .{ .name = "platform", .text = PLATFORM }, .{ .name = "kindless", .text = "{\"komira//a:x\": {}}" } };
    try t.expectEqualStrings(
        "roots/komira/a:not_a_test\nroots/komira/a:undeclared\ntest_roots/komira/a:declares\n",
        try h.accepted(FIXTURE_DATA, &inputs),
    );
    var c = try h.ctx(FIXTURE_DATA, &inputs);
    const ts = try c.targets("scope_komira");
    try t.expect(try ci.isTest(&c, ts[0]));
    try t.expect(!try ci.isTest(&c, ts[1]));
    try t.expect(!try ci.isTest(&c, ts[2]));
    const nameless = try c.targets("kindless");
    try t.expectError(error.BadInput, ci.isTest(&c, nameless[0]));
    try t.expectEqualStrings("komira//a:x has no buck.type", c.why);
    try t.expectError(error.BadInput, ci.roots(&c, nameless));
    try t.expectEqualStrings("komira//a:x has no buck.type", c.why);
}

test "a new check that nothing depends on gets its file" {
    var h = Harness.init();
    defer h.deinit();
    const grown = try h.edit(GRAPH_KOMIRA, "\"komira//:agents_md_cases\": {", "\"komira//:new_check\": {\"buck.type\": \"zig_exe_rule\", \"buck.deps\": []},\n \"komira//:agents_md_cases\": {");
    const inputs = cutInputs(grown, GRAPH_TESTS);
    var want = std.ArrayList(u8).empty;
    try want.appendSlice(h.arena.allocator(), "roots/komira/:agents_md_cases\nroots/komira/:new_check\n");
    try want.appendSlice(h.arena.allocator(), CUT_ANSWER["roots/komira/:agents_md_cases\n".len..]);
    try t.expectEqualStrings(want.items, try h.accepted(REAL_DATA, &inputs));
}

test "a check that gains a dependent loses its file" {
    var h = Harness.init();
    defer h.deinit();
    const depended = try h.edit(GRAPH_KOMIRA, "\"komira//tools/build/markdown:markdown\",", "\"komira//src/proto_codec:test_copy_hazard\",\n \"komira//tools/build/markdown:markdown\",");
    const inputs = cutInputs(depended, GRAPH_TESTS);
    try t.expectEqualStrings(comptime cutRootsWithout(&.{"test_roots/komira/src/proto_codec:test_copy_hazard"}), try h.accepted(REAL_DATA, &inputs));
}

test "a test kind without labels is filed under roots" {
    var h = Harness.init();
    defer h.deinit();
    const plain = try h.edit(GRAPH_KOMIRA, "    ],\n    \"labels\": [],\n", "    ],\n");
    const inputs = cutInputs(plain, GRAPH_TESTS);
    const want = comptime cutRootsWithout(&.{"test_roots/komira/src/proto_codec:test_copy_hazard"});
    var text = std.ArrayList(u8).empty;
    // roots/ sorts before test_roots/: the moved file lands among the roots of komira.
    const marker = "roots/komira/tools/build/lint/surface_grounding";
    const at = std.mem.indexOf(u8, want, marker).?;
    try text.appendSlice(h.arena.allocator(), want[0..at]);
    try text.appendSlice(h.arena.allocator(), "roots/komira/src/proto_codec:test_copy_hazard\n");
    try text.appendSlice(h.arena.allocator(), want[at..]);
    try t.expectEqualStrings(text.items, try h.accepted(REAL_DATA, &inputs));
}

test "a target a registration depends on stays a root, and loses its file when the kind is no registration" {
    var h = Harness.init();
    defer h.deinit();
    const inputs = cutInputs(GRAPH_KOMIRA, GRAPH_TESTS);
    try t.expect(std.mem.indexOf(u8, try h.accepted(REAL_DATA, &inputs), "roots/komira/tools/build/platforms:darwin-arm64\n") != null);
    const without = REAL_HEAD ++ NAMING ++ PLATFORM_ROW;
    try t.expectEqualStrings(
        comptime cutRootsWithout(&.{"roots/komira/tools/build/platforms:darwin-arm64"}),
        try h.accepted(without, &inputs),
    );
}

test "a test a lint names without building stays a root, and loses its file when the kind names nothing" {
    var h = Harness.init();
    defer h.deinit();
    const inputs = cutInputs(GRAPH_KOMIRA, GRAPH_TESTS);
    const without = REAL_HEAD ++ REGISTRATIONS ++ PLATFORM_ROW;
    try t.expectEqualStrings(
        comptime cutRootsWithout(&.{
            "roots/komira/tools/build/lint/surface_grounding:surface_grounding",
            "roots/tests/functional/surface_capability_matrix/src/tests/e2e/pandas_e2e:pandas_e2e",
            "test_roots/tests/functional/surface_capability_matrix/src/tests/e2e/pandas_e2e:test_filter",
            "test_roots/tests/functional/surface_capability_matrix/src/tests/e2e/polars_e2e:test_filter",
        }),
        try h.accepted(without, &inputs),
    );
}

test "the queries are the expression of each cell of the scope and the platform's neighbourhood" {
    var h = Harness.init();
    defer h.deinit();
    var c = try h.ctx(REAL_DATA, &.{});
    const qs = try ci.twin.queries(&c);
    try t.expectEqual(@as(usize, 3), qs.len);
    try t.expectEqualStrings("scope_komira", qs[0].name);
    try t.expectEqualStrings("komira", qs[0].cell);
    try t.expectEqualStrings("^(buck\\.type|buck\\.deps|labels|target_compatible_with)$", qs[0].attrs);
    try t.expectEqualStrings(
        "((komira//... - komira//tools/build/cells/...)) - komira//ci: - (komira//third_party/python/...) - (attrregexfilter(name, '_macos_arm64$', komira//python/docs/tasks:))",
        qs[0].expr,
    );
    try t.expectEqualStrings("scope_tests", qs[1].name);
    try t.expectEqualStrings("tests", qs[1].cell);
    try t.expectEqualStrings(qs[0].attrs, qs[1].attrs);
    try t.expectEqualStrings("((tests//functional/...)) - (tests//functional/surface_capability_matrix/src/tests/e2e/pandas_e2e:test_mac)", qs[1].expr);
    try t.expectEqualStrings("platform", qs[2].name);
    try t.expectEqualStrings("komira", qs[2].cell);
    try t.expectEqualStrings("^(buck\\.type|actual|constraint_values)$", qs[2].attrs);
    try t.expectEqualStrings("deps(komira//tools/build/platforms:host, 1)", qs[2].expr);
}

test "the fixture's query joins its rows and removes the aggregate's package" {
    var h = Harness.init();
    defer h.deinit();
    var c = try h.ctx(FIXTURE_DATA, &.{});
    const qs = try ci.twin.queries(&c);
    try t.expectEqual(@as(usize, 2), qs.len);
    try t.expectEqualStrings(
        "((" ++ FIXTURE ++ ":leaf_src) + (" ++ FIXTURE ++ ":lonely_src) + (" ++ FIXTURE ++ ":leaf) + (" ++ FIXTURE ++ ":mid) + (" ++ FIXTURE ++ ":top) + (" ++ FIXTURE ++ ":lonely)) - " ++ FIXTURE ++ "/agg:",
        qs[0].expr,
    );
}

test "an aggregate of another cell subtracts nothing, and an excluded pattern of a cell without rows is dropped" {
    var h = Harness.init();
    defer h.deinit();
    var c = try h.ctx("", &.{});
    const qs = try ci.scopeQueries(&c, &.{"komira//a/..."}, "tests//ci:pr", &.{ "komira//a/b:c", "other//x:y" });
    try t.expectEqual(@as(usize, 1), qs.len);
    try t.expectEqualStrings("((komira//a/...)) - (komira//a/b:c)", qs[0].expr);
}

test "a row names its cell before its first slashes, whatever stands before the cell" {
    try t.expectEqualStrings("komira", ci.cellOf("komira//a:b").?);
    try t.expectEqualStrings("tests", ci.cellOf("attrregexfilter(name, 'x', tests//a:)").?);
    try t.expectEqualStrings("my-cell_2", ci.cellOf("my-cell_2//a").?);
    try t.expect(ci.cellOf("a/b") == null);
    try t.expect(ci.cellOf("//a:b") == null);
    try t.expect(ci.cellOf("x (//a:b)") == null);
}

test "the rule name of a kind is the part after its last colon" {
    try t.expectEqualStrings("filegroup", ci.shortKind("prelude//core_rules.bzl:filegroup"));
    try t.expectEqualStrings("gen_unmigrated", ci.shortKind("komira//tools/build/gen/defs.bzl@tests:gen_unmigrated"));
    try t.expectEqualStrings("zig_test_rule", ci.shortKind("zig_test_rule"));
}

test "the platform's constraints come through an alias or from the platform itself" {
    var h = Harness.init();
    defer h.deinit();
    const direct =
        \\{"komira//p:linux": {"buck.type": "platform", "constraint_values": ["c//os:linux"]}}
    ;
    const inputs = [_]Input{ .{ .name = "platform", .text = PLATFORM }, .{ .name = "direct", .text = direct } };
    var c = try h.ctx("", &inputs);
    try expectLabels(
        &.{ "prelude//os/constraints:linux", "prelude//cpu/constraints:x86_64" },
        try ci.platformConstraints(&c, "platform", "komira//tools/build/platforms:host"),
    );
    try expectLabels(&.{"c//os:linux"}, try ci.platformConstraints(&c, "direct", "komira//p:linux"));
}

test "a platform the query does not describe is refused, naming what is missing" {
    var h = Harness.init();
    defer h.deinit();
    const alias_without_actual =
        \\{"komira//p:a": {"buck.type": "alias"}}
    ;
    const alias_to_nothing =
        \\{"komira//p:a": {"buck.type": "alias", "actual": "komira//p:gone"}}
    ;
    const alias_loop =
        \\{"komira//p:a": {"buck.type": "alias", "actual": "komira//p:b"}, "komira//p:b": {"buck.type": "alias", "actual": "komira//p:a"}}
    ;
    const no_constraints =
        \\{"komira//p:a": {"buck.type": "platform"}}
    ;
    const no_kind =
        \\{"komira//p:a": {}}
    ;
    const cases = [_][2][]const u8{
        .{ alias_without_actual, "the alias komira//p:a has no actual" },
        .{ alias_to_nothing, "the query q holds no komira//p:gone" },
        .{ alias_loop, "the aliases of komira//p:a do not end in a platform" },
        .{ no_constraints, "komira//p:a has no constraint_values" },
        .{ no_kind, "komira//p:a has no buck.type" },
    };
    for (cases) |case| {
        const inputs = [_]Input{.{ .name = "q", .text = case[0] }};
        var c = try h.ctx("", &inputs);
        try t.expectError(error.BadInput, ci.platformConstraints(&c, "q", "komira//p:a"));
        try t.expectEqualStrings(case[1], c.why);
    }
}

test "the scope's rows are refused when they name no cell or no label" {
    var h = Harness.init();
    defer h.deinit();
    var c = try h.ctx("", &.{});
    const cases = [_]struct { []const []const u8, []const u8, []const []const u8, []const u8 }{
        .{ &.{"komira//a:b"}, "komira//ci", &.{}, "the aggregate `komira//ci` is not a label" },
        .{ &.{"komira//a:b"}, "ci:pr", &.{}, "the aggregate `ci:pr` names no cell" },
        .{ &.{"a:b"}, "komira//ci:pr", &.{}, "the universe row `a:b` names no cell" },
        .{ &.{"komira//a:b"}, "komira//ci:pr", &.{"a:b"}, "the excluded pattern `a:b` names no cell" },
    };
    for (cases) |case| {
        try t.expectError(error.BadInput, ci.scopeQueries(&c, case[0], case[1], case[2]));
        try t.expectEqualStrings(case[3], c.why);
    }
}

test "an input that is not what the twin reads is refused with its reason" {
    var h = Harness.init();
    defer h.deinit();
    const inputs = cutInputs(GRAPH_KOMIRA, GRAPH_TESTS);
    try t.expectEqualStrings("the data holds 0 `platform` rows, not one", try h.bad(REAL_HEAD, &inputs));
    try t.expectEqualStrings("the data holds 0 `aggregate` rows, not one", try h.bad(PLATFORM_ROW, &inputs));
    try t.expectEqualStrings("no --query scope_tests=<file> was given", try h.bad(REAL_DATA, &.{ inputs[0], inputs[2] }));
    try t.expectEqualStrings("no --query platform=<file> was given", try h.bad(REAL_DATA, &.{ inputs[0], inputs[1] }));
    try t.expectEqualStrings("the query scope_komira is not JSON", try h.bad(REAL_DATA, &.{ .{ .name = "scope_komira", .text = "{" }, inputs[1], inputs[2] }));
    try t.expectEqualStrings("komira//a:x has no buck.type", try h.bad(FIXTURE_DATA, &fixtureInputs("{\"komira//a:x\": {}}")));
    try t.expectEqualStrings(
        "the target_compatible_with of komira//a:x is neither a list nor a select",
        try h.bad(FIXTURE_DATA, &fixtureInputs("{\"komira//a:x\": {\"buck.type\": \"k\", \"target_compatible_with\": \"linux\"}}")),
    );
    try t.expectEqualStrings(
        "the target_compatible_with of komira//a:x is not a list of strings",
        try h.bad(FIXTURE_DATA, &fixtureInputs("{\"komira//a:x\": {\"buck.type\": \"k\", \"target_compatible_with\": [1]}}")),
    );
    try t.expectEqualStrings(
        "the buck.deps of komira//a:x is not a list of strings",
        try h.bad(FIXTURE_DATA, &fixtureInputs("{\"komira//a:x\": {\"buck.type\": \"k\", \"buck.deps\": 3}}")),
    );
}

test "a platform label without a cell is refused when the queries are asked for" {
    var h = Harness.init();
    defer h.deinit();
    var c = try h.ctx("aggregate\tkomira//ci:pr\nplatform\thost\n", &.{});
    try t.expectError(error.BadInput, ci.twin.queries(&c));
    try t.expectEqualStrings("the platform `host` names no cell", c.why);
}

test "a label without a cell cannot be filed" {
    var h = Harness.init();
    defer h.deinit();
    var c = try h.ctx("", &.{});
    try t.expectError(error.BadInput, ci.rootFiles(&c, &.{.{ .label = "a:b", .test_root = false }}));
    try t.expectEqualStrings("the label a:b names no cell", c.why);
}

test "no root gives no line" {
    var h = Harness.init();
    defer h.deinit();
    const inputs = fixtureInputs("{}");
    try t.expectEqualStrings("", try h.accepted(FIXTURE_DATA, &inputs));
}

fn answerUnderFailures(failing: std.mem.Allocator, data: []const u8, inputs: []const Input) !void {
    var owning = Owning.init(failing);
    defer owning.deinit();
    const a = owning.allocator();
    const rows = (try twinkit.Data.parse(a, data)) orelse return error.TestBadData;
    var c: twinkit.Ctx = .{ .a = a, .dir = std.fs.cwd(), .data = rows, .inputs = inputs };
    _ = ci.twin.answer(&c) catch |e| switch (e) {
        error.BadInput => return,
        else => return e,
    };
    _ = try ci.twin.queries(&c);
    const targets = try c.targets("scope_komira");
    if (targets.len > 0) _ = ci.closure(&c, targets, targets[0].label, "komira//") catch |e| switch (e) {
        error.BadInput => return,
        else => return e,
    };
}

fn queriesUnderFailures(failing: std.mem.Allocator, data: []const u8) !void {
    var owning = Owning.init(failing);
    defer owning.deinit();
    const a = owning.allocator();
    const rows = (try twinkit.Data.parse(a, data)) orelse return error.TestBadData;
    var c: twinkit.Ctx = .{ .a = a, .dir = std.fs.cwd(), .data = rows };
    _ = ci.twin.queries(&c) catch |e| switch (e) {
        error.BadInput => return,
        else => return e,
    };
}

test "an allocation that fails at any point ends the answer with OutOfMemory, never a verdict" {
    var h = Harness.init();
    defer h.deinit();
    const cut = cutInputs(GRAPH_KOMIRA, GRAPH_TESTS);
    const fixture = fixtureInputs(FIXTURE_SCOPE);
    const macos = fixtureInputs("{\"komira//a:x\": {\"buck.type\": \"k\", \"buck.deps\": [], \"target_compatible_with\": [\"prelude//os/constraints:macos\"]}}");
    const bad_compat = fixtureInputs("{\"komira//a:x\": {\"buck.type\": \"k\", \"target_compatible_with\": 1}}");
    const no_kind = fixtureInputs("{\"komira//a:x\": {}}");
    const no_cell = fixtureInputs("{\"a:b\": {\"buck.type\": \"k\"}}");
    try t.checkAllAllocationFailures(t.allocator, answerUnderFailures, .{ REAL_DATA, @as([]const Input, &cut) });
    try t.checkAllAllocationFailures(t.allocator, answerUnderFailures, .{ FIXTURE_DATA, @as([]const Input, &fixture) });
    try t.checkAllAllocationFailures(t.allocator, answerUnderFailures, .{ FIXTURE_DATA, @as([]const Input, &macos) });
    try t.checkAllAllocationFailures(t.allocator, answerUnderFailures, .{ FIXTURE_DATA, @as([]const Input, &bad_compat) });
    try t.checkAllAllocationFailures(t.allocator, answerUnderFailures, .{ FIXTURE_DATA, @as([]const Input, &no_kind) });
    try t.checkAllAllocationFailures(t.allocator, answerUnderFailures, .{ FIXTURE_DATA, @as([]const Input, &no_cell) });
    try t.checkAllAllocationFailures(t.allocator, answerUnderFailures, .{ "platform\thost\n", @as([]const Input, &.{}) });
    try t.checkAllAllocationFailures(t.allocator, queriesUnderFailures, .{"aggregate\tkomira//ci:pr\nplatform\thost\n"});
    try t.checkAllAllocationFailures(t.allocator, answerUnderFailures, .{ "aggregate\tx\nplatform\tkomira//p:q\nuniverse\ta:b\n", @as([]const Input, &.{}) });
}

fn runOf(a: std.mem.Allocator, dir: std.fs.Dir, args: []const []const u8, out: []u8, err: []u8) !struct { u8, []const u8, []const u8 } {
    var ow = std.Io.Writer.fixed(out);
    var ew = std.Io.Writer.fixed(err);
    const code = try twinkit.run(a, dir, ci.twin, args, &ow, &ew);
    return .{ code, ow.buffered(), ew.buffered() };
}

test "the command prints the queries, and writes an empty file under --out for each root it prints" {
    var h = Harness.init();
    defer h.deinit();
    const a = h.arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "data.tsv", .data = REAL_DATA });
    try tmp.dir.writeFile(.{ .sub_path = "komira.json", .data = GRAPH_KOMIRA });
    try tmp.dir.writeFile(.{ .sub_path = "tests.json", .data = GRAPH_TESTS });
    try tmp.dir.writeFile(.{ .sub_path = "platform.json", .data = PLATFORM });
    var out: [1 << 14]u8 = undefined;
    var err: [4096]u8 = undefined;

    var r = try runOf(a, tmp.dir, &.{ "queries", "--data", "data.tsv" }, &out, &err);
    try t.expectEqual(@as(u8, 0), r[0]);
    try t.expect(std.mem.startsWith(u8, r[1], "scope_komira\tkomira\t^(buck\\.type|buck\\.deps|labels|target_compatible_with)$\t((komira//... - "));
    try t.expect(std.mem.endsWith(u8, r[1], "\tdeps(komira//tools/build/platforms:host, 1)\n"));

    r = try runOf(a, tmp.dir, &.{ "answer", "--data", "data.tsv", "--query", "scope_komira=komira.json", "--query", "scope_tests=tests.json", "--query", "platform=platform.json", "--out", "generated" }, &out, &err);
    try t.expectEqual(@as(u8, 0), r[0]);
    try t.expectEqualStrings(CUT_ANSWER, r[1]);
    for (CUT_ROOTS) |path| {
        var f = try tmp.dir.openFile(try std.fmt.allocPrint(a, "generated/{s}", .{path}), .{});
        defer f.close();
        try t.expectEqual(@as(u64, 0), (try f.stat()).size);
    }
}
