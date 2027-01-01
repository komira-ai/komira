//! run-task-example's verdicts, each held by exact equality: a program that
//! does not compile names the compiler's first error (a probe's says a probe
//! must compile), an example that raises names the message, a differing
//! output names its first line, a probe that runs or raises another message
//! is refused, and --expect-failure passes only on the exact line. Also the
//! flags it refuses, and the compile and gate command lines it builds.
//! The object store stand-in: its flag, the `--arg` of each endpoint it prints, its first line read from a
//! pipe (line, closed, or nothing in time), and the verdict of one that does
//! not start.

const std = @import("std");
const te = @import("task_example.zig");
const cli = @import("cli.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

const D = "src/komira/docs/tasks/1-read-csv-file";

test "a compile that exits 0 is no refusal" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    try t.expect((try te.compileVerdict(arena.allocator(), D, "example.mojo", false, 0, "warning: x\n")) == null);
}

test "a compile that fails names the compiler's first error line, with the whole output as its detail" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "src/komira/docs/tasks/1-read-csv-file/example.mojo:2:6: warning: unused\n" ++
        "src/komira/docs/tasks/1-read-csv-file/example.mojo:5:11: error: use of unknown declaration 'scan_tsv'\r\n" ++
        "src/komira/docs/tasks/1-read-csv-file/example.mojo:7:3: error: second\n";
    const v = (try te.compileVerdict(a, D, "example.mojo", false, 1, text)).?;
    try t.expectEqualStrings("src/komira/docs/tasks/1-read-csv-file/example.mojo:5:11: error: use of unknown declaration 'scan_tsv'", v.line);
    try t.expectEqualStrings(text, v.detail);
}

test "a compile that fails naming no error says so, with its exit status" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const v = (try te.compileVerdict(arena.allocator(), D, "example.mojo", false, 134, "Segmentation fault\n")).?;
    try t.expectEqualStrings("src/komira/docs/tasks/1-read-csv-file/example.mojo: does not compile (exit 134)", v.line);
}

test "a probe that does not compile is refused for that, whatever its error file says" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "src/komira/docs/tasks/1-read-csv-file/probe_x.mojo:4:5: error: 'LazyFrame' value has no attribute 'pivot'\n";
    const v = (try te.compileVerdict(a, D, "probe_x.mojo", true, 1, text)).?;
    try t.expectEqualStrings("src/komira/docs/tasks/1-read-csv-file/probe_x.mojo:4:5: error: 'LazyFrame' value has no attribute 'pivot', and a probe fails for what komira cannot do yet, when it runs, never for a compile error", v.line);
    const none = (try te.compileVerdict(a, D, "probe_x.mojo", true, 2, "")).?;
    try t.expectEqualStrings("src/komira/docs/tasks/1-read-csv-file/probe_x.mojo: does not compile (exit 2), and a probe fails for what komira cannot do yet, when it runs, never for a compile error", none.line);
}

test "the directory the program was compiled from is taken out of the compiler's output, absolute or relative" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try te.unprefixed(a, "/abs/w/p/src/a.mojo:1:1: error: x\nw/p/src/a.mojo:2:2: note: y\n", &.{ "/abs/w/p/", "", "w/p/" });
    try t.expectEqualStrings("src/a.mojo:1:1: error: x\nsrc/a.mojo:2:2: note: y\n", got);
}

test "the first error is the first line holding `: error: `; none in a text without one" {
    try t.expectEqualStrings("a.mojo:3:1: error: z", te.firstError("a.mojo:1:1: note: x\nerror text\na.mojo:3:1: error: z\r\na.mojo:4:1: error: w\n").?);
    try t.expect(te.firstError("a.mojo:1:1: warning: x\n") == null);
    try t.expect(te.firstError("") == null);
}

test "the raised message is the rest of the last line the runtime writes for an unhandled error" {
    try t.expectEqualStrings("second", te.raisedMessage("x\nUnhandled exception caught during execution: first\nUnhandled exception caught during execution: second\r\nGATED TEST FAILED\n").?);
    try t.expectEqualStrings("", te.raisedMessage("Unhandled exception caught during execution: ").?);
    try t.expect(te.raisedMessage("GATED TEST FAILED: x (exit 1)\n  Unhandled exception caught during execution: indented\n") == null);
    try t.expect(te.raisedMessage("") == null);
}

const WANT = "+----+\n| id |\n+----+\n| 1  |\n+----+\n1 rows\n";

test "an example that exits 0 printing its expected output byte for byte passes" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    try t.expect((try te.exampleVerdict(arena.allocator(), D, .{ .code = 0, .stdout = WANT, .log = "" }, WANT)) == null);
}

test "an example whose output differs is refused at its first differing line of expected_output.txt" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = "+----+\n| id |\n+----+\n| 2  |\n+----+\n1 rows\n";
    const v = (try te.exampleVerdict(a, D, .{ .code = 0, .stdout = got, .log = "" }, WANT)).?;
    try t.expectEqualStrings("src/komira/docs/tasks/1-read-csv-file/expected_output.txt:4: expected \"| 1  |\", printed \"| 2  |\"", v.line);
    try t.expectEqualStrings("--- src/komira/docs/tasks/1-read-csv-file/expected_output.txt expected ---\n" ++ WANT ++ "--- printed ---\n" ++ got ++ "--- end ---\n", v.detail);
}

test "an example that leaves out the last line feed, or prints nothing, is refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = (try te.exampleVerdict(a, D, .{ .code = 0, .stdout = WANT[0 .. WANT.len - 1], .log = "" }, WANT)).?;
    try t.expectEqualStrings("src/komira/docs/tasks/1-read-csv-file/expected_output.txt:7: expected \"\", printed missing", v.line);
    const empty = (try te.exampleVerdict(a, D, .{ .code = 0, .stdout = "", .log = "" }, WANT)).?;
    try t.expectEqualStrings("src/komira/docs/tasks/1-read-csv-file/expected_output.txt:1: expected \"+----+\", printed \"\"", empty.line);
}

test "an example that raises is refused with the message, whatever it printed" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const log = "GATED TEST FAILED: x (exit 1)\nUnhandled exception caught during execution: collect: no column amount\n";
    const v = (try te.exampleVerdict(arena.allocator(), D, .{ .code = 1, .stdout = WANT, .log = log }, WANT)).?;
    try t.expectEqualStrings("src/komira/docs/tasks/1-read-csv-file/example.mojo: main raised \"collect: no column amount\"", v.line);
}

test "an example that exits non-zero raising nothing is refused with its status" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const v = (try te.exampleVerdict(arena.allocator(), D, .{ .code = 139, .stdout = WANT, .log = "GATED TEST FAILED: x (exit 139)\n" }, WANT)).?;
    try t.expectEqualStrings("src/komira/docs/tasks/1-read-csv-file/example.mojo: exited 139", v.line);
}

test "a probe's error file is its one line, less one final line feed" {
    try t.expectEqualStrings("komira cannot do this yet", te.probeWant("komira cannot do this yet\n"));
    try t.expectEqualStrings("a\n", te.probeWant("a\n\n"));
    try t.expectEqualStrings("a", te.probeWant("a"));
}

test "a probe that raises the message of its error file passes" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const log = "Unhandled exception caught during execution: komira cannot do this yet\n";
    try t.expect((try te.probeVerdict(arena.allocator(), D, "other", .{ .code = 1, .stdout = "", .log = log }, "komira cannot do this yet")) == null);
}

test "a probe that runs to the end is refused, asking for the page to be updated" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const v = (try te.probeVerdict(arena.allocator(), D, "runs", .{ .code = 0, .stdout = "done\n", .log = "" }, "another\nrefusal")).?;
    try t.expectEqualStrings("src/komira/docs/tasks/1-read-csv-file/probe_runs.mojo: ran to the end, but probe_runs.error.txt says it fails with \"another\\nrefusal\": if komira does this now, update the page, its catalogue status and the probe", v.line);
}

test "a probe that raises another message is refused at line 1 of its error file" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const log = "Unhandled exception caught during execution: komira cannot do this yet\n";
    const v = (try te.probeVerdict(arena.allocator(), D, "other", .{ .code = 1, .stdout = "", .log = log }, "another refusal")).?;
    try t.expectEqualStrings("src/komira/docs/tasks/1-read-csv-file/probe_other.error.txt:1: expected \"another refusal\", raised \"komira cannot do this yet\"", v.line);
}

test "a probe that exits non-zero raising nothing is refused with its status" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const v = (try te.probeVerdict(arena.allocator(), D, "crash", .{ .code = 125, .stdout = "", .log = "hang limit\n" }, "x")).?;
    try t.expectEqualStrings("src/komira/docs/tasks/1-read-csv-file/probe_crash.mojo: exited 125", v.line);
}

test "without an expected failure a run passes only with no refusal" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("PASS\n", (try te.decide(a, null, null)).pass);
    try t.expectEqualStrings("x.mojo: exited 1", (try te.decide(a, null, "x.mojo: exited 1")).fail);
}

test "with an expected failure a run passes only when the refusal is exactly that line" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("PASS (failed as expected: L)\n", (try te.decide(a, "L", "L")).pass);
    try t.expectEqualStrings("run-task-example: was expected to fail with \"L\", and it passed", (try te.decide(a, "L", null)).fail);
    try t.expectEqualStrings("run-task-example: was expected to fail with \"L\", and it failed with \"L2\"", (try te.decide(a, "L", "L2")).fail);
    try t.expectEqualStrings("run-task-example: was expected to fail with \"L\", and it failed with \"xL\"", (try te.decide(a, "L", "xL")).fail);
}

test "a folder name is one non-empty path segment" {
    try t.expect(te.isName("1-read-csv-file"));
    for ([_][]const u8{ "", ".", "..", "a/b", "a\x00b" }) |s| try t.expect(!te.isName(s));
    const p = te.splitProbe("1-read-csv-file/other").?;
    try t.expectEqualStrings("1-read-csv-file", p.task);
    try t.expectEqualStrings("other", p.name);
    for ([_][]const u8{ "1-read-csv-file", "/other", "1-read-csv-file/", "a/b/c", "../x" }) |s| try t.expect(te.splitProbe(s) == null);
}

test "a command file is its non-empty lines, one word each" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const w = try te.words(arena.allocator(), "gate\nmojo\n\n--busybox\nbuck-out/b with space\n");
    try t.expectEqual(@as(usize, 4), w.len);
    try t.expectEqualStrings("buck-out/b with space", w[3]);
}

test "the compile gets the source root before its `--`, then the program and its output" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = try te.compileArgv(a, &.{ "wrap", "--compiler=c", "--", "build", "-Iinc" }, "w/p", "w/p/x/example.mojo", "w/root/bin/example");
    const want = [_][]const u8{ "wrap", "--compiler=c", "--source-root=w/p", "--", "build", "-Iinc", "w/p/x/example.mojo", "-o", "w/root/bin/example" };
    try t.expectEqual(want.len, argv.len);
    for (want, argv) |x, y| try t.expectEqualStrings(x, y);
    try t.expectError(error.NoSeparator, te.compileArgv(a, &.{ "wrap", "build" }, "w/p", "p.mojo", "e"));
}

test "the gate gets the label, the test, its marker and stdout, then each library directory" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const argv = try te.runArgv(arena.allocator(), &.{ "gate", "mojo" }, "L", "w/root/bin/example", "w/gate.passed", "w/stdout.txt", &.{ "lib1", "lib2" }, &.{});
    const want = [_][]const u8{ "gate", "mojo", "--label", "L", "--test", "w/root/bin/example", "--marker", "w/gate.passed", "--stdout", "w/stdout.txt", "--lib-dir", "lib1", "--lib-dir", "lib2" };
    try t.expectEqual(want.len, argv.len);
    for (want, argv) |x, y| try t.expectEqualStrings(x, y);
}

const BASE = [_][]const u8{ "--tree", "t", "--display", "src/d", "--compile", "c.cmd", "--run", "r.cmd", "--work", "w", "--out", "o" };

fn parsed(a: std.mem.Allocator, extra: []const []const u8) !te.Parsed {
    return te.parse(a, try std.mem.concat(a, []const u8, &.{ &BASE, extra }));
}

test "the flags of a task, and of a probe with library directories and an expected failure" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f = (try parsed(a, &.{ "--task", "1-a" })).flags;
    try t.expectEqualStrings("1-a", f.task);
    try t.expect(f.probe == null);
    try t.expect(f.expect_failure == null);
    try t.expectEqual(@as(usize, 0), f.lib_dirs.len);
    try t.expectEqualStrings("src/d", f.display);
    try t.expectEqualStrings("w", f.work);
    const g = (try parsed(a, &.{ "--probe=1-a/runs", "--lib-dir", "l1", "--lib-dir=l2", "--expect-failure", "x: y" })).flags;
    try t.expectEqualStrings("1-a", g.task);
    try t.expectEqualStrings("runs", g.probe.?);
    try t.expectEqualStrings("x: y", g.expect_failure.?);
    try t.expectEqual(@as(usize, 2), g.lib_dirs.len);
    try t.expectEqualStrings("l2", g.lib_dirs[1]);
}

test "each refused use of the flags names why" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Case = struct { argv: []const []const u8, why: []const u8 };
    const cases = [_]Case{
        .{ .argv = &.{ "--task", "1-a", "stray" }, .why = "run-task-example: stray is not a flag" },
        .{ .argv = &.{"--task"}, .why = "run-task-example: --task needs a value" },
        .{ .argv = &.{"--task="}, .why = "run-task-example: --task is empty" },
        .{ .argv = &.{ "--task", "1-a", "--root", "x" }, .why = "run-task-example: unknown flag --root" },
        .{ .argv = &.{ "--task", "1-a", "--work", "x" }, .why = "run-task-example: --work given twice" },
        .{ .argv = &.{}, .why = "run-task-example needs --task or --probe" },
        .{ .argv = &.{ "--task", "1-a", "--probe", "1-a/p" }, .why = "run-task-example takes --task or --probe, not both" },
        .{ .argv = &.{ "--task", "1-a/b" }, .why = "run-task-example: --task is <rank>-<slug>, not 1-a/b" },
        .{ .argv = &.{ "--probe", "1-a" }, .why = "run-task-example: --probe is <rank>-<slug>/<name>, not 1-a" },
    };
    for (cases) |c| {
        try t.expectEqualStrings(c.why, (try parsed(a, c.argv)).refused);
    }
    // A required flag left out.
    try t.expectEqualStrings("run-task-example needs --out", (try te.parse(a, &.{ "--tree", "t", "--display", "d", "--compile", "c", "--run", "r", "--work", "w", "--task", "1-a" })).refused);
    try t.expectEqualStrings("run-task-example needs --tree", (try te.parse(a, &.{"--task=1-a"})).refused);
}

/// A directory of its own under the test run's TMPDIR (the zig_test rule
/// gives each run one), removed by `done`.
const Scratch = struct {
    parent: std.fs.Dir,
    name: []const u8,
    dir: std.fs.Dir,

    fn init(a: std.mem.Allocator, name: []const u8) !Scratch {
        const tmp = std.process.getEnvVarOwned(a, "TMPDIR") catch try a.dupe(u8, "/tmp");
        var parent = try std.fs.cwd().openDir(tmp, .{});
        const sub = try std.fmt.allocPrint(a, "readme_examples_{s}_{d}", .{ name, std.os.linux.getpid() });
        try parent.makePath(sub);
        return .{ .parent = parent, .name = sub, .dir = try parent.openDir(sub, .{}) };
    }

    fn done(self: *Scratch) void {
        self.dir.close();
        self.parent.deleteTree(self.name) catch {};
        self.parent.close();
    }
};

test "the command refuses its usage, a file it cannot read, a compile file with no `--` and a compiler it cannot start, each exit 2" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try Scratch.init(a, "run_task_example");
    defer tmp.done();
    const head = [_][]const u8{ "tool", "run-task-example", "--tree", "tree", "--display", "src/d", "--run", "run.cmd", "--work", "w", "--out", "o.pass", "--task", "1-a" };

    const usage = cli.run(a, tmp.dir, &.{ "tool", "run-task-example", "--task", "1-a" });
    try t.expectEqual(@as(u8, 2), usage.code);
    try t.expectEqualStrings("readme-examples: run-task-example needs --tree\n", usage.stdout);

    const missing = cli.run(a, tmp.dir, try std.mem.concat(a, []const u8, &.{ &head, &.{ "--compile", "compile.cmd" } }));
    try t.expectEqual(@as(u8, 2), missing.code);
    try t.expectEqualStrings("readme-examples: cannot read tree/1-a/example.mojo: FileNotFound\n", missing.stdout);

    try tmp.dir.makePath("tree/1-a");
    try tmp.dir.writeFile(.{ .sub_path = "tree/1-a/example.mojo", .data = "def main():\n    print(1)\n" });
    try tmp.dir.writeFile(.{ .sub_path = "tree/1-a/expected_output.txt", .data = "1\n" });
    try tmp.dir.writeFile(.{ .sub_path = "run.cmd", .data = "gate\nmojo\n" });
    try tmp.dir.writeFile(.{ .sub_path = "nosep.cmd", .data = "wrap\nbuild\n" });
    const nosep = cli.run(a, tmp.dir, try std.mem.concat(a, []const u8, &.{ &head, &.{ "--compile", "nosep.cmd" } }));
    try t.expectEqual(@as(u8, 2), nosep.code);
    try t.expectEqualStrings("readme-examples: nosep.cmd holds no `--`: it is a compile command, up to the compiler's arguments\n", nosep.stdout);
    // The program was staged at its path below the source root.
    const staged = try tmp.dir.readFileAlloc(a, "w/p/src/d/1-a/example.mojo", 1 << 16);
    try t.expectEqualStrings("def main():\n    print(1)\n", staged);

    // A run file with no word in it, refused before anything compiles.
    try tmp.dir.writeFile(.{ .sub_path = "blank.cmd", .data = "\n\n" });
    const blank_head = [_][]const u8{ "tool", "run-task-example", "--tree", "tree", "--display", "src/d", "--run", "blank.cmd", "--work", "w2", "--out", "o.pass", "--task", "1-a", "--compile", "nosep.cmd" };
    const blank = cli.run(a, tmp.dir, &blank_head);
    try t.expectEqual(@as(u8, 2), blank.code);
    try t.expectEqualStrings("readme-examples: blank.cmd is empty: it is the gate's command\n", blank.stdout);
    try t.expectError(error.FileNotFound, tmp.dir.access("w2", .{}));

    // A run file it cannot read.
    const no_run = cli.run(a, tmp.dir, &.{ "tool", "run-task-example", "--tree", "tree", "--display", "src/d", "--run", "gone.cmd", "--work", "w", "--out", "o.pass", "--task", "1-a", "--compile", "nosep.cmd" });
    try t.expectEqual(@as(u8, 2), no_run.code);
    try t.expectEqualStrings("readme-examples: cannot read gone.cmd: FileNotFound\n", no_run.stdout);

    try tmp.dir.writeFile(.{ .sub_path = "absent.cmd", .data = "no_such_compiler/wrap\n--\nbuild\n" });
    const absent = cli.run(a, tmp.dir, try std.mem.concat(a, []const u8, &.{ &head, &.{ "--compile", "absent.cmd" } }));
    try t.expectEqual(@as(u8, 2), absent.code);
    try t.expectEqualStrings("readme-examples: cannot run no_such_compiler/wrap: FileNotFound\n", absent.stdout);
    try t.expectError(error.FileNotFound, tmp.dir.access("o.pass", .{}));
}

test "finish writes the pass marker on a pass, and prints the detail and the line on a refusal, exit 1" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try Scratch.init(a, "finish");
    defer tmp.done();

    const passed = te.finish(a, tmp.dir, "a.pass", null, null);
    try t.expectEqual(@as(u8, 0), passed.code);
    try t.expectEqualStrings("", passed.stdout);
    try t.expectEqualStrings("PASS\n", try tmp.dir.readFileAlloc(a, "a.pass", 1 << 10));

    const expected = te.finish(a, tmp.dir, "b.pass", "d/x: exited 3", .{ .line = "d/x: exited 3", .detail = "log\n" });
    try t.expectEqual(@as(u8, 0), expected.code);
    try t.expectEqualStrings("PASS (failed as expected: d/x: exited 3)\n", try tmp.dir.readFileAlloc(a, "b.pass", 1 << 10));

    // A detail that ends its last line gets no blank line before the verdict;
    // one that does not gets its line ended.
    const ended = te.finish(a, tmp.dir, "c.pass", null, .{ .line = "d/x: exited 3", .detail = "log\n" });
    try t.expectEqual(@as(u8, 1), ended.code);
    try t.expectEqualStrings("log\nd/x: exited 3\n", ended.stdout);
    const open_line = te.finish(a, tmp.dir, "c.pass", null, .{ .line = "d/x: exited 3", .detail = "log" });
    try t.expectEqualStrings("log\nd/x: exited 3\n", open_line.stdout);
    const bare = te.finish(a, tmp.dir, "c.pass", null, .{ .line = "d/x: exited 3", .detail = "" });
    try t.expectEqualStrings("d/x: exited 3\n", bare.stdout);
    try t.expectError(error.FileNotFound, tmp.dir.access("c.pass", .{}));

    // An expected failure that does not come is a refusal too.
    const missed = te.finish(a, tmp.dir, "c.pass", "d/x: exited 3", null);
    try t.expectEqual(@as(u8, 1), missed.code);
    try t.expectEqualStrings("run-task-example: was expected to fail with \"d/x: exited 3\", and it passed\n", missed.stdout);

    // A marker it cannot write.
    const unwritable = te.finish(a, tmp.dir, "no/such/dir/d.pass", null, null);
    try t.expectEqual(@as(u8, 2), unwritable.code);
    try t.expectEqualStrings("readme-examples: cannot write no/such/dir/d.pass: FileNotFound\n", unwritable.stdout);
}

test "after a compile that succeeds, a gate that exits 0 and writes no stdout file is refused by name, exit 2, with no pass marker" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try Scratch.init(a, "gate_stdout");
    defer tmp.done();
    try tmp.dir.makePath("tree/1-a");
    try tmp.dir.writeFile(.{ .sub_path = "tree/1-a/example.mojo", .data = "def main():\n    print(1)\n" });
    try tmp.dir.writeFile(.{ .sub_path = "tree/1-a/expected_output.txt", .data = "1\n" });
    // `true` (the busybox applet on the test's PATH) is a compiler that
    // succeeds and a gate that exits 0 without running anything.
    try tmp.dir.writeFile(.{ .sub_path = "compile.cmd", .data = "true\n--\nbuild\n" });
    try tmp.dir.writeFile(.{ .sub_path = "ok.cmd", .data = "true\n" });
    try tmp.dir.writeFile(.{ .sub_path = "fail.cmd", .data = "false\n" });

    const silent = cli.run(a, tmp.dir, &.{ "tool", "run-task-example", "--tree", "tree", "--display", "src/d", "--task", "1-a", "--compile", "compile.cmd", "--run", "ok.cmd", "--work", "w1", "--out", "w1.pass" });
    try t.expectEqual(@as(u8, 2), silent.code);
    try t.expectEqualStrings("readme-examples: the gate exited 0 and wrote no w1/stdout.txt\n", silent.stdout);
    try t.expectError(error.FileNotFound, tmp.dir.access("w1.pass", .{}));

    // A gate that fails before the program runs writes no stdout file
    // either: its exit status is the verdict, not the missing file.
    const failed = cli.run(a, tmp.dir, &.{ "tool", "run-task-example", "--tree", "tree", "--display", "src/d", "--task", "1-a", "--compile", "compile.cmd", "--run", "fail.cmd", "--work", "w2", "--out", "w2.pass", "--expect-failure", "src/d/1-a/example.mojo: exited 1" });
    try t.expectEqualStrings("", failed.stdout);
    try t.expectEqual(@as(u8, 0), failed.code);
    try t.expectEqualStrings("PASS (failed as expected: src/d/1-a/example.mojo: exited 1)\n", try tmp.dir.readFileAlloc(a, "w2.pass", 1 << 10));

    // A stdout path it cannot read as a file is refused, naming it.
    try tmp.dir.makePath("w3/stdout.txt");
    const unreadable = cli.run(a, tmp.dir, &.{ "tool", "run-task-example", "--tree", "tree", "--display", "src/d", "--task", "1-a", "--compile", "compile.cmd", "--run", "ok.cmd", "--work", "w3", "--out", "w3.pass" });
    try t.expectEqual(@as(u8, 2), unreadable.code);
    try t.expectEqualStrings("readme-examples: cannot read w3/stdout.txt: IsDir\n", unreadable.stdout);
    try t.expectError(error.FileNotFound, tmp.dir.access("w3.pass", .{}));
}

test "the gate gets one --arg per endpoint of the store, in order, after the library directories" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const args = try te.storeArgs(a, "http://127.0.0.1:1 http://127.0.0.1:2\n");
    const argv = try te.runArgv(a, &.{"gate"}, "L", "e", "m", "s", &.{"lib1"}, args);
    const want = [_][]const u8{ "gate", "--label", "L", "--test", "e", "--marker", "m", "--stdout", "s", "--lib-dir", "lib1", "--arg", "http://127.0.0.1:1", "--arg", "http://127.0.0.1:2" };
    try t.expectEqual(want.len, argv.len);
    for (want, argv) |x, y| try t.expectEqualStrings(x, y);
}

test "the endpoints are the words of the first line: extra spaces and a carriage return are dropped, later lines are not read" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const args = try te.storeArgs(a, "  http://127.0.0.1:1   http://127.0.0.1:2 \r\nhttp://127.0.0.1:3\n");
    const want = [_][]const u8{ "--arg", "http://127.0.0.1:1", "--arg", "http://127.0.0.1:2" };
    try t.expectEqual(want.len, args.len);
    for (want, args) |x, y| try t.expectEqualStrings(x, y);
}

test "an empty line of endpoints, and text with no line feed, are refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectError(error.EmptyLine, te.storeArgs(a, "\n"));
    try t.expectError(error.EmptyLine, te.storeArgs(a, " \r\n"));
    try t.expectError(error.NoLineFeed, te.storeArgs(a, "http://127.0.0.1:1"));
    try t.expectError(error.NoLineFeed, te.storeArgs(a, ""));
}

test "a store that did not start is refused at the example, with the store's log as the detail" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const v = try te.storeVerdict(arena.allocator(), D, "example.mojo", "it exited (exit 3) before printing its endpoints", "boom\n");
    try t.expectEqualStrings("src/komira/docs/tasks/1-read-csv-file/example.mojo: the object store stand-in did not start: it exited (exit 3) before printing its endpoints", v.line);
    try t.expectEqualStrings("boom\n", v.detail);
}

test "the store flag is one file, refused when given twice or empty, and absent by default" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expect((try parsed(a, &.{ "--task", "1-a" })).flags.store == null);
    try t.expectEqualStrings("s.cmd", (try parsed(a, &.{ "--task", "1-a", "--store", "s.cmd" })).flags.store.?);
    try t.expectEqualStrings("s.cmd", (try parsed(a, &.{ "--task", "1-a", "--store=s.cmd" })).flags.store.?);
    try t.expectEqualStrings("run-task-example: --store given twice", (try parsed(a, &.{ "--task", "1-a", "--store", "a", "--store", "b" })).refused);
    try t.expectEqualStrings("run-task-example: --store is empty", (try parsed(a, &.{ "--task", "1-a", "--store=" })).refused);
}

test "the first line of a pipe is read up to its line feed, whatever follows" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const fds = try std.posix.pipe();
    defer std.posix.close(fds[0]);
    {
        const w = std.fs.File{ .handle = fds[1] };
        defer w.close();
        try w.writeAll("http://127.0.0.1:1 http://127.0.0.1:2\nmore");
    }
    const got = try te.awaitLine(arena.allocator(), fds[0], 1000);
    try t.expectEqualStrings("http://127.0.0.1:1 http://127.0.0.1:2\n", got.line);
}

test "a pipe written in two pieces gives one line, and one closed before a line feed gives none" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fds = try std.posix.pipe();
    defer std.posix.close(fds[0]);
    const w = std.fs.File{ .handle = fds[1] };
    try w.writeAll("http://127.0.0.1:1 ");
    try w.writeAll("http://127.0.0.1:2\n");
    const got = try te.awaitLine(a, fds[0], 1000);
    try t.expectEqualStrings("http://127.0.0.1:1 http://127.0.0.1:2\n", got.line);
    try w.writeAll("http://127.0.0.1:3");
    w.close();
    try t.expect((try te.awaitLine(a, fds[0], 1000)) == .eof);
}

test "a pipe with nothing in it within a budget of zero gives a timeout" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const fds = try std.posix.pipe();
    defer std.posix.close(fds[0]);
    defer std.posix.close(fds[1]);
    try t.expect((try te.awaitLine(arena.allocator(), fds[0], 0)) == .timeout);
}

test "a pipe that holds more than the line's bound with no line feed gives the bound's bytes, a line with no line feed" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const fds = try std.posix.pipe();
    defer std.posix.close(fds[0]);
    defer std.posix.close(fds[1]);
    const text = [_]u8{'x'} ** (te.store_line_max + 100);
    _ = try std.posix.write(fds[1], &text);
    const got = try te.awaitLine(arena.allocator(), fds[0], 0);
    try t.expectEqualStrings(text[0..te.store_line_max], got.line);
    try t.expectError(error.NoLineFeed, te.storeArgs(arena.allocator(), got.line));
}

test "a store that exits before printing is refused by name with its status, and its folder and log exist" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try Scratch.init(a, "store_exits");
    defer tmp.done();
    try tmp.dir.makePath("tree/1-a");
    try tmp.dir.writeFile(.{ .sub_path = "tree/1-a/example.mojo", .data = "def main():\n    print(1)\n" });
    try tmp.dir.writeFile(.{ .sub_path = "tree/1-a/expected_output.txt", .data = "1\n" });
    try tmp.dir.writeFile(.{ .sub_path = "compile.cmd", .data = "true\n--\nbuild\n" });
    try tmp.dir.writeFile(.{ .sub_path = "ok.cmd", .data = "true\n" });
    try tmp.dir.writeFile(.{ .sub_path = "store.cmd", .data = "false\n" });

    const line = "src/d/1-a/example.mojo: the object store stand-in did not start: it exited (exit 1) before printing its endpoints";
    const shown = cli.run(a, tmp.dir, &.{ "tool", "run-task-example", "--tree", "tree", "--display", "src/d", "--task", "1-a", "--compile", "compile.cmd", "--run", "ok.cmd", "--store", "store.cmd", "--work", "w1", "--out", "w1.pass" });
    try t.expectEqual(@as(u8, 1), shown.code);
    try t.expectEqualStrings(line ++ "\n", shown.stdout);
    try t.expectError(error.FileNotFound, tmp.dir.access("w1.pass", .{}));
    try tmp.dir.access("w1/root/share", .{});
    try tmp.dir.access("w1/store.log", .{});

    // --expect-failure matches the same line.
    const expected = cli.run(a, tmp.dir, &.{ "tool", "run-task-example", "--tree", "tree", "--display", "src/d", "--task", "1-a", "--compile", "compile.cmd", "--run", "ok.cmd", "--store", "store.cmd", "--work", "w2", "--out", "w2.pass", "--expect-failure", line });
    try t.expectEqual(@as(u8, 0), expected.code);
    try t.expectEqualStrings("PASS (failed as expected: " ++ line ++ ")\n", try tmp.dir.readFileAlloc(a, "w2.pass", 1 << 10));
}

test "a store command that is missing or empty is refused, exit 2, and one that cannot be run is a store that did not start" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try Scratch.init(a, "store_refused");
    defer tmp.done();
    try tmp.dir.makePath("tree/1-a");
    try tmp.dir.writeFile(.{ .sub_path = "tree/1-a/example.mojo", .data = "def main():\n    print(1)\n" });
    try tmp.dir.writeFile(.{ .sub_path = "tree/1-a/expected_output.txt", .data = "1\n" });
    try tmp.dir.writeFile(.{ .sub_path = "compile.cmd", .data = "true\n--\nbuild\n" });
    try tmp.dir.writeFile(.{ .sub_path = "ok.cmd", .data = "true\n" });
    try tmp.dir.writeFile(.{ .sub_path = "blank.cmd", .data = "\n" });
    try tmp.dir.writeFile(.{ .sub_path = "absent.cmd", .data = "no_such_store\n" });
    const head = [_][]const u8{ "tool", "run-task-example", "--tree", "tree", "--display", "src/d", "--task", "1-a", "--compile", "compile.cmd", "--run", "ok.cmd", "--work", "w", "--out", "o.pass", "--store" };

    const gone = cli.run(a, tmp.dir, try std.mem.concat(a, []const u8, &.{ &head, &.{"gone.cmd"} }));
    try t.expectEqual(@as(u8, 2), gone.code);
    try t.expectEqualStrings("readme-examples: cannot read gone.cmd: FileNotFound\n", gone.stdout);
    const blank = cli.run(a, tmp.dir, try std.mem.concat(a, []const u8, &.{ &head, &.{"blank.cmd"} }));
    try t.expectEqual(@as(u8, 2), blank.code);
    try t.expectEqualStrings("readme-examples: blank.cmd is empty: it is the object store stand-in's command\n", blank.stdout);
    const absent = cli.run(a, tmp.dir, try std.mem.concat(a, []const u8, &.{ &head, &.{"absent.cmd"} }));
    try t.expectEqual(@as(u8, 1), absent.code);
    try t.expectEqualStrings("src/d/1-a/example.mojo: the object store stand-in did not start: it could not be run (FileNotFound)\n", absent.stdout);
    try t.expectError(error.FileNotFound, tmp.dir.access("o.pass", .{}));
}
