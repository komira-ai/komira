//! The plan of one call of docblocks' Mojo program: the arguments file read and refused, which of the gate's programs a block's
//! program is, the calls docblocks makes and refuses, and the environment a run's program gets.

const std = @import("std");
const shim = @import("shim.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

const FILE =
    \\@programs
    \\/root/tests/readme/programs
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

fn planned(a: std.mem.Allocator, x: shim.Args, argv: []const []const u8, dir: []const u8) !shim.Plan {
    return switch (try shim.plan(a, x, argv, dir)) {
        .plan => |p| p,
        .refused => |why| {
            std.debug.print("refused: {s}\n", .{why});
            return error.TestUnexpectedResult;
        },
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

test "the arguments file gives the gate's programs, the runtime's library directory and the run's arguments" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try parsed(a, FILE);
    try t.expectEqualStrings("/root/tests/readme/programs", x.programs);
    try t.expectEqualStrings("/root/compiler/lib", x.runtime_lib);
    try expectStrings(&.{ "--lib-dir", "/root/sys/lib", "--env", "KOMIRA_X=1" }, x.run);
    // The last line feed is optional, and `@run` may hold nothing.
    const y = try parsed(a, "@programs\np\n@runtime-lib\nl\n@run");
    try t.expectEqualStrings("p", y.programs);
    try t.expectEqual(@as(usize, 0), y.run.len);
    // Without `@share` the examples run with no data.
    try t.expect(x.share == null);
}

test "the arguments file of a README whose examples run with data names the data's directory in `@share`" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try parsed(a, "@programs\np\n@runtime-lib\nl\n@share\n/root/share\n@run\n--env\nA=1\n");
    try t.expectEqualStrings("p", x.programs);
    try t.expectEqualStrings("l", x.runtime_lib);
    try t.expectEqualStrings("/root/share", x.share.?);
    try expectStrings(&.{ "--env", "A=1" }, x.run);
    // After `@run` every line is an argument of the run, `@share` too.
    const y = try parsed(a, "@programs\np\n@runtime-lib\nl\n@run\n--env\n@share\n");
    try t.expect(y.share == null);
    try expectStrings(&.{ "--env", "@share" }, y.run);
}

test "an arguments file with a section missing, out of order, or with no directory or two where one belongs is refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("no `@programs` line", try refusal(a, "@runtime-lib\nl\n@run\n"));
    try t.expectEqualStrings("no `@runtime-lib` line", try refusal(a, "@programs\np\n@run\n"));
    try t.expectEqualStrings("no `@run` line", try refusal(a, "@programs\np\n@runtime-lib\nl\n"));
    try t.expectEqualStrings("the sections are not `@programs`, `@runtime-lib`, `@run`, in that order, from the first line", try refusal(a, "x\n@programs\np\n@runtime-lib\nl\n@run\n"));
    try t.expectEqualStrings("the sections are not `@programs`, `@runtime-lib`, `@run`, in that order, from the first line", try refusal(a, "@programs\np\n@run\n@runtime-lib\nl\n"));
    try t.expectEqualStrings("`@programs` holds other than one directory", try refusal(a, "@programs\n@runtime-lib\nl\n@run\n"));
    try t.expectEqualStrings("`@programs` holds other than one directory", try refusal(a, "@programs\np\nq\n@runtime-lib\nl\n@run\n"));
    try t.expectEqualStrings("`@runtime-lib` holds other than one directory", try refusal(a, "@programs\np\n@runtime-lib\n@run\n"));
    try t.expectEqualStrings("`@runtime-lib` holds other than one directory", try refusal(a, "@programs\np\n@runtime-lib\nl\nm\n@run\n"));
    // `@share`, when there, is between `@runtime-lib`'s directory and `@run`, and holds one directory.
    try t.expectEqualStrings("`@share` comes before `@runtime-lib`", try refusal(a, "@programs\np\n@share\ns\n@runtime-lib\nl\n@run\n"));
    try t.expectEqualStrings("`@runtime-lib` holds other than one directory", try refusal(a, "@programs\np\n@runtime-lib\nl\nm\n@share\ns\n@run\n"));
    try t.expectEqualStrings("`@runtime-lib` holds other than one directory", try refusal(a, "@programs\np\n@runtime-lib\n@share\ns\n@run\n"));
    try t.expectEqualStrings("`@share` holds other than one directory", try refusal(a, "@programs\np\n@runtime-lib\nl\n@share\n@run\n"));
    try t.expectEqualStrings("`@share` holds other than one directory", try refusal(a, "@programs\np\n@runtime-lib\nl\n@share\ns\nt\n@run\n"));
    try t.expectEqualStrings("`@share` holds other than one directory", try refusal(a, "@programs\np\n@runtime-lib\nl\n@share\ns\n@share\nt\n@run\n"));
    // The build of an earlier docs_readmes wrote a `@compile` section, which this one does not read.
    try t.expectEqualStrings("no `@programs` line", try refusal(a, "@compile\nc\n@runtime-lib\nl\n@run\n"));
    try t.expectEqualStrings("no `@programs` line", try refusal(a, ""));
}

const GATE = "# Generated by //tools/build/readme_examples from src/x/README.md, the example at line 3. Do not edit: line n is README line n.\ndef main() raises:\n    print(1)\n";
const BLOCK = "# Generated by docblocks from src/x/README.md, the block at line 3. Do not edit: line n is page line n.\ndef main() raises:\n    print(1)\n";

test "a block's program is the gate's when every line is the same but line 1, where each tool may name itself" {
    try t.expect(shim.same(GATE, BLOCK));
    try t.expect(shim.same(BLOCK, BLOCK));
    // No room for a comment: both programs start with the code.
    try t.expect(shim.same("def main() raises:\n    print(1)\n", "def main() raises:\n    print(1)\n"));
    try t.expect(shim.same("", ""));
}

test "a block's program is not the gate's when any other line differs, or one is longer" {
    // A line of code.
    try t.expect(!shim.same(GATE, "# Generated by docblocks from src/x/README.md, the block at line 3.\ndef main() raises:\n    print(2)\n"));
    // Line 1: a comment naming the tool in one and code or a blank line in the other.
    try t.expect(!shim.same(GATE, "\ndef main() raises:\n    print(1)\n"));
    try t.expect(!shim.same("def main() raises:\n    print(1)\n", BLOCK));
    // A comment naming a tool on a line other than line 1 is code like any other line.
    try t.expect(!shim.same("\n# Generated by a\n", "\n# Generated by b\n"));
    // One program a line longer than the other, either way round.
    try t.expect(!shim.same(GATE, BLOCK ++ "    print(2)\n"));
    try t.expect(!shim.same(GATE ++ "\n", BLOCK));
}

test "build copies the gate's build of the block to -o, and nothing runs" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try parsed(a, FILE);
    const p = try planned(a, x, &.{ "/w/shim/mojo", "build", "-I", ".", "-o", "docblocks-check.out", "/w/run/text/b12.mojo" }, "/w/run/dirs/b12");
    try t.expectEqualStrings("/w/run/text/b12.mojo", p.file);
    try t.expectEqualStrings("docblocks-check.out", p.out.?);
    try t.expectEqual(@as(usize, 0), p.env.len);
    // The flags in any order.
    const q = try planned(a, x, &.{ "/w/shim/mojo", "build", "/w/run/text/b12.mojo", "-o", "o", "-I", "." }, "/d");
    try t.expectEqualStrings("/w/run/text/b12.mojo", q.file);
    try t.expectEqualStrings("o", q.out.?);
}

test "run runs the gate's build of the block with the gate's environment" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try parsed(a, FILE);
    const p = try planned(a, x, &.{ "/w/shim/mojo", "run", "-I", ".", "/w/run/text/b12.mojo" }, "/w/run/dirs/b12");
    try t.expectEqualStrings("/w/run/text/b12.mojo", p.file);
    try t.expect(p.out == null);
    try expectStrings(&.{ "LD_LIBRARY_PATH=/root/compiler/lib:/root/sys/lib", "TMPDIR=/w/run/dirs/b12", "KOMIRA_X=1" }, p.env);
    // No `@share`: the program starts in the block's directory, where docblocks started this one.
    try t.expect(p.cwd == null);
}

test "run of a README whose examples run with data starts in the data's directory, and build is not given one" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try parsed(a, "@programs\np\n@runtime-lib\n/rt\n@share\n/root/share\n@run\n");
    const p = try planned(a, x, &.{ "/s/mojo", "run", "/f.mojo" }, "/d");
    try t.expectEqualStrings("/root/share", p.cwd.?);
    // TMPDIR stays the block's directory: the data's directory is an input of the build, not scratch.
    try expectStrings(&.{ "LD_LIBRARY_PATH=/rt", "TMPDIR=/d" }, p.env);
    const q = try planned(a, x, &.{ "/s/mojo", "build", "-o", "o", "/f.mojo" }, "/d");
    try t.expect(q.cwd == null);
}

test "run with no library directory and no variable puts only the runtime's directory on the library path" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try parsed(a, "@programs\np\n@runtime-lib\n/rt\n@run\n");
    const p = try planned(a, x, &.{ "/s/mojo", "run", "/f.mojo" }, "/d");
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
        .{ .argv = &.{ "/s/mojo", "run", "f.mojo", "-I" }, .run = "", .why = "`-I` has no value" },
        .{ .argv = &.{ "/s/mojo", "build", "f.mojo", "-o" }, .run = "", .why = "`-o` has no value" },
        .{ .argv = &.{ "/s/mojo", "run", "-o", "o", "f.mojo" }, .run = "", .why = "`-o` is given to `build`, not to `run`" },
        .{ .argv = &.{ "/s/mojo", "build", "-o", "o", "-o", "p", "f.mojo" }, .run = "", .why = "`-o` given twice" },
        .{ .argv = &.{ "/s/mojo", "run", "-g", "f.mojo" }, .run = "", .why = "`-g` is not an argument docblocks gives" },
        .{ .argv = &.{ "/s/mojo", "run", "f.mojo", "g.mojo" }, .run = "", .why = "more than one program" },
        .{ .argv = &.{ "/s/mojo", "run", "-I", "." }, .run = "", .why = "no program" },
        .{ .argv = &.{ "/s/mojo", "build", "f.mojo" }, .run = "", .why = "`build` has no `-o`" },
        .{ .argv = &.{ "/s/mojo", "run", "f.mojo" }, .run = "--env\n", .why = "`--env` of `@run` has no value" },
        .{ .argv = &.{ "/s/mojo", "run", "f.mojo" }, .run = "--env\nNOVALUE\n", .why = "`--env NOVALUE` is not NAME=VALUE" },
        .{ .argv = &.{ "/s/mojo", "run", "f.mojo" }, .run = "--arg\nx\n", .why = "`--arg` of `@run` is not `--env` or `--lib-dir`" },
    };
    for (cases) |c| {
        const y = if (c.run.len == 0) x else try parsed(a, try std.fmt.allocPrint(a, "@programs\np\n@runtime-lib\nl\n@run\n{s}", .{c.run}));
        switch (try shim.plan(a, y, c.argv, "/d")) {
            .plan => return error.TestUnexpectedResult,
            .refused => |why| try t.expectEqualStrings(c.why, why),
        }
    }
}
