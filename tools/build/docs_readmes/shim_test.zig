//! The plan of one call of docblocks' Mojo program: the arguments file read and refused, the build of `build` and `run`, and
//! the environment a run's program gets.

const std = @import("std");
const shim = @import("shim.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

const FILE =
    \\@compile
    \\/root/mojo_compile
    \\--compiler=/root/compiler
    \\--
    \\build
    \\-I/root/pkgs/json
    \\@runtime-lib
    \\/root/compiler/lib
    \\@run
    \\--lib-dir
    \\/root/sys/lib
    \\--env
    \\KOMIRA_X=1
    \\
;

fn parsed(a: std.mem.Allocator, text: []const u8) !shim.Args {
    return switch (try shim.args(a, text)) {
        .args => |x| x,
        .refused => |why| {
            std.debug.print("refused: {s}\n", .{why});
            return error.TestUnexpectedResult;
        },
    };
}

fn refusal(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    return switch (try shim.args(a, text)) {
        .args => error.TestUnexpectedResult,
        .refused => |why| why,
    };
}

fn expectStrings(want: []const []const u8, got: []const []const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "every action directory token is replaced, and nothing else" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("/w/buck-out/x\n--zig=/w/z\n@KOMIRA\n", try shim.substitute(a, "@KOMIRA_ACTION_DIR@/buck-out/x\n--zig=@KOMIRA_ACTION_DIR@/z\n@KOMIRA\n", "/w"));
    try t.expectEqualStrings("", try shim.substitute(a, "", "/w"));
}

test "the arguments file gives the build, the runtime's library directory and the run's arguments" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try parsed(a, FILE);
    try expectStrings(&.{ "/root/mojo_compile", "--compiler=/root/compiler", "--", "build", "-I/root/pkgs/json" }, x.compile);
    try t.expectEqualStrings("/root/compiler/lib", x.runtime_lib);
    try expectStrings(&.{ "--lib-dir", "/root/sys/lib", "--env", "KOMIRA_X=1" }, x.run);
    // The last line feed is optional, and `@run` may hold nothing.
    const y = try parsed(a, "@compile\nc\n@runtime-lib\nl\n@run");
    try expectStrings(&.{"c"}, y.compile);
    try t.expectEqual(@as(usize, 0), y.run.len);
}

test "an arguments file with a section missing, out of order, empty or with two directories is refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("no `@compile` line", try refusal(a, "@runtime-lib\nl\n@run\n"));
    try t.expectEqualStrings("no `@runtime-lib` line", try refusal(a, "@compile\nc\n@run\n"));
    try t.expectEqualStrings("no `@run` line", try refusal(a, "@compile\nc\n@runtime-lib\nl\n"));
    try t.expectEqualStrings("the sections are not `@compile`, `@runtime-lib`, `@run`, in that order, from the first line", try refusal(a, "x\n@compile\nc\n@runtime-lib\nl\n@run\n"));
    try t.expectEqualStrings("the sections are not `@compile`, `@runtime-lib`, `@run`, in that order, from the first line", try refusal(a, "@compile\nc\n@run\n@runtime-lib\nl\n"));
    try t.expectEqualStrings("`@compile` holds no argument", try refusal(a, "@compile\n@runtime-lib\nl\n@run\n"));
    try t.expectEqualStrings("`@runtime-lib` holds other than one directory", try refusal(a, "@compile\nc\n@runtime-lib\n@run\n"));
    try t.expectEqualStrings("`@runtime-lib` holds other than one directory", try refusal(a, "@compile\nc\n@runtime-lib\nl\nm\n@run\n"));
    try t.expectEqualStrings("no `@compile` line", try refusal(a, ""));
}

test "build is the gate's build with docblocks' arguments after it, and nothing runs" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try parsed(a, FILE);
    const p = switch (try shim.plan(a, x, &.{ "/w/shim/mojo", "build", "-I", ".", "-o", "docblocks-check.out", "/w/run/text/b12.mojo" }, "/w/run/dirs/b12")) {
        .plan => |p| p,
        .refused => return error.TestUnexpectedResult,
    };
    try expectStrings(&.{ "/root/mojo_compile", "--compiler=/root/compiler", "--", "build", "-I/root/pkgs/json", "-I", ".", "-o", "docblocks-check.out", "/w/run/text/b12.mojo" }, p.compile);
    try t.expect(p.exec == null);
    try t.expectEqual(@as(usize, 0), p.env.len);
}

test "run builds the block into its directory and runs it with the gate's environment" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try parsed(a, FILE);
    const p = switch (try shim.plan(a, x, &.{ "/w/shim/mojo", "run", "-I", ".", "/w/run/text/b12.mojo" }, "/w/run/dirs/b12")) {
        .plan => |p| p,
        .refused => return error.TestUnexpectedResult,
    };
    try expectStrings(&.{ "/root/mojo_compile", "--compiler=/root/compiler", "--", "build", "-I/root/pkgs/json", "-I", ".", "/w/run/text/b12.mojo", "-o", "/w/run/dirs/b12/docblocks-run.out" }, p.compile);
    try t.expectEqualStrings("/w/run/dirs/b12/docblocks-run.out", p.exec.?);
    try expectStrings(&.{ "LD_LIBRARY_PATH=/root/compiler/lib:/root/sys/lib", "TMPDIR=/w/run/dirs/b12", "KOMIRA_X=1" }, p.env);
}

test "run with no library directory and no variable puts only the runtime's directory on the library path" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try parsed(a, "@compile\nc\n@runtime-lib\n/rt\n@run\n");
    const p = switch (try shim.plan(a, x, &.{ "/s/mojo", "run", "/f.mojo" }, "/d")) {
        .plan => |p| p,
        .refused => return error.TestUnexpectedResult,
    };
    try expectStrings(&.{ "LD_LIBRARY_PATH=/rt", "TMPDIR=/d" }, p.env);
}

test "a call docblocks does not make, and a run section that is not --env and --lib-dir pairs, are refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try parsed(a, FILE);
    const cases = [_]struct { argv: []const []const u8, run: []const u8, why: []const u8 }{
        .{ .argv = &.{ "/s/mojo", "run" }, .run = "", .why = "expected `run` or `build` and docblocks' arguments" },
        .{ .argv = &.{"/s/mojo"}, .run = "", .why = "expected `run` or `build` and docblocks' arguments" },
        .{ .argv = &.{ "/s/mojo", "test", "f.mojo" }, .run = "", .why = "`test` is not `run` or `build`" },
        .{ .argv = &.{ "/s/mojo", "run", "f.mojo" }, .run = "--env\n", .why = "`--env` of `@run` has no value" },
        .{ .argv = &.{ "/s/mojo", "run", "f.mojo" }, .run = "--env\nNOVALUE\n", .why = "`--env NOVALUE` is not NAME=VALUE" },
        .{ .argv = &.{ "/s/mojo", "run", "f.mojo" }, .run = "--arg\nx\n", .why = "`--arg` of `@run` is not `--env` or `--lib-dir`" },
    };
    for (cases) |c| {
        const y = if (c.run.len == 0) x else try parsed(a, try std.fmt.allocPrint(a, "@compile\nc\n@runtime-lib\nl\n@run\n{s}", .{c.run}));
        switch (try shim.plan(a, y, c.argv, "/d")) {
            .plan => return error.TestUnexpectedResult,
            .refused => |why| try t.expectEqualStrings(c.why, why),
        }
    }
}
