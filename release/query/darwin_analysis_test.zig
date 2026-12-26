//! The cases of darwin_analysis (darwin_analysis.zig). The fixture testdata/graph.json is the output of
//!
//!   buildrules uquery 'komira//...' --json --output-attribute '^buck\.deps$'
//!
//! over a graph store made from `buck2 uquery --output-all-attributes --json //...`, cut to the
//! labels of the sets release/darwin_analysis.bxl configures and, for each one that reaches
//! komira//tools/build/mojo:so_exports over `buck.deps`, the targets on a shortest path to it (a
//! target's own `buck.deps` are kept whole, so some name targets the cut leaves out), one target per
//! line. testdata/libraries.json is the cut of the library query that darwin_src_test.zig describes,
//! and the committed tree it is read against is made in a scratch directory from the file names
//! darwin_src_test.zig lists. The expected lines are the ones `check` prints, with the unconfigured
//! label.
const std = @import("std");
const t = std.testing;
const tk = @import("twinkit");
const darwin_src = @import("darwin_src");
const da = @import("darwin_analysis.zig");
const Owning = @import("testkit").Owning;

const GRAPH = @embedFile("testdata/graph.json");
const LIBRARIES = @embedFile("testdata/libraries.json");

const REGENERATE = "out=$(./buck2 bxl komira//release/darwin_src.bxl:generate) && [ -d \"$out\" ] && [ \"$out\" != / ] && git rm -rqf --ignore-unmatch release/darwin_src && git clean -fdq -- release/darwin_src && cp -rL --no-preserve=mode \"$out\"/. release/ && git add release/darwin_src";
const TABLE_ROWS = "scope\tkomira//src/...\nkinds\tmojo_library|gated|shared|system|native|cxx_library\npath\trelease/darwin_src\nregenerate\t" ++ REGENERATE ++ "\n" ++
    "excluded\tkomira//src/so:libkomira_x86_64_v2\tkomira-limit:isa-variants-linux-x86-64: a per-CPU-level link of libkomira, x86-64 machine code no other platform builds\n" ++
    "excluded\tkomira//src/so:libkomira_x86_64_v3\tkomira-limit:isa-variants-linux-x86-64: a per-CPU-level link of libkomira, x86-64 machine code no other platform builds\n" ++
    "excluded\tkomira//src/tests/conformance/komira_http_conformance:komira_http_conformance\tkomira-limit:h2spec-linux-x86-64: runs h2spec, whose release has amd64 builds only\n";

const HARNESS = [_][]const u8{
    "komira//tools/build/examples/python_binding:hello",
    "komira//tools/build/examples/python_binding:refuses_missing_lib",
    "komira//tools/build/examples/python_binding:refuses_wrong_add",
    "komira//tools/build/examples/python_binding:refuses_wrong_sum",
    "komira//python/docs/sql_tasks:examples_macos_arm64",
    "komira//python/docs/tasks:examples_macos_arm64",
    "komira//python/docs/tasks:examples_py311_macos_arm64",
    "komira//python/docs/tasks:examples_py312_macos_arm64",
    "komira//python/docs/tasks:examples_py314_macos_arm64",
};
const NPM = [_][]const u8{
    "komira//node:package_macos_arm64",
    "komira//node:install_test_macos_arm64",
    "komira//node/docs/tasks:install_from_npmjs_macos_arm64",
    "komira//node/docs/tasks:install_from_registry_macos_arm64",
};
const NPM_SET = "komira//release:npm_packages_macos_arm64";

fn rows(comptime key: []const u8, comptime labels: []const []const u8) []const u8 {
    comptime var s: []const u8 = "";
    inline for (labels) |l| s = s ++ key ++ "\t" ++ l ++ "\n";
    return s;
}

const DATA = TABLE_ROWS ++ rows("harness", &HARNESS) ++ rows("npm", &NPM) ++ "npm_set\t" ++ NPM_SET ++ "\n";

/// The file names the library list holds for the cut library query.
const COMMITTED = [_][]const u8{
    "release/darwin_src/komira/src/agg:agg",
    "release/darwin_src/komira/src/async_rt:komira_async_native",
    "release/darwin_src/komira/src/async_rt:komira_async_posix",
    "release/darwin_src/komira/src/atomic_alias:lib",
    "release/darwin_src/komira/src/awslc:awslc_native",
    "release/darwin_src/komira/src/awslc:awslc_native_archive",
    "release/darwin_src/komira/src/compression:syslib_bzip2",
    "release/darwin_src/komira/src/so:libkomira",
    "release/darwin_src/komira/src/udf_python:komira_udf_python",
};

fn lines(comptime labels: []const []const u8) []const u8 {
    comptime var s: []const u8 = "";
    inline for (labels) |l| s = s ++ "darwin_analysis: " ++ l ++ " configured and analysed\n";
    return s;
}

const ACCEPTED = "darwin_analysis: komira//release:mopm_darwin_libs configured and analysed\n" ++
    "darwin_analysis: komira//release:darwin_src_libs is current, configured and analysed\n" ++
    "darwin_analysis: komira//release:mopm_release_artifacts configured and analysed\n" ++
    lines(&HARNESS) ++ lines(&NPM) ++ lines(&.{NPM_SET});

const World = struct {
    arena: std.heap.ArenaAllocator,
    tmp: std.testing.TmpDir,

    fn init() World {
        return .{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{ .iterate = true }) };
    }
    fn deinit(w: *World) void {
        w.tmp.cleanup();
        w.arena.deinit();
    }
    fn write(w: *World, path: []const u8) !void {
        if (std.fs.path.dirname(path)) |d| try w.tmp.dir.makePath(d);
        try w.tmp.dir.writeFile(.{ .sub_path = path, .data = "" });
    }
    fn tree(w: *World, skip: ?usize) !void {
        for (COMMITTED, 0..) |p, i| if (skip != i) try w.write(p);
    }
    fn ctx(w: *World, data: []const u8, libraries: []const u8, graph: []const u8) !tk.Ctx {
        const a = w.arena.allocator();
        const inputs = try a.alloc(tk.Input, 2);
        inputs[0] = .{ .name = darwin_src.LIBRARIES, .text = libraries };
        inputs[1] = .{ .name = da.GRAPH, .text = graph };
        return .{ .a = a, .dir = w.tmp.dir, .data = (try tk.Data.parse(a, data)).?, .inputs = inputs };
    }
    fn accepted(w: *World, data: []const u8, libraries: []const u8, graph: []const u8) ![]const u8 {
        var c = try w.ctx(data, libraries, graph);
        return switch (try da.twin.answer(&c)) {
            .accepted => |s| s,
            .refused => error.TestExpectedAccepted,
        };
    }
    fn refused(w: *World, data: []const u8, libraries: []const u8, graph: []const u8) ![]const u8 {
        var c = try w.ctx(data, libraries, graph);
        return switch (try da.twin.answer(&c)) {
            .refused => |s| s,
            .accepted => error.TestExpectedRefusal,
        };
    }
    /// `text` with every `from` replaced by `to`.
    fn swap(w: *World, text: []const u8, from: []const u8, to: []const u8) ![]const u8 {
        return std.mem.replaceOwned(u8, w.arena.allocator(), text, from, to);
    }
    /// The graph with the target `label` renamed, so the graph holds no target of that label.
    fn without(w: *World, label: []const u8) ![]const u8 {
        const a = w.arena.allocator();
        const key = try std.fmt.allocPrint(a, "\"{s}\": ", .{label});
        const renamed = try std.fmt.allocPrint(a, "\"{s}_renamed\": ", .{label});
        return w.swap(GRAPH, key, renamed);
    }
};

test "every set label is a target and the tool check is reached: one line per label, in the order check prints them" {
    var w = World.init();
    defer w.deinit();
    try w.tree(null);
    try t.expectEqualStrings(ACCEPTED, try w.accepted(DATA, LIBRARIES, GRAPH));
}

test "the queries are the library list and the cell's graph with each target's buck.deps" {
    var w = World.init();
    defer w.deinit();
    const a = w.arena.allocator();
    try w.tmp.dir.writeFile(.{ .sub_path = "data.tsv", .data = DATA });
    var out = std.Io.Writer.Allocating.init(a);
    var err = std.Io.Writer.Allocating.init(a);
    const code = try tk.run(a, w.tmp.dir, da.twin, &.{ "queries", "--data", "data.tsv" }, &out.writer, &err.writer);
    try t.expectEqual(@as(u8, tk.EXIT_OK), code);
    try t.expectEqualStrings("libraries\tkomira\t\tkind(\"mojo_library|gated|shared|system|native|cxx_library\", komira//src/...)\ngraph\tkomira\t^buck\\.deps$\tkomira//...\n", out.written());
}

test "a set label the graph holds no target of is refused with Buck2's unknown-target message" {
    var w = World.init();
    defer w.deinit();
    try w.tree(null);
    const cases = [_][2][]const u8{
        .{ da.DARWIN_SET, "Unknown target `mopm_darwin_libs` from package `komira//release`." },
        .{ da.DARWIN_SRC_SET, "Unknown target `darwin_src_libs` from package `komira//release`." },
        .{ da.RELEASE_SET, "Unknown target `mopm_release_artifacts` from package `komira//release`." },
        .{ HARNESS[3], "Unknown target `refuses_wrong_sum` from package `komira//tools/build/examples/python_binding`." },
        .{ NPM[2], "Unknown target `install_from_npmjs_macos_arm64` from package `komira//node/docs/tasks`." },
        .{ NPM_SET, "Unknown target `npm_packages_macos_arm64` from package `komira//release`." },
    };
    for (cases) |c| try t.expectEqualStrings(c[1], try w.refused(DATA, LIBRARIES, try w.without(c[0])));
}

test "a stale list is refused with the guard's text after the script's darwin set and before its other sets" {
    var w = World.init();
    defer w.deinit();
    try w.tree(0);
    const want = "darwin_analysis: the macOS list of the //src libraries (//release:darwin_src_libs, release/darwin_src/) is out of date: 1 library target(s) of komira//src/... have no file (first 1), add each as an empty file: release/darwin_src/komira/src/agg:agg. Write every file from the graph: " ++ REGENERATE;
    try t.expectEqualStrings(want, try w.refused(DATA, LIBRARIES, GRAPH));
    try t.expectEqualStrings(want, try w.refused(DATA, LIBRARIES, try w.without(da.DARWIN_SRC_SET)));
    try t.expectEqualStrings("Unknown target `mopm_darwin_libs` from package `komira//release`.", try w.refused(DATA, LIBRARIES, try w.without(da.DARWIN_SET)));
}

test "a closure that no longer reaches the tool the actions run is refused" {
    var w = World.init();
    defer w.deinit();
    try w.tree(null);
    const graph = try w.swap(GRAPH, da.MUST_CHECK, "komira//tools/build/mojo:so_exports_renamed");
    try t.expectEqualStrings("darwin_analysis: the exec deps of the closure do not include komira//tools/build/mojo:so_exports: the tool check did not reach the tools the actions run", try w.refused(DATA, LIBRARIES, graph));
}

// ---- the walk over buck.deps -----------------------------------------------------------------------

const SMALL_DATA = "scope\tkomira//src/...\nkinds\tmojo_library\npath\trelease/darwin_src\nregenerate\tregen\nharness\tkomira//h:t\nnpm\tkomira//n:p\nnpm_set\t" ++ NPM_SET ++ "\n";

/// The set labels and two more: the darwin set reaches `komira//a:lib`, which depends on itself and
/// on the tool; a label of another cell, a target the graph lacks and a target with no `buck.deps`
/// are on the way.
const SMALL =
    \\{
    \\ "komira//release:mopm_darwin_libs": {"buck.deps": ["other//x:y", "komira//a:lib"]},
    \\ "komira//release:darwin_src_libs": {"buck.deps": []},
    \\ "komira//release:mopm_release_artifacts": {"buck.deps": []},
    \\ "komira//h:t": {},
    \\ "komira//n:p": {"buck.deps": ["komira//release:mopm_darwin_libs"]},
    \\ "komira//release:npm_packages_macos_arm64": {"buck.deps": ["komira//gone:nothere"]},
    \\ "komira//a:lib": {"buck.deps": ["komira//a:lib", "komira//h:t", "komira//a:m1", "komira//a:m2", "komira//a:m3", "komira//a:m4", "komira//tools/build/mojo:so_exports"]}
    \\}
;

const SMALL_ACCEPTED = "darwin_analysis: komira//release:mopm_darwin_libs configured and analysed\n" ++
    "darwin_analysis: komira//release:darwin_src_libs is current, configured and analysed\n" ++
    "darwin_analysis: komira//release:mopm_release_artifacts configured and analysed\n" ++
    "darwin_analysis: komira//h:t configured and analysed\n" ++
    "darwin_analysis: komira//n:p configured and analysed\n" ++
    "darwin_analysis: komira//release:npm_packages_macos_arm64 configured and analysed\n";

test "the tool is reached through a target that depends on itself, past another cell's labels and targets the graph lacks" {
    var w = World.init();
    defer w.deinit();
    try t.expectEqualStrings(SMALL_ACCEPTED, try w.accepted(SMALL_DATA, "[]", SMALL));
}

test "a tool reached from no set label is not found, however many targets the walk visits" {
    var w = World.init();
    defer w.deinit();
    const graph = try w.swap(SMALL, ", \"komira//tools/build/mojo:so_exports\"", "");
    try t.expectEqualStrings("darwin_analysis: the exec deps of the closure do not include komira//tools/build/mojo:so_exports: the tool check did not reach the tools the actions run", try w.refused(SMALL_DATA, "[]", graph));
}

test "a buck.deps that is not a list of labels, and a label that names no package, are bad input" {
    var w = World.init();
    defer w.deinit();
    var c = try w.ctx(SMALL_DATA, "[]", try w.swap(SMALL, "\"komira//h:t\": {}", "\"komira//h:t\": {\"buck.deps\": 1}"));
    try t.expectError(error.BadInput, da.twin.answer(&c));
    try t.expectEqualStrings("the buck.deps of komira//h:t is not a list of strings", c.why);

    c = try w.ctx(try w.swap(SMALL_DATA, "komira//h:t", "nocolon"), "[]", SMALL);
    try t.expectError(error.BadInput, da.twin.answer(&c));
    try t.expectEqualStrings("the label `nocolon` is not `<package>:<name>`", c.why);

    c = try w.ctx(SMALL_DATA, "[]", "[]");
    try t.expectError(error.BadInput, da.twin.answer(&c));
    try t.expectEqualStrings("the query graph is not a JSON object of targets", c.why);
}

// ---- allocation failures ---------------------------------------------------------------------------

fn answerUnderFailures(failing: std.mem.Allocator, dir: std.fs.Dir, data: []const u8, libraries: []const u8, graph: []const u8) !void {
    var owning = Owning.init(failing);
    defer owning.deinit();
    const a = owning.allocator();
    const inputs = try a.alloc(tk.Input, 2);
    inputs[0] = .{ .name = darwin_src.LIBRARIES, .text = libraries };
    inputs[1] = .{ .name = da.GRAPH, .text = graph };
    var c: tk.Ctx = .{ .a = a, .dir = dir, .data = (try tk.Data.parse(a, data)).?, .inputs = inputs };
    _ = try da.twin.answer(&c);
    _ = try da.twin.queries(&c);
}

test "an allocation that fails at any point ends the check with OutOfMemory, never a verdict" {
    var w = World.init();
    defer w.deinit();
    try t.checkAllAllocationFailures(t.allocator, answerUnderFailures, .{ w.tmp.dir, SMALL_DATA, "[]", SMALL });
    try t.checkAllAllocationFailures(t.allocator, answerUnderFailures, .{ w.tmp.dir, SMALL_DATA, "[]", try w.without("komira//release:npm_packages_macos_arm64") });
    try t.checkAllAllocationFailures(t.allocator, answerUnderFailures, .{ w.tmp.dir, SMALL_DATA, "[]", try w.swap(SMALL, "\"komira//release:darwin_src_libs\"", "\"komira//release:darwin_src_libz\"") });
    try t.checkAllAllocationFailures(t.allocator, answerUnderFailures, .{ w.tmp.dir, SMALL_DATA, "[]", try w.swap(SMALL, ", \"komira//tools/build/mojo:so_exports\"", "") });
    try w.write("release/darwin_src/komira/src/gone:gone");
    try t.checkAllAllocationFailures(t.allocator, answerUnderFailures, .{ w.tmp.dir, SMALL_DATA, "[]", SMALL });
}
