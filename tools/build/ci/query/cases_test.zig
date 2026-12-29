//! The cases of ci_cases (cases.zig). The fixtures of testdata/ are cut from the output of
//! `buildrules uquery` over graph stores `buildrules graph from-buck2` made from `buck2 uquery
//! --output-all-attributes --json //...`:
//!
//!   fixture_scope.json   the query fixture_scope: the targets of tools/build/ci/fixture less the
//!                        package of its aggregates (shared with roots_test.zig);
//!   fixture_graph.json   `deps(<agg_complete> + <agg_missing>)` over tools/build/ci/fixture/agg,
//!                        printing buck.type and buck.deps;
//!   platform.json        the query `deps(komira//tools/build/platforms:host, 1)`;
//!   tasks_before.json, tasks_after.json  `komira//python/docs/task_tree_fixture/before:` and
//!                        `.../after:`, whole;
//!   tasks_real_graph.json  `komira//python/docs/tasks:` cut to the twelve roots of the package,
//!                        :llms, :examples, :pages, :docs_check, :doc_tree, two task directories
//!                        (one with a probe), the file groups and the macOS twins of some of them;
//!                        each buck.deps list is cut to the labels kept;
//!   tasks_real_scope.json  the same cut of the query the script's check_nodes asks (the package
//!                        less `komira//ci:` and the EXCLUDED rows of the cell komira), so the macOS
//!                        twins are not in it.
//!
//! The expected values are the ones tools/build/ci/cases.bxl and tasks_cases.bzl assert over the
//! same graph (the checks and roots of the fixture, the roots of the real tasks package, the roots
//! of each task tree). The failure texts are the format strings of those scripts, filled in.
const std = @import("std");
const t = std.testing;
const twinkit = @import("twinkit");
const darwin_src = @import("darwin_src");
const cases = @import("cases.zig");
const Owning = @import("testkit").Owning;
const Input = twinkit.Input;

const FIXTURE_SCOPE = @embedFile("testdata/fixture_scope.json");
const FIXTURE_GRAPH = @embedFile("testdata/fixture_graph.json");
const PLATFORM = @embedFile("testdata/platform.json");
const TASKS_BEFORE = @embedFile("testdata/tasks_before.json");
const TASKS_AFTER = @embedFile("testdata/tasks_after.json");
const TASKS_REAL_GRAPH = @embedFile("testdata/tasks_real_graph.json");
const TASKS_REAL_SCOPE = @embedFile("testdata/tasks_real_scope.json");

// The rows of EXCLUDED the cases use, and the labels each of their queries lists (cut).
const EXCLUDED_0 = "[\"komira//third_party/python:cpython\", \"komira//third_party/python:cloudpickle-cp314\"]";
const EXCLUDED_1 = "[\"tests//functional/surface_capability_matrix/src/tests/e2e/pandas_e2e:test_mac\"]";
const EXCLUDED_2 = "[\"komira//python/docs/tasks:1-read-csv-file_macos_arm64\", \"komira//python/docs/tasks:examples_macos_arm64\"]";
const LIBRARIES = "[\"komira//src/agg:agg\", \"komira//src/so:libkomira_x86_64_v2\"]";

const REGENERATE = "out=$(./buck2 bxl komira//tools/build/ci/targets.bxl:generate) && [ -d \"$out\" ] && [ \"$out\" != / ] && git rm -rqf --ignore-unmatch ci/roots ci/test_roots && git clean -fdq -- ci/roots ci/test_roots && cp -rL --no-preserve=mode \"$out\"/. ci/ && git add ci/roots ci/test_roots";

const CI_ROWS = "aggregate\tkomira//ci:pr\n" ++
    "source_kind\tprelude//core_rules.bzl:export_file\n" ++
    "source_kind\tprelude//core_rules.bzl:filegroup\n" ++
    "source_kind\tkomira//tools/build/gen/defs.bzl:gen_unmigrated\n" ++
    "registration_kind\tlocal_execution_platforms\n" ++
    "registration_kind\tremote_execution_platforms\n" ++
    "naming_kind\t_surface_capability_matrix_rule\n" ++
    "platform\tkomira//tools/build/platforms:host\n" ++
    "ci_excluded\tkomira//third_party/python/...\n" ++
    "ci_excluded\ttests//functional/surface_capability_matrix/src/tests/e2e/pandas_e2e:test_mac\n" ++
    "ci_excluded\tattrregexfilter(name, '_macos_arm64$', komira//python/docs/tasks:)\n";
const CI_REGENERATE_ROW = "ci_regenerate\t" ++ REGENERATE ++ "\n";
const DARWIN_REGENERATE = "write release/darwin_src again";
const DARWIN_ROWS = "scope\tkomira//src/...\n" ++
    "kinds\tmojo_library|mojo_shared_lib\n" ++
    "path\trelease/darwin_src\n" ++
    "regenerate\t" ++ DARWIN_REGENERATE ++ "\n" ++
    "excluded\tkomira//src/so:libkomira_x86_64_v2\tkomira-limit:isa-variants-linux-x86-64: x86-64 machine code no other platform builds\n" ++
    "one_of_each\tmojo_library_rule\tkomira//src/agg:agg\n";
/// The lists of tasks_cases.bzl, as twins_data writes them: the checks of each fixture tree and
/// the roots of the real package the fixtures were cut to.
const TASK_ROWS = "task_tree_after_check\t1-a\n" ++
    "task_tree_after_check\t2-b\n" ++
    "task_tree_after_check\t2-b__probe_x\n" ++
    "task_tree_after_check\t3-c\n" ++
    "task_tree_after_check\texamples\n" ++
    "task_tree_before_check\t1-a\n" ++
    "task_tree_before_check\t2-b\n" ++
    "task_tree_before_check\t2-b__probe_x\n" ++
    "task_tree_before_check\texamples\n" ++
    "tasks_real_root\texamples_py311\n" ++
    "tasks_real_root\texamples_py312\n" ++
    "tasks_real_root\texamples_py314\n" ++
    "tasks_real_root\tframes_only\n" ++
    "tasks_real_root\tllms\n" ++
    "tasks_real_root\trefuses_example_that_calls_sql\n" ++
    "tasks_real_root\trefuses_example_that_is_not_python\n" ++
    "tasks_real_root\trefuses_example_that_raises\n" ++
    "tasks_real_root\trefuses_example_that_registers_a_table\n" ++
    "tasks_real_root\trefuses_probe_that_runs\n" ++
    "tasks_real_root\trefuses_probe_with_another_error\n" ++
    "tasks_real_root\trefuses_wrong_expected_output\n";
const DATA = CI_ROWS ++ CI_REGENERATE_ROW ++ DARWIN_ROWS ++ TASK_ROWS;

const FIXTURE = "komira//tools/build/ci/fixture";
const AGG_COMPLETE = FIXTURE ++ "/agg:agg_complete";
const AGG_MISSING = FIXTURE ++ "/agg:agg_missing";
const TASKS = "komira//python/docs/tasks";
const BEFORE = "komira//python/docs/task_tree_fixture/before";
const AFTER = "komira//python/docs/task_tree_fixture/after";
const DARWIN_FILE = "release/darwin_src/komira/src/agg:agg";

/// The outputs of the queries the twin asks for, each replaceable.
const Set = struct {
    fixture_scope: []const u8 = FIXTURE_SCOPE,
    fixture_graph: []const u8 = FIXTURE_GRAPH,
    tasks_before: []const u8 = TASKS_BEFORE,
    tasks_after: []const u8 = TASKS_AFTER,
    tasks_scope: []const u8 = TASKS_REAL_SCOPE,
    tasks_graph: []const u8 = TASKS_REAL_GRAPH,
    excluded_0: []const u8 = EXCLUDED_0,
    excluded_1: []const u8 = EXCLUDED_1,
    excluded_2: []const u8 = EXCLUDED_2,
    libraries: []const u8 = LIBRARIES,
    platform: []const u8 = PLATFORM,

    fn inputs(s: Set) [11]Input {
        return .{
            .{ .name = "fixture_scope", .text = s.fixture_scope },
            .{ .name = "fixture_graph", .text = s.fixture_graph },
            .{ .name = "tasks_before", .text = s.tasks_before },
            .{ .name = "tasks_after", .text = s.tasks_after },
            .{ .name = "tasks_scope", .text = s.tasks_scope },
            .{ .name = "tasks_graph", .text = s.tasks_graph },
            .{ .name = "excluded_0", .text = s.excluded_0 },
            .{ .name = "excluded_1", .text = s.excluded_1 },
            .{ .name = "excluded_2", .text = s.excluded_2 },
            .{ .name = "libraries", .text = s.libraries },
            .{ .name = "platform", .text = s.platform },
        };
    }
};

const Harness = struct {
    arena: std.heap.ArenaAllocator,
    tmp: t.TmpDir,

    /// A checkout holding the file of the one library the macOS list names.
    fn init() !Harness {
        var h: Harness = .{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{ .iterate = true }) };
        try h.tmp.dir.makePath("release/darwin_src/komira/src");
        try h.tmp.dir.writeFile(.{ .sub_path = DARWIN_FILE, .data = "" });
        return h;
    }
    fn deinit(h: *Harness) void {
        h.tmp.cleanup();
        h.arena.deinit();
    }
    fn ctx(h: *Harness, data: []const u8, inputs: []const Input) !twinkit.Ctx {
        const a = h.arena.allocator();
        const rows = (try twinkit.Data.parse(a, data)) orelse return error.TestBadData;
        return .{ .a = a, .dir = h.tmp.dir, .data = rows, .inputs = inputs };
    }
    fn verdict(h: *Harness, data: []const u8, set: Set) !twinkit.Verdict {
        const inputs = set.inputs();
        var c = try h.ctx(data, &inputs);
        return cases.twin.answer(&c);
    }
    /// The failures the twin refuses with, after its count line.
    fn refused(h: *Harness, data: []const u8, set: Set) ![]const u8 {
        return switch (try h.verdict(data, set)) {
            .refused => |s| s,
            .accepted => error.TestExpectedRefusal,
        };
    }
    /// Why the twin cannot read `data` and `set`.
    fn bad(h: *Harness, data: []const u8, set: Set) ![]const u8 {
        const inputs = set.inputs();
        var c = try h.ctx(data, &inputs);
        _ = cases.twin.answer(&c) catch |e| switch (e) {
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
    fn fmt(h: *Harness, comptime f: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(h.arena.allocator(), f, args);
    }
};

/// The failure text of the cases: the count line and each case.
fn failed(h: *Harness, cases_text: []const []const u8) ![]const u8 {
    return h.fmt("{d} case(s) failed:\n  {s}", .{ cases_text.len, try std.mem.join(h.arena.allocator(), "\n  ", cases_text) });
}

/// The quote Starlark prints around a string of a list.
const Q = "\"";

const REAL_ROOTS_HEAD = Q ++ TASKS ++ ":examples_py311" ++ Q ++ ", " ++ Q ++ TASKS ++ ":examples_py312" ++ Q ++ ", " ++ Q ++ TASKS ++ ":examples_py314" ++ Q ++ ", " ++ Q ++ TASKS ++ ":frames_only" ++ Q ++ ", " ++ Q ++ TASKS ++ ":llms" ++ Q;
const REAL_ROOTS_TAIL = Q ++ TASKS ++ ":refuses_example_that_calls_sql" ++ Q ++ ", " ++ Q ++ TASKS ++ ":refuses_example_that_is_not_python" ++ Q ++ ", " ++ Q ++ TASKS ++ ":refuses_example_that_raises" ++ Q ++ ", " ++ Q ++ TASKS ++ ":refuses_example_that_registers_a_table" ++ Q ++ ", " ++ Q ++ TASKS ++ ":refuses_probe_that_runs" ++ Q ++ ", " ++ Q ++ TASKS ++ ":refuses_probe_with_another_error" ++ Q ++ ", " ++ Q ++ TASKS ++ ":refuses_wrong_expected_output" ++ Q;
const REAL_ROOTS = "[" ++ REAL_ROOTS_HEAD ++ ", " ++ REAL_ROOTS_TAIL ++ "]";
const REAL_ROOTS_NOTE = ": a task's target must be reached from :examples, not be a row of its own";

const LLMS_DEPS = "\"komira//python/docs/tasks:docs_check\",\n   \"komira//python/docs/tasks:examples\",\n   \"komira//python/docs/tasks:pages\",\n   \"komira//python/docs/tasks:tree\"";
const LLMS_WITHOUT_PAGES = "\"komira//python/docs/tasks:docs_check\",\n   \"komira//python/docs/tasks:examples\",\n   \"komira//python/docs/tasks:tree\"";
const LLMS_WITHOUT_BOTH = "\"komira//python/docs/tasks:docs_check\",\n   \"komira//python/docs/tasks:tree\"";

/// A data file and the query outputs the twin reads with it.
const Scenario = struct { data: []const u8 = DATA, set: Set = .{} };

fn excludedRowsEmpty(_: *Harness) !Scenario {
    return .{ .set = .{ .excluded_1 = "[]", .excluded_2 = "[]" } };
}

fn midIsSource(h: *Harness) !Scenario {
    return .{ .set = .{ .fixture_scope = try h.edit(FIXTURE_SCOPE, "fixture:mid\": {\n    \"buck.type\": \"_ci_aggregate_rule\"", "fixture:mid\": {\n    \"buck.type\": \"filegroup\"") } };
}

fn completeLeavesLonelyOut(h: *Harness) !Scenario {
    return .{ .set = .{ .fixture_graph = try h.edit(FIXTURE_GRAPH, "fixture:top\",\n      \"komira//tools/build/ci/fixture:lonely\"\n    ]\n  }\n}", "fixture:top\"\n    ]\n  }\n}") } };
}

fn completeReachesNothing(h: *Harness) !Scenario {
    return .{ .set = .{ .fixture_graph = try h.edit(FIXTURE_GRAPH, "\"buck.deps\": [\n      \"komira//tools/build/ci/fixture:top\",\n      \"komira//tools/build/ci/fixture:lonely\"\n    ]", "\"buck.deps\": []") } };
}

fn missingReachesLonely(h: *Harness) !Scenario {
    return .{ .set = .{ .fixture_graph = try h.edit(FIXTURE_GRAPH, "fixture:top\"\n    ]\n  },\n  \"komira//tools/build/ci/fixture:lonely_src\"", "fixture:top\",\n      \"komira//tools/build/ci/fixture:lonely\"\n    ]\n  },\n  \"komira//tools/build/ci/fixture:lonely_src\"") } };
}

const PLAIN_COMMAND = "write ci/roots with targets.bxl:generate by hand";
const BARE_COMMAND = "out=$(./buck2 bxl komira//tools/build/ci/targets.bxl:generate) && [ -d \"$out\" ] && [ \"$out\" != / ] && git rm -rf ci/roots && cp -rL \"$(./buck2 bxl komira//tools/build/ci/targets.bxl:generate)\"/. ci/";

fn regenerateIs(h: *Harness, command: []const u8) !Scenario {
    return .{ .data = try h.edit(DATA, CI_REGENERATE_ROW, try h.fmt("ci_regenerate\t{s}\n", .{command})) };
}

fn taskDirectoryAdded(h: *Harness) !Scenario {
    return .{ .set = .{ .tasks_after = try h.edit(
        TASKS_AFTER,
        "\"komira//python/docs/task_tree_fixture/after:3-c\",\n      \"komira//python/docs/task_tree_fixture/after:2-b__probe_x\"",
        "\"komira//python/docs/task_tree_fixture/after:2-b__probe_x\"",
    ) } };
}

fn probeOutOfBeforeTree(h: *Harness) !Scenario {
    return .{ .set = .{ .tasks_before = try h.edit(
        TASKS_BEFORE,
        "\"komira//python/docs/task_tree_fixture/before:2-b\",\n      \"komira//python/docs/task_tree_fixture/before:2-b__probe_x\"\n    ],",
        "\"komira//python/docs/task_tree_fixture/before:2-b\"\n    ],",
    ) } };
}

fn taskDirectoryIsSource(h: *Harness) !Scenario {
    return .{ .set = .{ .tasks_before = try h.edit(TASKS_BEFORE, "before:2-b\": {\n    \"buck.type\": \"_wheel_install_test\"", "before:2-b\": {\n    \"buck.type\": \"filegroup\"") } };
}

fn taskDirectoryRenamed(h: *Harness) !Scenario {
    return .{ .set = .{ .tasks_before = try h.edit(TASKS_BEFORE, "before:2-b\": {", "before:2-c\": {") } };
}

fn pagesOutOfLlms(h: *Harness) !Scenario {
    return .{ .set = .{
        .tasks_scope = try h.edit(TASKS_REAL_SCOPE, LLMS_DEPS, LLMS_WITHOUT_PAGES),
        .tasks_graph = try h.edit(TASKS_REAL_GRAPH, LLMS_DEPS, LLMS_WITHOUT_PAGES),
    } };
}

fn examplesAndPagesOutOfLlms(h: *Harness) !Scenario {
    return .{ .set = .{ .tasks_graph = try h.edit(TASKS_REAL_GRAPH, LLMS_DEPS, LLMS_WITHOUT_BOTH) } };
}

fn taskOutOfExamples(h: *Harness) !Scenario {
    return .{ .set = .{ .tasks_graph = try h.edit(
        TASKS_REAL_GRAPH,
        "\"komira//python/docs/tasks:1-read-csv-file\",\n   \"komira//python/docs/tasks:100-read-csv-odd-delimiter-no-header\",",
        "\"komira//python/docs/tasks:100-read-csv-odd-delimiter-no-header\",",
    ) } };
}

fn noCheckInTasksPackage(_: *Harness) !Scenario {
    return .{ .set = .{ .tasks_scope = "{}" } };
}

fn labelWithoutColon(h: *Harness) !Scenario {
    return .{ .set = .{ .tasks_scope = try h.edit(
        TASKS_REAL_SCOPE,
        "\"komira//python/docs/tasks:llms\": {",
        "\"komira//python/docs/tasks\": {\"buck.type\": \"k\", \"buck.deps\": []},\n \"komira//python/docs/tasks:llms\": {",
    ) } };
}

test "the cases over the fixture package, the task trees, the real tasks package and the macOS list all hold" {
    var h = try Harness.init();
    defer h.deinit();
    switch (try h.verdict(DATA, .{})) {
        .accepted => |s| try t.expectEqualStrings("cases: table and real cases all passed\n", s),
        .refused => |s| {
            std.debug.print("{s}\n", .{s});
            return error.TestExpectedAcceptance;
        },
    }
}

test "a row of EXCLUDED that names no target is named" {
    var h = try Harness.init();
    defer h.deinit();
    const s = try excludedRowsEmpty(&h);
    try t.expectEqualStrings(try failed(&h, &.{
        "real: the EXCLUDED row 'tests//functional/surface_capability_matrix/src/tests/e2e/pandas_e2e:test_mac' names no target",
        "real: the EXCLUDED row 'attrregexfilter(name, '_macos_arm64$', komira//python/docs/tasks:)' names no target",
    }), try h.refused(s.data, s.set));
}

test "a check the fixture's scope loses, and the root that follows from it, are named with the lists" {
    var h = try Harness.init();
    defer h.deinit();
    const s = try midIsSource(&h);
    try t.expectEqualStrings(try failed(&h, &.{
        "real: the checks of the scope (sources are none): [" ++ Q ++ FIXTURE ++ ":leaf" ++ Q ++ ", " ++ Q ++ FIXTURE ++ ":lonely" ++ Q ++ ", " ++ Q ++ FIXTURE ++ ":top" ++ Q ++ "], wanted [" ++ Q ++ FIXTURE ++ ":leaf" ++ Q ++ ", " ++ Q ++ FIXTURE ++ ":lonely" ++ Q ++ ", " ++ Q ++ FIXTURE ++ ":mid" ++ Q ++ ", " ++ Q ++ FIXTURE ++ ":top" ++ Q ++ "]",
        "real: roots of the checks: [" ++ Q ++ FIXTURE ++ ":leaf" ++ Q ++ ", " ++ Q ++ FIXTURE ++ ":lonely" ++ Q ++ ", " ++ Q ++ FIXTURE ++ ":top" ++ Q ++ "], wanted [" ++ Q ++ FIXTURE ++ ":lonely" ++ Q ++ ", " ++ Q ++ FIXTURE ++ ":top" ++ Q ++ "]",
    }), try h.refused(s.data, s.set));
}

test "a complete aggregate that leaves a check out is named with the command that regenerates its list" {
    var h = try Harness.init();
    defer h.deinit();
    const one = try completeLeavesLonelyOut(&h);
    try t.expectEqualStrings(try failed(&h, &.{
        "real: guard over the complete aggregate failed: 1 check target(s) are outside " ++ AGG_COMPLETE ++ " (first 1): " ++ FIXTURE ++ ":lonely. Regenerate its list: " ++ REGENERATE,
    }), try h.refused(one.data, one.set));
    const all = try completeReachesNothing(&h);
    try t.expectEqualStrings(try failed(&h, &.{
        "real: guard over the complete aggregate failed: 4 check target(s) are outside " ++ AGG_COMPLETE ++ " (first 4): " ++ FIXTURE ++ ":leaf, " ++ FIXTURE ++ ":lonely, " ++ FIXTURE ++ ":mid, " ++ FIXTURE ++ ":top. Regenerate its list: " ++ REGENERATE,
    }), try h.refused(all.data, all.set));
}

test "an aggregate that is no longer missing a check is named, whatever command it prints" {
    var h = try Harness.init();
    defer h.deinit();
    const s = try missingReachesLonely(&h);
    try t.expectEqualStrings(try failed(&h, &.{
        "real: guard over an aggregate that leaves `lonely` out did not name it and the regeneration: ''",
        "real: the regeneration command in the guard message is not the fail-safe form: ''",
    }), try h.refused(s.data, s.set));
}

test "a regeneration command that does not start fail-safe, or holds the bare command substitution, is named" {
    var h = try Harness.init();
    defer h.deinit();
    const text = "1 check target(s) are outside " ++ AGG_MISSING ++ " (first 1): " ++ FIXTURE ++ ":lonely. Regenerate its list: ";
    for ([_][]const u8{ PLAIN_COMMAND, BARE_COMMAND }) |command| {
        const s = try regenerateIs(&h, command);
        try t.expectEqualStrings(try failed(&h, &.{
            try h.fmt("real: the regeneration command in the guard message is not the fail-safe form: '{s}{s}'", .{ text, command }),
        }), try h.refused(s.data, s.set));
    }
}

test "the root files that change when a task directory is added, and the roots behind them, are named" {
    var h = try Harness.init();
    defer h.deinit();
    const s = try taskDirectoryAdded(&h);
    try t.expectEqualStrings(try failed(&h, &.{
        "tasks: adding the task directory 3-c changed the root files ci/roots/komira/python/docs/tasks:3-c: the roots were [" ++ Q ++ BEFORE ++ ":examples" ++ Q ++ "], then [" ++ Q ++ AFTER ++ ":3-c" ++ Q ++ ", " ++ Q ++ AFTER ++ ":examples" ++ Q ++ "]",
        "tasks: the roots of " ++ AFTER ++ " are [" ++ Q ++ AFTER ++ ":3-c" ++ Q ++ ", " ++ Q ++ AFTER ++ ":examples" ++ Q ++ "], wanted only " ++ AFTER ++ ":examples",
        "tasks: " ++ AFTER ++ ":examples does not reach " ++ AFTER ++ ":3-c",
    }), try h.refused(s.data, s.set));
}

test "a root the first tree has and the second lacks changes the root files too" {
    var h = try Harness.init();
    defer h.deinit();
    const s = try probeOutOfBeforeTree(&h);
    try t.expectEqualStrings(try failed(&h, &.{
        "tasks: adding the task directory 3-c changed the root files ci/roots/komira/python/docs/tasks:2-b__probe_x: the roots were [" ++ Q ++ BEFORE ++ ":2-b__probe_x" ++ Q ++ ", " ++ Q ++ BEFORE ++ ":examples" ++ Q ++ "], then [" ++ Q ++ AFTER ++ ":examples" ++ Q ++ "]",
        "tasks: the roots of " ++ BEFORE ++ " are [" ++ Q ++ BEFORE ++ ":2-b__probe_x" ++ Q ++ ", " ++ Q ++ BEFORE ++ ":examples" ++ Q ++ "], wanted only " ++ BEFORE ++ ":examples",
        "tasks: " ++ BEFORE ++ ":examples does not reach " ++ BEFORE ++ ":2-b__probe_x",
    }), try h.refused(s.data, s.set));
}

test "a task tree whose checks are not its task directories and probes is named" {
    var h = try Harness.init();
    defer h.deinit();
    const s = try taskDirectoryIsSource(&h);
    try t.expectEqualStrings(try failed(&h, &.{
        "tasks: the checks of " ++ BEFORE ++ " are [" ++ Q ++ BEFORE ++ ":1-a" ++ Q ++ ", " ++ Q ++ BEFORE ++ ":2-b__probe_x" ++ Q ++ ", " ++ Q ++ BEFORE ++ ":examples" ++ Q ++ "], wanted [" ++ Q ++ BEFORE ++ ":1-a" ++ Q ++ ", " ++ Q ++ BEFORE ++ ":2-b" ++ Q ++ ", " ++ Q ++ BEFORE ++ ":2-b__probe_x" ++ Q ++ ", " ++ Q ++ BEFORE ++ ":examples" ++ Q ++ "]",
    }), try h.refused(s.data, s.set));
}

test "a task tree that reaches a label its query does not hold is refused, naming it" {
    var h = try Harness.init();
    defer h.deinit();
    const s = try taskDirectoryRenamed(&h);
    try t.expectEqualStrings("the query holds no " ++ BEFORE ++ ":2-b", try h.bad(s.data, s.set));
}

test "the roots of the real tasks package, and what :llms and :examples reach, are named when they change" {
    var h = try Harness.init();
    defer h.deinit();
    // :pages with no dependent is a root of its own, and :llms no longer reaches it.
    var s = try pagesOutOfLlms(&h);
    try t.expectEqualStrings(try failed(&h, &.{
        "tasks: the roots of " ++ TASKS ++ " are [" ++ REAL_ROOTS_HEAD ++ ", " ++ Q ++ TASKS ++ ":pages" ++ Q ++ ", " ++ REAL_ROOTS_TAIL ++ "], wanted " ++ REAL_ROOTS ++ REAL_ROOTS_NOTE,
        "tasks: " ++ TASKS ++ ":llms does not reach " ++ TASKS ++ ":pages, which then is no root of the check set",
    }), try h.refused(s.data, s.set));
    s = try examplesAndPagesOutOfLlms(&h);
    try t.expectEqualStrings(try failed(&h, &.{
        "tasks: " ++ TASKS ++ ":llms does not reach " ++ TASKS ++ ":examples, " ++ TASKS ++ ":pages, which then is no root of the check set",
    }), try h.refused(s.data, s.set));
    // A task directory :examples no longer reaches.
    s = try taskOutOfExamples(&h);
    try t.expectEqualStrings(try failed(&h, &.{
        "tasks: " ++ TASKS ++ ":examples does not reach " ++ TASKS ++ ":1-read-csv-file",
    }), try h.refused(s.data, s.set));
}

test "the checks and roots it wants are tasks_cases.bzl's, read from the data file: a check or root added there and missing from the graph is named" {
    var h = try Harness.init();
    defer h.deinit();
    // A root that tasks_cases.bzl lists before the others, which the real package does not have.
    const roots = try h.edit(DATA, "tasks_real_root\texamples_py311\n", "tasks_real_root\tdocs_publish\ntasks_real_root\texamples_py311\n");
    try t.expectEqualStrings(try failed(&h, &.{
        "tasks: the roots of " ++ TASKS ++ " are " ++ REAL_ROOTS ++ ", wanted [" ++ Q ++ TASKS ++ ":docs_publish" ++ Q ++ ", " ++ REAL_ROOTS_HEAD ++ ", " ++ REAL_ROOTS_TAIL ++ "]" ++ REAL_ROOTS_NOTE,
    }), try h.refused(roots, .{}));
    // A check of the second fixture tree that it does not have.
    const checks = try h.edit(DATA, "task_tree_after_check\texamples\n", "task_tree_after_check\texamples\ntask_tree_after_check\tz\n");
    try t.expectEqualStrings(try failed(&h, &.{
        "tasks: the checks of " ++ AFTER ++ " are [" ++ Q ++ AFTER ++ ":1-a" ++ Q ++ ", " ++ Q ++ AFTER ++ ":2-b" ++ Q ++ ", " ++ Q ++ AFTER ++ ":2-b__probe_x" ++ Q ++ ", " ++ Q ++ AFTER ++ ":3-c" ++ Q ++ ", " ++ Q ++ AFTER ++ ":examples" ++ Q ++ "], wanted [" ++ Q ++ AFTER ++ ":1-a" ++ Q ++ ", " ++ Q ++ AFTER ++ ":2-b" ++ Q ++ ", " ++ Q ++ AFTER ++ ":2-b__probe_x" ++ Q ++ ", " ++ Q ++ AFTER ++ ":3-c" ++ Q ++ ", " ++ Q ++ AFTER ++ ":examples" ++ Q ++ ", " ++ Q ++ AFTER ++ ":z" ++ Q ++ "]",
        "tasks: " ++ AFTER ++ ":examples does not reach " ++ AFTER ++ ":z",
    }), try h.refused(checks, .{}));
}

test "a package with no check has no root and no target of a task directory" {
    var h = try Harness.init();
    defer h.deinit();
    const s = try noCheckInTasksPackage(&h);
    try t.expectEqualStrings(try failed(&h, &.{
        "tasks: the roots of " ++ TASKS ++ " are [], wanted " ++ REAL_ROOTS ++ REAL_ROOTS_NOTE,
        "tasks: " ++ TASKS ++ " has no target of a task directory",
    }), try h.refused(s.data, s.set));
}

test "a target whose label has no name is a root of its own and no task directory" {
    var h = try Harness.init();
    defer h.deinit();
    const s = try labelWithoutColon(&h);
    try t.expectEqualStrings(try failed(&h, &.{
        "tasks: the roots of " ++ TASKS ++ " are [" ++ Q ++ TASKS ++ Q ++ ", " ++ REAL_ROOTS_HEAD ++ ", " ++ REAL_ROOTS_TAIL ++ "], wanted " ++ REAL_ROOTS ++ REAL_ROOTS_NOTE,
    }), try h.refused(s.data, s.set));
}

test "the failures of the macOS list's cases come after the others and before those of the task trees" {
    var h = try Harness.init();
    defer h.deinit();
    try h.tmp.dir.writeFile(.{ .sub_path = "release/darwin_src/komira/src/gone:gone", .data = "" });
    const inputs = (Set{ .excluded_1 = "[]" }).inputs();
    var c = try h.ctx(DATA, &inputs);
    const darwin = try darwin_src.realCases(&c);
    try t.expectEqual(@as(usize, 1), darwin.len);
    const s = try noCheckInTasksPackage(&h);
    var set = s.set;
    set.excluded_1 = "[]";
    try t.expectEqualStrings(try failed(&h, &.{
        "real: the EXCLUDED row 'tests//functional/surface_capability_matrix/src/tests/e2e/pandas_e2e:test_mac' names no target",
        darwin[0],
        "tasks: the roots of " ++ TASKS ++ " are [], wanted " ++ REAL_ROOTS ++ REAL_ROOTS_NOTE,
        "tasks: " ++ TASKS ++ " has no target of a task directory",
    }), try h.refused(DATA, set));
}

test "a list of macOS libraries that no longer matches the tree is named with the guard's text" {
    var h = try Harness.init();
    defer h.deinit();
    try h.tmp.dir.deleteFile(DARWIN_FILE);
    const inputs = (Set{}).inputs();
    var c = try h.ctx(DATA, &inputs);
    const darwin = try darwin_src.realCases(&c);
    try t.expect(darwin.len > 0);
    try t.expectEqualStrings(try failed(&h, darwin), try h.refused(DATA, .{}));
}

test "the queries are the fixture's, the task trees', the real package's, one per EXCLUDED row, the list's and the platform's" {
    var h = try Harness.init();
    defer h.deinit();
    var c = try h.ctx(DATA, &.{});
    const qs = try cases.twin.queries(&c);
    const scope_attrs = "^(buck\\.type|buck\\.deps|labels|target_compatible_with)$";
    const want = [_][4][]const u8{
        .{ "fixture_scope", "komira", scope_attrs, "((" ++ FIXTURE ++ ":leaf_src) + (" ++ FIXTURE ++ ":lonely_src) + (" ++ FIXTURE ++ ":leaf) + (" ++ FIXTURE ++ ":mid) + (" ++ FIXTURE ++ ":top) + (" ++ FIXTURE ++ ":lonely)) - " ++ FIXTURE ++ "/agg:" },
        .{ "fixture_graph", "komira", "^(buck\\.type|buck\\.deps)$", "deps(" ++ AGG_COMPLETE ++ " + " ++ AGG_MISSING ++ ")" },
        .{ "tasks_before", "komira", scope_attrs, "((" ++ BEFORE ++ ":)) - komira//ci:" },
        .{ "tasks_after", "komira", scope_attrs, "((" ++ AFTER ++ ":)) - komira//ci:" },
        .{ "tasks_scope", "komira", scope_attrs, "((" ++ TASKS ++ ":)) - komira//ci: - (komira//third_party/python/...) - (attrregexfilter(name, '_macos_arm64$', komira//python/docs/tasks:))" },
        .{ "tasks_graph", "komira", scope_attrs, TASKS ++ ":" },
        .{ "excluded_0", "komira", "", "komira//third_party/python/..." },
        .{ "excluded_1", "tests", "", "tests//functional/surface_capability_matrix/src/tests/e2e/pandas_e2e:test_mac" },
        .{ "excluded_2", "komira", "", "attrregexfilter(name, '_macos_arm64$', komira//python/docs/tasks:)" },
        .{ "libraries", "komira", "", "kind(\"mojo_library|mojo_shared_lib\", komira//src/...)" },
        .{ "platform", "komira", "^(buck\\.type|actual|constraint_values)$", "deps(komira//tools/build/platforms:host, 1)" },
    };
    try t.expectEqual(want.len, qs.len);
    for (want, qs) |w, got| {
        try t.expectEqualStrings(w[0], got.name);
        try t.expectEqualStrings(w[1], got.cell);
        try t.expectEqualStrings(w[2], got.attrs);
        try t.expectEqualStrings(w[3], got.expr);
    }
}

test "an input that is not what the twin reads is refused with its reason" {
    var h = try Harness.init();
    defer h.deinit();
    try t.expectEqualStrings("the data holds 0 `platform` rows, not one", try h.bad(try h.edit(DATA, "platform\tkomira//tools/build/platforms:host\n", ""), .{}));
    try t.expectEqualStrings("the data holds 0 `ci_regenerate` rows, not one", try h.bad(try h.edit(DATA, CI_REGENERATE_ROW, ""), .{}));
    try t.expectEqualStrings("no --query tasks_graph=<file> was given", try missingQuery(&h, "tasks_graph"));
    try t.expectEqualStrings("the query fixture_graph is not JSON", try h.bad(DATA, .{ .fixture_graph = "{" }));
    try t.expectEqualStrings("the query holds no " ++ AGG_COMPLETE, try h.bad(DATA, .{ .fixture_graph = "{}" }));
    try t.expectEqualStrings("the query holds no " ++ TASKS ++ ":llms", try h.bad(DATA, .{ .tasks_graph = "{}" }));
    try t.expectEqualStrings("the query excluded_0 is not a JSON list of labels", try h.bad(DATA, .{ .excluded_0 = "{}" }));
}

/// The reason the twin gives when the query `name` is not among the inputs.
fn missingQuery(h: *Harness, name: []const u8) ![]const u8 {
    const all = (Set{}).inputs();
    var kept: std.ArrayList(Input) = .empty;
    for (all) |i| if (!std.mem.eql(u8, i.name, name)) try kept.append(h.arena.allocator(), i);
    var c = try h.ctx(DATA, kept.items);
    _ = cases.twin.answer(&c) catch |e| switch (e) {
        error.BadInput => return c.why,
        else => return e,
    };
    return error.TestExpectedBadInput;
}

test "the queries are refused when a row they read is missing or names no cell" {
    var h = try Harness.init();
    defer h.deinit();
    const Row = struct { []const u8, []const u8 };
    const cases_of = [_]Row{
        .{ "aggregate\tkomira//ci:pr\n", "the data holds 0 `aggregate` rows, not one" },
        .{ "scope\tkomira//src/...\n", "the data holds 0 `scope` rows, not one" },
        .{ "platform\tkomira//tools/build/platforms:host\n", "the data holds 0 `platform` rows, not one" },
    };
    for (cases_of) |row| {
        var c = try h.ctx(try h.edit(DATA, row[0], ""), &.{});
        try t.expectError(error.BadInput, cases.twin.queries(&c));
        try t.expectEqualStrings(row[1], c.why);
    }
    var no_cell = try h.ctx(try h.edit(DATA, "platform\tkomira//tools/build/platforms:host\n", "platform\thost\n"), &.{});
    try t.expectError(error.BadInput, cases.twin.queries(&no_cell));
    try t.expectEqualStrings("the platform `host` names no cell", no_cell.why);
    var pattern = try h.ctx(try h.edit(DATA, "ci_excluded\tkomira//third_party/python/...\n", "ci_excluded\ta:b\n"), &.{});
    try t.expectError(error.BadInput, cases.twin.queries(&pattern));
    try t.expectEqualStrings("the excluded pattern `a:b` names no cell", pattern.why);
}

fn answerUnderFailures(failing_allocator: std.mem.Allocator, dir: std.fs.Dir, scenario: Scenario) !void {
    var owning = Owning.init(failing_allocator);
    defer owning.deinit();
    const a = owning.allocator();
    const rows = (try twinkit.Data.parse(a, scenario.data)) orelse return error.TestBadData;
    const inputs = scenario.set.inputs();
    var c: twinkit.Ctx = .{ .a = a, .dir = dir, .data = rows, .inputs = &inputs };
    _ = cases.twin.answer(&c) catch |e| switch (e) {
        error.BadInput => return,
        else => return e,
    };
    _ = try cases.twin.queries(&c);
}

// The inputs of the allocation sweeps: small, so that the sweep (which runs the answer once for each
// allocation it makes) stays short. Each makes every case of its group fail.
const SWEEP_SCOPE = "{\"" ++ TASKS ++ ":1-x\": {\"buck.type\": \"_wheel_install_test\", \"buck.deps\": [], \"labels\": []}, \"" ++ TASKS ++ ":examples\": {\"buck.type\": \"_ci_aggregate_rule\", \"buck.deps\": []}, \"" ++ TASKS ++ ":llms\": {\"buck.type\": \"_site_text\", \"buck.deps\": []}}";
const SWEEP_NO_NAME = "{\"" ++ TASKS ++ "\": {\"buck.type\": \"k\", \"buck.deps\": []}}";
const SWEEP_BEFORE = "{\"" ++ BEFORE ++ ":1-a\": {\"buck.type\": \"_wheel_install_test\", \"buck.deps\": []}, \"" ++ BEFORE ++ ":examples\": {\"buck.type\": \"_ci_aggregate_rule\", \"buck.deps\": []}}";
const SWEEP_AFTER = "{\"" ++ AFTER ++ ":1-a\": {\"buck.type\": \"_wheel_install_test\", \"buck.deps\": []}, \"" ++ AFTER ++ ":3-c\": {\"buck.type\": \"_wheel_install_test\", \"buck.deps\": []}, \"" ++ AFTER ++ ":examples\": {\"buck.type\": \"_ci_aggregate_rule\", \"buck.deps\": [\"" ++ AFTER ++ ":1-a\"]}}";

const SWEEP_FIXTURE_SCOPE = "{\"" ++ FIXTURE ++ ":leaf\": {\"buck.type\": \"_ci_aggregate_rule\", \"buck.deps\": []}, \"" ++ FIXTURE ++ ":top\": {\"buck.type\": \"_ci_aggregate_rule\", \"buck.deps\": [\"" ++ FIXTURE ++ ":leaf\"]}}";
const SWEEP_FIXTURE_GRAPH = "{\"" ++ AGG_COMPLETE ++ "\": {\"buck.type\": \"_ci_aggregate_rule\", \"buck.deps\": []}, \"" ++ AGG_MISSING ++ "\": {\"buck.type\": \"_ci_aggregate_rule\", \"buck.deps\": []}}";

fn sweeps(h: *Harness) ![]const Scenario {
    const everything: Set = .{
        .excluded_1 = "[]",
        .fixture_scope = SWEEP_FIXTURE_SCOPE,
        .fixture_graph = SWEEP_FIXTURE_GRAPH,
        .tasks_before = SWEEP_BEFORE,
        .tasks_after = SWEEP_AFTER,
        .tasks_scope = SWEEP_SCOPE,
        .tasks_graph = SWEEP_SCOPE,
    };
    var no_name = everything;
    no_name.tasks_scope = SWEEP_NO_NAME;
    var no_check = everything;
    no_check.tasks_scope = "{}";
    var regenerates: [2]Scenario = undefined;
    for ([_][]const u8{ PLAIN_COMMAND, BARE_COMMAND }, &regenerates) |command, *r| {
        r.* = try regenerateIs(h, command);
        r.set = everything;
    }
    return h.arena.allocator().dupe(Scenario, &.{
        .{ .set = everything },
        .{ .set = no_name },
        .{ .set = no_check },
        regenerates[0],
        regenerates[1],
    });
}

test "an allocation that fails at any point ends the answer with OutOfMemory, never a verdict" {
    var h = try Harness.init();
    defer h.deinit();
    for (try sweeps(&h)) |s| try t.checkAllAllocationFailures(t.allocator, answerUnderFailures, .{ h.tmp.dir, s });
}

fn queriesUnderFailures(failing_allocator: std.mem.Allocator, data: []const u8) !void {
    var owning = Owning.init(failing_allocator);
    defer owning.deinit();
    const a = owning.allocator();
    const rows = (try twinkit.Data.parse(a, data)) orelse return error.TestBadData;
    var c: twinkit.Ctx = .{ .a = a, .dir = std.fs.cwd(), .data = rows };
    _ = cases.twin.queries(&c) catch |e| switch (e) {
        error.BadInput => return,
        else => return e,
    };
}

test "an allocation that fails while the queries are made ends them with OutOfMemory" {
    try t.checkAllAllocationFailures(t.allocator, queriesUnderFailures, .{DATA});
}

fn runOf(a: std.mem.Allocator, dir: std.fs.Dir, args: []const []const u8, out: []u8, err: []u8) !struct { u8, []const u8, []const u8 } {
    var ow = std.Io.Writer.fixed(out);
    var ew = std.Io.Writer.fixed(err);
    const code = try twinkit.run(a, dir, cases.twin, args, &ow, &ew);
    return .{ code, ow.buffered(), ew.buffered() };
}

test "the command prints the queries, and answers with the script's line or exits 3 with its failures" {
    var h = try Harness.init();
    defer h.deinit();
    const a = h.arena.allocator();
    try h.tmp.dir.writeFile(.{ .sub_path = "data.tsv", .data = DATA });
    var args: std.ArrayList([]const u8) = .empty;
    try args.appendSlice(a, &.{ "answer", "--data", "data.tsv" });
    const inputs = (Set{ .excluded_1 = "[]" }).inputs();
    for (inputs) |i| {
        const file = try std.fmt.allocPrint(a, "{s}.json", .{i.name});
        try h.tmp.dir.writeFile(.{ .sub_path = file, .data = i.text });
        try args.appendSlice(a, &.{ "--query", try std.fmt.allocPrint(a, "{s}={s}", .{ i.name, file }) });
    }
    var out: [1 << 14]u8 = undefined;
    var err: [1 << 14]u8 = undefined;

    var r = try runOf(a, h.tmp.dir, &.{ "queries", "--data", "data.tsv" }, &out, &err);
    try t.expectEqual(@as(u8, 0), r[0]);
    try t.expect(std.mem.startsWith(u8, r[1], "fixture_scope\tkomira\t^(buck\\.type|buck\\.deps|labels|target_compatible_with)$\t((komira//tools/build/ci/fixture:leaf_src) + "));
    try t.expect(std.mem.endsWith(u8, r[1], "\tdeps(komira//tools/build/platforms:host, 1)\n"));

    r = try runOf(a, h.tmp.dir, args.items, &out, &err);
    try t.expectEqual(@as(u8, 3), r[0]);
    try t.expectEqualStrings("", r[1]);
    try t.expect(std.mem.startsWith(u8, r[2], "1 case(s) failed:\n  real: the EXCLUDED row 'tests//functional/"));

    try h.tmp.dir.writeFile(.{ .sub_path = "excluded_1.json", .data = EXCLUDED_1 });
    r = try runOf(a, h.tmp.dir, args.items, &out, &err);
    try t.expectEqual(@as(u8, 0), r[0]);
    try t.expectEqualStrings("cases: table and real cases all passed\n", r[1]);
    try t.expectEqualStrings("", r[2]);
}
