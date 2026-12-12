//! The scenarios of the runtime choice lint (runtime_choice_lint.zig), run by
//! `zig test runtime_choice_lint_test.zig` (BUCK: :runtime_choice_lint_test,
//! which the tool is built behind). Each test is one scenario over a small
//! tree: a library naming a runtime type, a file the lint does not read, a
//! name that is not a site, or a defect of the known-uses file, with the exact
//! lines the check prints.

const std = @import("std");
const rc = @import("runtime_choice_lint.zig");
const testing = std.testing;

const known_name = "tools/build/lint/runtime_choice_known.tsv";

/// The packages not read in every scenario, as the root BUCK passes them.
const not_read = [_][]const u8{ "async_rt", "engine_runtime" };

/// Files every tree holds, so the packages not read exist.
const base = [_]rc.File{
    .{ .path = "src/async_rt/runtime/blocking_runtime.mojo", .contents = "struct BlockingRuntime[S: AnyType]:\n    pass\n" },
    .{ .path = "src/engine_runtime/build.mojo", .contents = "comptime R = PerCoreAsyncRuntime[NoopSink]\n" },
};

fn findings(arena: *std.heap.ArenaAllocator, files: []const rc.File, known: []const u8) ![]const []const u8 {
    const a = arena.allocator();
    var all = std.ArrayList(rc.File).empty;
    try all.appendSlice(a, &base);
    try all.appendSlice(a, files);
    return rc.check(a, .{
        .files = all.items,
        .not_read = &not_read,
        .known = known,
        .known_name = known_name,
        .site_prefix = "komira//",
    });
}

fn expectFindings(files: []const rc.File, known: []const u8, want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const got = try findings(&arena, files, known);
    if (got.len != want.len) {
        std.debug.print("want {d} findings, got {d}:\n", .{ want.len, got.len });
        for (got) |g| std.debug.print("  {s}\n", .{g});
        return error.TestUnexpectedResult;
    }
    for (want, got) |w, g| try testing.expectEqualStrings(w, g);
}

const why = " -- a library never picks or starts a runtime: take it from the caller ([RT: Runtime] and the reactor it passes in)";

fn siteLine(comptime path: []const u8, comptime line: []const u8, comptime name: []const u8, comptime text: []const u8) []const u8 {
    return "komira//" ++ path ++ ":" ++ line ++ ": " ++ name ++ ": " ++ text ++ why;
}

test "a library that names PerCoreAsyncRuntime fails the lint" {
    try expectFindings(&.{
        .{ .path = "src/store_a/fs.mojo", .contents = "from async_rt.runtime.runtime import PerCoreAsyncRuntime\n" },
    }, "", &.{
        siteLine("src/store_a/fs.mojo", "1", "PerCoreAsyncRuntime", "from async_rt.runtime.runtime import PerCoreAsyncRuntime"),
    });
}

test "a library that starts a private BlockingRuntime fails the lint" {
    try expectFindings(&.{
        .{ .path = "src/store_a/client.mojo", .contents =
        \\def fetch() raises:
        \\    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
        \\    _ = rt^
        },
    }, "", &.{
        siteLine("src/store_a/client.mojo", "2", "BlockingRuntime", "var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))"),
    });
}

test "a library that names GcpCloudRunRuntime fails the lint" {
    try expectFindings(&.{
        .{ .path = "src/store_a/serve.mojo", .contents = "comptime RT = GcpCloudRunRuntime[NoopSink]\n" },
    }, "", &.{
        siteLine("src/store_a/serve.mojo", "1", "GcpCloudRunRuntime", "comptime RT = GcpCloudRunRuntime[NoopSink]"),
    });
}

test "a library that names AwsLambdaRuntime fails the lint" {
    try expectFindings(&.{
        .{ .path = "src/store_a/lambda.mojo", .contents = "def serve(mut rt: AwsLambdaRuntime):\n    pass\n" },
    }, "", &.{
        siteLine("src/store_a/lambda.mojo", "1", "AwsLambdaRuntime", "def serve(mut rt: AwsLambdaRuntime):"),
    });
}

test "a library that names WorkStealingRuntime fails the lint" {
    try expectFindings(&.{
        .{ .path = "src/store_a/run.mojo", .contents = "\n\n    var rt = WorkStealingRuntime(workers=4)\n" },
    }, "", &.{
        siteLine("src/store_a/run.mojo", "3", "WorkStealingRuntime", "var rt = WorkStealingRuntime(workers=4)"),
    });
}

test "every occurrence is a site: two names on one line, and a private module" {
    try expectFindings(&.{
        .{ .path = "src/store_a/_impl/m.mojo", .contents = "def f[A: PerCoreAsyncRuntime, B: BlockingRuntime]():\n    pass\n" },
    }, "", &.{
        siteLine("src/store_a/_impl/m.mojo", "1", "BlockingRuntime", "def f[A: PerCoreAsyncRuntime, B: BlockingRuntime]():"),
        siteLine("src/store_a/_impl/m.mojo", "1", "PerCoreAsyncRuntime", "def f[A: PerCoreAsyncRuntime, B: BlockingRuntime]():"),
    });
}

test "test_known_use_row_for_a_clean_package_fails" {
    // store_b once named BlockingRuntime; its fix left the row behind.
    try expectFindings(&.{
        .{ .path = "src/store_a/client.mojo", .contents = "var rt = BlockingRuntime[NoopSink].new(s)\n" },
        .{ .path = "src/store_b/client.mojo", .contents = "def fetch[RT: Runtime](mut reactor: Reactor[RT.Sink]):\n    pass\n" },
    }, "# package\treason\nstore_a\tstarts a private BlockingRuntime\nstore_b\tstarts a private BlockingRuntime\n", &.{
        known_name ++ ":3: store_b names no runtime type in a library file any more; delete the row",
    });
}

test "a known-uses row holds every site of its package" {
    try expectFindings(&.{
        .{ .path = "src/store_a/client.mojo", .contents = "var rt = BlockingRuntime[NoopSink].new(s)\n" },
        .{ .path = "src/store_a/deep/fs.mojo", .contents = "comptime R = PerCoreAsyncRuntime[NoopSink]\n" },
    }, "store_a\tstarts a private BlockingRuntime\n", &.{});
}

test "a row for one package does not hold another's sites" {
    try expectFindings(&.{
        .{ .path = "src/store_a/client.mojo", .contents = "var rt = BlockingRuntime[NoopSink].new(s)\n" },
        .{ .path = "src/store_c/client.mojo", .contents = "var rt = BlockingRuntime[NoopSink].new(s)\n" },
    }, "store_a\tstarts a private BlockingRuntime\n", &.{
        siteLine("src/store_c/client.mojo", "1", "BlockingRuntime", "var rt = BlockingRuntime[NoopSink].new(s)"),
    });
}

test "comments, docstrings, string literals and longer words are not sites" {
    try expectFindings(&.{
        .{ .path = "src/store_a/m.mojo", .contents =
        \\# The caller passes a PerCoreAsyncRuntime reactor.
        \\def f():
        \\    """Runs on a BlockingRuntime
        \\    or a WorkStealingRuntime."""
        \\    print("runtime=GcpCloudRunRuntime")
        \\    var c = BlockingRuntimeConfig()
        \\    var d = MyAwsLambdaRuntime()
        \\    var e = LambdaRuntime.new()
        \\    var g = rt_BlockingRuntime
        },
    }, "", &.{});
}

test "tests, test-only packages, packages not read and programs are not read" {
    try expectFindings(&.{
        .{ .path = "src/store_a/tests/test_fs.mojo", .contents = "var rt = BlockingRuntime[NoopSink].new(s)\n" },
        .{ .path = "src/store_a/tests/helpers/fake.mojo", .contents = "var rt = BlockingRuntime[NoopSink].new(s)\n" },
        .{ .path = "src/store_a/test_inline.mojo", .contents = "var rt = BlockingRuntime[NoopSink].new(s)\n" },
        .{ .path = "src/tests/e2e/komira_e2e/run.mojo", .contents = "var rt = BlockingRuntime[NoopSink].new(s)\n" },
        .{ .path = "src/async_rt/runtime/runtime.mojo", .contents = "struct PerCoreAsyncRuntime:\n    pass\n" },
        .{ .path = "src/store_a/bins/run.mojo", .contents = "from store_a import serve\n\ndef main() raises:\n    var rt = BlockingRuntime[NoopSink].new(s)\n" },
        .{ .path = "src/store_a/bins/other.mojo", .contents = "fn  main [T: AnyType]():\n    var rt = GcpCloudRunRuntime[NoopSink]()\n" },
        .{ .path = "tools/build/gen/m.mojo", .contents = "var rt = BlockingRuntime[NoopSink].new(s)\n" },
        .{ .path = "src/top.mojo", .contents = "var rt = BlockingRuntime[NoopSink].new(s)\n" },
    }, "", &.{});
}

test "a main nested in a struct or named in a docstring does not make a program" {
    try expectFindings(&.{
        .{ .path = "src/store_a/m.mojo", .contents =
        \\struct S:
        \\    def main(self):
        \\        var rt = BlockingRuntime[NoopSink].new(s)
        \\"""
        \\def main():
        \\"""
        \\def mainly():
        \\    pass
        },
    }, "", &.{
        siteLine("src/store_a/m.mojo", "3", "BlockingRuntime", "var rt = BlockingRuntime[NoopSink].new(s)"),
    });
}

test "known-uses defects: fields, reason, unknown package, package not read, repeat, order" {
    try expectFindings(&.{
        .{ .path = "src/store_a/client.mojo", .contents = "var rt = BlockingRuntime[NoopSink].new(s)\n" },
        .{ .path = "src/store_c/client.mojo", .contents = "var rt = BlockingRuntime[NoopSink].new(s)\n" },
    }, "store_a\n" ++
        "store_a\treason\textra\n" ++
        "async_rt\tdefines the runtimes\n" ++
        "store_a\t \n" ++
        "store_a\tstarts a private BlockingRuntime\n" ++
        "store_a\tagain\n" ++
        "gone\tleft behind\n" ++
        "store_c\tstarts a private BlockingRuntime\n", &.{
        known_name ++ ":1: a row has 2 tab-separated fields (package, reason), not 1",
        known_name ++ ":2: a row has 2 tab-separated fields (package, reason), not 3",
        known_name ++ ":3: async_rt is a package the lint does not read; delete the row",
        known_name ++ ":4: empty reason: say which runtime the package names and why",
        known_name ++ ":6: a second row for store_a",
        known_name ++ ":7: gone is not a package of the tree (no .mojo file under src/gone/); delete the row",
        known_name ++ ":7: gone sorts before store_a (row 6): one package per row, in byte order",
    });
}

test "a package not read with no file under src/ is a finding" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const got = try rc.check(arena.allocator(), .{
        .files = &.{.{ .path = "src/async_rt/m.mojo", .contents = "" }},
        .not_read = &.{ "async_rt", "sdk_exec" },
        .known = "",
        .known_name = known_name,
        .site_prefix = "",
    });
    try testing.expectEqual(@as(usize, 1), got.len);
    try testing.expectEqualStrings("runtime_choice_lint: sdk_exec is a package not read, but no .mojo file of the tree is under src/sdk_exec/; drop it", got[0]);
}

test "the result: success names the count, failure escapes and lists the findings, an empty tree says so" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings(
        "{\"version\": 1, \"data\": {\"status\": \"success\", \"message\": \"runtime_choice_lint: 3 checked\"}}\n",
        try rc.resultJson(a, &.{}, 3),
    );
    const lines = try rc.report(a, &.{"/stage/src/a/m.mojo:1: BlockingRuntime: x = \"q\"\t\\"}, "/stage/", "komira//", 1);
    try testing.expectEqualStrings(
        "{\"version\": 1, \"data\": {\"status\": \"failure\", \"message\": \"runtime_choice_lint: 1 finding line(s)\\nkomira//src/a/m.mojo:1: BlockingRuntime: x = \\\"q\\\"\\t\\\\\\n\"}}\n",
        try rc.resultJson(a, lines, 1),
    );
    const empty = try rc.report(a, &.{}, "/stage/", "komira//", 0);
    try testing.expectEqual(@as(usize, 1), empty.len);
    try testing.expectEqualStrings("runtime_choice_lint: checked nothing (no .mojo file in the tree)", empty[0]);
}
