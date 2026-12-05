//! Unit tests of mojo_compile_refusals.zig: the verdict on every kind of end a
//! compile can have, the lines it writes, its options, and `check` over a fake
//! compile in a scratch directory. The real compiler runs it in the actions of
//! //tools/build/mojo/compile_refusals_testdata:probe (each fixture refused)
//! and tests//negative/mojo_compile_refusals (a fixture that compiles, and one
//! refused with another message).
const std = @import("std");
const R = @import("mojo_compile_refusals.zig");
const t = std.testing;

const MSG = "constraint failed: komira_direct: the schema has no column of this name";
const ERR = "fixtures/x.mojo:9:5: error: function instantiation failed\nnote: " ++ MSG ++ "\n";

fn exited(c: u8) R.Outcome {
    return .{ .exited = c };
}

test "judge: a compile error holding the text is a refusal, from stderr or stdout" {
    try t.expectEqual(R.Verdict.refused, R.judge(exited(1), "", ERR, MSG));
    try t.expectEqual(R.Verdict.refused, R.judge(exited(1), ERR, "", MSG));
    // Any compiler status from 1 to 127 that is not the wrapper's own.
    try t.expectEqual(R.Verdict.refused, R.judge(exited(5), "", ERR, MSG));
    try t.expectEqual(R.Verdict.refused, R.judge(exited(123), "", ERR, MSG));
    try t.expectEqual(R.Verdict.refused, R.judge(exited(125), "", ERR, MSG));
}

test "judge: a fixture that compiled is not a refusal, whatever it printed" {
    try t.expectEqual(R.Verdict.compiled, R.judge(exited(0), "", "", MSG));
    try t.expectEqual(R.Verdict.compiled, R.judge(exited(0), ERR, ERR, MSG));
}

test "judge: a refusal with another message, or a part of the text, is not the refusal" {
    try t.expectEqual(R.Verdict.other_message, R.judge(exited(1), "", "error: use of unknown declaration 'Plan'\n", MSG));
    try t.expectEqual(R.Verdict.other_message, R.judge(exited(1), "", "", MSG));
    try t.expectEqual(R.Verdict.other_message, R.judge(exited(1), "", MSG[0 .. MSG.len - 1], MSG));
    // Byte for byte: another case is another message.
    try t.expectEqual(R.Verdict.other_message, R.judge(exited(1), "", "Constraint failed: komira_direct: the schema has no column of this name", MSG));
}

test "judge: the watchdog's exit 124 is not a refusal, even with the text" {
    try t.expectEqual(R.Verdict.hung, R.judge(exited(124), "", ERR, MSG));
    try t.expectEqual(R.Verdict.hung, R.judge(exited(124), "", "", MSG));
}

test "judge: a signal, an exit of 128 or more, or the crash banner is a crash" {
    try t.expectEqual(R.Verdict.crashed, R.judge(.{ .signalled = 9 }, "", ERR, MSG));
    try t.expectEqual(R.Verdict.crashed, R.judge(exited(128), "", ERR, MSG));
    try t.expectEqual(R.Verdict.crashed, R.judge(exited(134), "", ERR, MSG));
    try t.expectEqual(R.Verdict.crashed, R.judge(exited(139), "", ERR, MSG));
    try t.expectEqual(R.Verdict.crashed, R.judge(exited(255), "", ERR, MSG));
    try t.expectEqual(R.Verdict.crashed, R.judge(exited(1), "", ERR ++ "Stack dump:\n0. Program arguments: mojo build\n", MSG));
    try t.expectEqual(R.Verdict.crashed, R.judge(exited(1), "Stack dump:\n", ERR, MSG));
}

test "judge: the compile wrapper's own exits are not a refusal" {
    for ([_]u8{ 2, 3, 4, 126, 127 }) |c| {
        try t.expectEqual(R.Verdict.wrapper_failed, R.judge(exited(c), "", ERR, MSG));
    }
}

test "explain: each verdict's line, exactly" {
    const a = t.allocator;
    const L = "//p:refusals";
    const F = "fixtures/no_such_column.mojo";
    const cases = [_]struct { v: R.Verdict, o: R.Outcome, want: []const u8 }{
        .{ .v = .refused, .o = exited(1), .want = "mojo_compile_refusals: //p:refusals: fixtures/no_such_column.mojo is refused (exit 1) with `" ++ MSG ++ "`" },
        .{ .v = .compiled, .o = exited(0), .want = "mojo_compile_refusals: //p:refusals: fixtures/no_such_column.mojo compiled, but it must be refused with `" ++ MSG ++ "`" },
        .{ .v = .other_message, .o = exited(1), .want = "mojo_compile_refusals: //p:refusals: fixtures/no_such_column.mojo is refused (exit 1), but its output does not hold `" ++ MSG ++ "`" },
        .{ .v = .hung, .o = exited(124), .want = "mojo_compile_refusals: //p:refusals: fixtures/no_such_column.mojo: the compile watchdog stopped an idle compiler (exit 124), which is not a refusal" },
        .{ .v = .crashed, .o = .{ .signalled = 11 }, .want = "mojo_compile_refusals: //p:refusals: fixtures/no_such_column.mojo: the compiler crashed (signal 11), which is not a refusal" },
        .{ .v = .crashed, .o = exited(139), .want = "mojo_compile_refusals: //p:refusals: fixtures/no_such_column.mojo: the compiler crashed (exit 139), which is not a refusal" },
        .{ .v = .wrapper_failed, .o = exited(2), .want = "mojo_compile_refusals: //p:refusals: fixtures/no_such_column.mojo: the compile wrapper failed (exit 2) before the compiler could refuse it" },
    };
    for (cases) |c| {
        const got = try R.explain(a, c.v, c.o, L, F, MSG);
        defer a.free(got);
        try t.expectEqualStrings(c.want, got);
    }
}

test "lastLines: the last n lines, a final line without a newline counted" {
    try t.expectEqualStrings("b\nc\n", R.lastLines("a\nb\nc\n", 2));
    try t.expectEqualStrings("b\nc", R.lastLines("a\nb\nc", 2));
    try t.expectEqualStrings("a\nb\nc\n", R.lastLines("a\nb\nc\n", 3));
    try t.expectEqualStrings("a\nb\nc\n", R.lastLines("a\nb\nc\n", 100));
    try t.expectEqualStrings("", R.lastLines("", 5));
    try t.expectEqualStrings("", R.lastLines("a\n", 0));
    try t.expectEqualStrings("x", R.lastLines("x", 1));
}

const GOOD = [_][]const u8{ "--label", "//p:r", "--fixture", "f/x.mojo", "--expect", MSG, "--out", "o/x", "--", "wrap", "build", "f/x.mojo" };

test "parse: every option, and the command after --" {
    const o = try R.parse(&GOOD);
    try t.expectEqualStrings("//p:r", o.label);
    try t.expectEqualStrings("f/x.mojo", o.fixture);
    try t.expectEqualStrings(MSG, o.expect);
    try t.expectEqualStrings("o/x", o.out);
    try t.expectEqual(@as(usize, 3), o.cmd.len);
    try t.expectEqualStrings("wrap", o.cmd[0]);
    try t.expectEqualStrings("f/x.mojo", o.cmd[2]);
    // A `--` inside the command is the command's.
    const o2 = try R.parse(&[_][]const u8{ "--out", "o", "--label", "l", "--expect", "e", "--fixture", "f", "--", "wrap", "--", "build" });
    try t.expectEqual(@as(usize, 3), o2.cmd.len);
    try t.expectEqualStrings("--", o2.cmd[1]);
}

test "parse: refusals" {
    try t.expectError(error.NoCommand, R.parse(GOOD[0 .. GOOD.len - 3]));
    try t.expectError(error.NoCommand, R.parse(GOOD[0 .. GOOD.len - 4]));
    try t.expectError(error.NoCommand, R.parse(&[_][]const u8{}));
    try t.expectError(error.MissingValue, R.parse(&[_][]const u8{"--label"}));
    try t.expectError(error.UnknownOption, R.parse(&[_][]const u8{ "--labl", "x", "--", "c" }));
    try t.expectError(error.EmptyExpect, R.parse(&[_][]const u8{ "--label", "l", "--fixture", "f", "--expect", "", "--out", "o", "--", "c" }));
    // Each option is required.
    try t.expectError(error.MissingOption, R.parse(&[_][]const u8{ "--fixture", "f", "--expect", "e", "--out", "o", "--", "c" }));
    try t.expectError(error.MissingOption, R.parse(&[_][]const u8{ "--label", "l", "--expect", "e", "--out", "o", "--", "c" }));
    try t.expectError(error.MissingOption, R.parse(&[_][]const u8{ "--label", "l", "--fixture", "f", "--out", "o", "--", "c" }));
    try t.expectError(error.MissingOption, R.parse(&[_][]const u8{ "--label", "l", "--fixture", "f", "--expect", "e", "--", "c" }));
}

test "objectPath: the fixture's stem under the output directory" {
    const a = t.allocator;
    const p = try R.objectPath(a, "out/dir", "fixtures/no_such_column.mojo");
    defer a.free(p);
    try t.expectEqualStrings("out/dir/no_such_column.o", p);
    const q = try R.objectPath(a, "o", "plain");
    defer a.free(q);
    try t.expectEqualStrings("o/plain.o", q);
}

// ---- check, over a fake compile ---------------------------------------------

/// A compile that ends as `ran`, recording the command it was given.
const Fake = struct {
    ran: R.Ran,
    argv: *[]const []const u8,

    pub fn spawn(f: Fake, a: std.mem.Allocator, argv: []const []const u8) !R.Ran {
        f.argv.* = try a.dupe([]const u8, argv);
        return f.ran;
    }
};

/// A command that cannot be started.
const Missing = struct {
    pub fn spawn(_: Missing, _: std.mem.Allocator, _: []const []const u8) !R.Ran {
        return error.FileNotFound;
    }
};

const Run = struct { ok: bool, report: []const u8, out: []const u8, argv: []const []const u8, dir: std.testing.TmpDir };

fn runCheck(a: std.mem.Allocator, ran: R.Ran) !Run {
    var tmp = t.tmpDir(.{});
    const root = try tmp.dir.realpathAlloc(a, ".");
    const out = try std.fs.path.join(a, &.{ root, "refused", "x" });
    var argv: []const []const u8 = &.{};
    var report = std.ArrayList(u8).empty;
    const ok = try R.check(a, .{ .label = "//p:r", .fixture = "fixtures/x.mojo", .expect = MSG, .out = out, .cmd = &.{ "wrap", "--", "build", "fixtures/x.mojo" } }, Fake{ .ran = ran, .argv = &argv }, &report);
    return .{ .ok = ok, .report = report.items, .out = out, .argv = argv, .dir = tmp };
}

test "check: a refusal adds -o to the command and writes refused.txt" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var r = try runCheck(a, .{ .outcome = exited(1), .stdout = "", .stderr = ERR });
    defer r.dir.cleanup();
    try t.expect(r.ok);
    try t.expectEqualStrings("", r.report);
    try t.expectEqual(@as(usize, 6), r.argv.len);
    try t.expectEqualStrings("fixtures/x.mojo", r.argv[3]);
    try t.expectEqualStrings("-o", r.argv[4]);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "{s}/x.o", .{r.out}), r.argv[5]);
    const got = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ r.out, R.REFUSED_FILE }), 1 << 16);
    try t.expectEqualStrings("mojo_compile_refusals: //p:r: fixtures/x.mojo is refused (exit 1) with `" ++ MSG ++ "`\n", got);
}

test "check: a fixture that compiled fails, naming it, with the output's last lines" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var r = try runCheck(a, .{ .outcome = exited(0), .stdout = "built\n", .stderr = "" });
    defer r.dir.cleanup();
    try t.expect(!r.ok);
    try t.expectEqualStrings(
        "mojo_compile_refusals: //p:r: fixtures/x.mojo compiled, but it must be refused with `" ++ MSG ++ "`\n" ++
            "(the compile's stderr is empty)\n" ++
            "the last lines of the compile's stdout:\nbuilt\n",
        r.report,
    );
    // No refused.txt.
    try t.expectError(error.FileNotFound, std.fs.cwd().access(try std.fs.path.join(a, &.{ r.out, R.REFUSED_FILE }), .{}));
}

test "check: another message fails with the compiler's output, a final line without newline closed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var r = try runCheck(a, .{ .outcome = exited(1), .stdout = "", .stderr = "x.mojo:1:1: error: other" });
    defer r.dir.cleanup();
    try t.expect(!r.ok);
    try t.expectEqualStrings(
        "mojo_compile_refusals: //p:r: fixtures/x.mojo is refused (exit 1), but its output does not hold `" ++ MSG ++ "`\n" ++
            "the last lines of the compile's stderr:\nx.mojo:1:1: error: other\n" ++
            "(the compile's stdout is empty)\n",
        r.report,
    );
}

test "check: only the last lines of a long output are reported" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var long = std.ArrayList(u8).empty;
    var i: usize = 0;
    while (i < R.TAIL_LINES + 10) : (i += 1) try long.appendSlice(a, try std.fmt.allocPrint(a, "line {d}\n", .{i}));
    var r = try runCheck(a, .{ .outcome = exited(124), .stdout = "", .stderr = long.items });
    defer r.dir.cleanup();
    try t.expect(!r.ok);
    try t.expect(std.mem.indexOf(u8, r.report, "line 9\n") == null);
    try t.expect(std.mem.indexOf(u8, r.report, "\nline 10\n") != null);
    try t.expect(std.mem.endsWith(u8, r.report, "line 49\n(the compile's stdout is empty)\n"));
    try t.expect(std.mem.startsWith(u8, r.report, "mojo_compile_refusals: //p:r: fixtures/x.mojo: the compile watchdog stopped an idle compiler (exit 124), which is not a refusal\n"));
}

test "check: a command that cannot be started is the tool's error, not a verdict" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const out = try std.fs.path.join(a, &.{ try tmp.dir.realpathAlloc(a, "."), "o" });
    var report = std.ArrayList(u8).empty;
    try t.expectError(error.FileNotFound, R.check(a, .{ .label = "l", .fixture = "f.mojo", .expect = MSG, .out = out, .cmd = &.{"wrap"} }, Missing{}, &report));
    try t.expectEqualStrings("", report.items);
}
