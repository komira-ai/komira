//! run-sql-task's verdicts: an example passes only when the shell exits 0
//! and prints its expected output byte for byte, a probe only when the shell
//! refuses it (exit 1) with its error text byte for byte; every other end is
//! one line naming the file a person opens, with the detail before it. And
//! the command line it refuses (cli.zig).

const std = @import("std");
const st = @import("sql_task.zig");
const cli = @import("cli.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

const D = "python/docs/sql_tasks/1-a";
const TABLE = "+---+\n| n |\n+---+\n| 1 |\n+---+\n(1 row)\n";
const REFUSAL = "Error: bind: SQL bind error: unknown table 'missing_table'\n  step bind\n";

fn exited(code: u32, stdout: []const u8, stderr: []const u8) st.Run {
    return .{ .end = .{ .exited = code }, .stdout = stdout, .stderr = stderr };
}

test "an example that exits 0 printing its expected output passes" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    try t.expect((try st.exampleVerdict(arena.allocator(), D, exited(0, TABLE, ""), TABLE)) == null);
}

test "an example whose output differs names the expected output's line, with both texts and its stderr before it" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = "+---+\n| n |\n+---+\n| 2 |\n+---+\n(1 row)\n";
    const v = (try st.exampleVerdict(a, D, exited(0, got, "a warning\n"), TABLE)).?;
    try t.expectEqualStrings(D ++ "/expected_output.txt:4: expected \"| 1 |\", printed \"| 2 |\"", v.line);
    try t.expectEqualStrings("--- " ++ D ++ "/expected_output.txt expected ---\n" ++ TABLE ++ "--- printed ---\n" ++ got ++ "--- end ---\n" ++
        "--- stderr ---\na warning\n--- end ---\n", v.detail);
    // A line past the end of either text is `missing`; a byte left out of
    // the last line feed counts too.
    try t.expectEqualStrings(D ++ "/expected_output.txt:7: expected \"\", printed missing", (try st.exampleVerdict(a, D, exited(0, TABLE[0 .. TABLE.len - 1], ""), TABLE)).?.line);
    try t.expectEqualStrings(D ++ "/expected_output.txt:7: expected \"\", printed \"(1 row)\"",(try st.exampleVerdict(a, D, exited(0, TABLE ++ "(1 row)\n", ""), TABLE)).?.line);
}

test "an example the shell refuses names example.sql, its exit status and the refusal's first line" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = (try st.exampleVerdict(a, D, exited(1, "+\n", REFUSAL), TABLE)).?;
    try t.expectEqualStrings(D ++ "/example.sql: exited 1: Error: bind: SQL bind error: unknown table 'missing_table'", v.line);
    try t.expectEqualStrings("--- stdout ---\n+\n--- end ---\n--- stderr ---\n" ++ REFUSAL ++ "--- end ---\n", v.detail);
    // Any other status, with no stderr at all.
    try t.expectEqualStrings(D ++ "/example.sql: exited 130: ", (try st.exampleVerdict(a, D, exited(130, "", ""), TABLE)).?.line);
}

test "a run killed by a signal or stopped is refused, naming its file, whatever it printed" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const killed = st.Run{ .end = .{ .signal = 11 }, .stdout = TABLE, .stderr = "no line feed" };
    const v = (try st.exampleVerdict(a, D, killed, TABLE)).?;
    try t.expectEqualStrings(D ++ "/example.sql: killed by signal 11", v.line);
    try t.expectEqualStrings("--- stdout ---\n" ++ TABLE ++ "--- end ---\n--- stderr ---\nno line feed\n--- end ---\n", v.detail);
    const stopped = st.Run{ .end = .other, .stdout = "", .stderr = REFUSAL };
    try t.expectEqualStrings(D ++ "/example.sql: stopped without exiting", (try st.exampleVerdict(a, D, stopped, TABLE)).?.line);
    try t.expectEqualStrings(D ++ "/probe_p.sql: killed by signal 11", (try st.probeVerdict(a, D, "p", killed, REFUSAL)).?.line);
    try t.expectEqualStrings(D ++ "/probe_p.sql: stopped without exiting", (try st.probeVerdict(a, D, "p", stopped, REFUSAL)).?.line);
}

test "a probe refused (exit 1) with exactly its error text passes" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    try t.expect((try st.probeVerdict(arena.allocator(), D, "p", exited(1, TABLE, REFUSAL), REFUSAL)) == null);
}

test "a probe that runs to the end is refused, saying the page, its status and the probe change with it" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const v = (try st.probeVerdict(arena.allocator(), D, "p", exited(0, TABLE, ""), REFUSAL)).?;
    try t.expectEqualStrings(D ++ "/probe_p.sql: ran to the end, but probe_p.error.txt says it fails with " ++
        "\"Error: bind: SQL bind error: unknown table 'missing_table'\": " ++
        "if komira does this now, update the page, its catalogue status and the probe", v.line);
    try t.expectEqualStrings("--- stdout ---\n" ++ TABLE ++ "--- end ---\n", v.detail);
}

test "a probe refused with other text names the error file's line, with both texts and its stdout before it" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const other = "Error: bind: another refusal\n  step bind\n";
    const v = (try st.probeVerdict(a, D, "p", exited(1, "", other), REFUSAL)).?;
    try t.expectEqualStrings(D ++ "/probe_p.error.txt:1: expected \"Error: bind: SQL bind error: unknown table 'missing_table'\", printed \"Error: bind: another refusal\"", v.line);
    try t.expectEqualStrings("--- " ++ D ++ "/probe_p.error.txt expected ---\n" ++ REFUSAL ++ "--- printed ---\n" ++ other ++ "--- end ---\n", v.detail);
    // The line after the message (step, code, position) is held too.
    const code = "Error: bind: SQL bind error: unknown table 'missing_table'\n  step bind, code X\n";
    try t.expectEqualStrings(D ++ "/probe_p.error.txt:2: expected \"  step bind\", printed \"  step bind, code X\"", (try st.probeVerdict(a, D, "p", exited(1, "", code), REFUSAL)).?.line);
}

test "a probe that exits with another status than 1 is refused, naming the status and its stderr's first line" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(D ++ "/probe_p.sql: exited 2, and a probe is refused (exit 1): komira-sql: unknown flag '-x'", (try st.probeVerdict(a, D, "p", exited(2, "", "komira-sql: unknown flag '-x'\nUsage: ...\n"), REFUSAL)).?.line);
    try t.expectEqualStrings(D ++ "/probe_p.sql: exited 130, and a probe is refused (exit 1): " ++ "Error: bind: SQL bind error: unknown table 'missing_table'", (try st.probeVerdict(a, D, "p", exited(130, "", REFUSAL), REFUSAL)).?.line);
}

test "a run passes with no verdict, or, when it must fail, with exactly the verdict it must fail with" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = st.Verdict{ .line = "L", .detail = "detail\n" };
    try t.expect(st.passes(null, null));
    try t.expect(!st.passes(null, v));
    try t.expect(st.passes("L", v));
    try t.expect(!st.passes("M", v));
    try t.expect(!st.passes("L", null));
    try t.expectEqualStrings("", try st.report(a, null, null));
    try t.expectEqualStrings("", try st.report(a, "L", v));
    try t.expectEqualStrings("detail\nL\n", try st.report(a, null, v));
    try t.expectEqualStrings("detail\nL\nrun-sql-task: it must fail with: M\n", try st.report(a, "M", v));
    try t.expectEqualStrings("run-sql-task: the run passed; it must fail with: L\n", try st.report(a, "L", null));
}

test "a task folder is one name, and a probe is a task folder and a name" {
    try t.expect(st.isName("75-join-value-falls-two-bounds"));
    for ([_][]const u8{ "", ".", "..", "a/b" }) |s| try t.expect(!st.isName(s));
    const p = st.splitProbe("1-a/pivot").?;
    try t.expectEqualStrings("1-a", p.task);
    try t.expectEqualStrings("pivot", p.name);
    for ([_][]const u8{ "1-a", "1-a/", "/p", "../p", "1-a/..", "1-a/p/q" }) |s| try t.expect(st.splitProbe(s) == null);
    try t.expectEqualStrings("a", st.firstLine("a\nb\n"));
    try t.expectEqualStrings("a", st.firstLine("a"));
    try t.expectEqualStrings("", st.firstLine(""));
}

test "run-sql-task refuses a command line it does not take, exit 2, before it reads or runs anything" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base = [_][]const u8{ "tool", "run-sql-task", "--program", "p", "--libkomira", "l", "--tree", "t", "--display", "d", "--scratch", "s", "--out", "o" };
    const cases = [_]struct { argv: []const []const u8, first: []const u8 }{
        .{ .argv = &base, .first = "readme-examples: run-sql-task takes one of --task and --probe\n" },
        .{ .argv = &(base ++ [_][]const u8{ "--task", "1-a", "--probe", "1-a/p" }), .first = "readme-examples: run-sql-task takes one of --task and --probe\n" },
        .{ .argv = &(base ++ [_][]const u8{ "--task", "1-a/b" }), .first = "readme-examples: --task 1-a/b is not a task folder's name\n" },
        .{ .argv = &(base ++ [_][]const u8{ "--probe", "1-a" }), .first = "readme-examples: --probe 1-a is not <task>/<name>\n" },
        .{ .argv = &(base ++ [_][]const u8{ "--task", "1-a", "--task", "1-b" }), .first = "readme-examples: --task given twice\n" },
        .{ .argv = &(base ++ [_][]const u8{ "--task", "1-a", "--expect-failure=" }), .first = "readme-examples: --expect-failure needs a value\n" },
        .{ .argv = &(base ++ [_][]const u8{ "--task", "1-a", "--format", "csv" }), .first = "readme-examples: unknown flag --format\n" },
        .{ .argv = &(base ++ [_][]const u8{"--task"}), .first = "readme-examples: --task needs a value\n" },
        .{ .argv = &[_][]const u8{ "tool", "run-sql-task", "--task", "1-a" }, .first = "readme-examples: --program is required\n" },
        .{ .argv = &[_][]const u8{ "tool", "run-sql-task", "--program", "p", "--libkomira", "l", "--tree", "t", "--display", "d", "--scratch", "s", "--task", "1-a" }, .first = "readme-examples: --out is required\n" },
    };
    for (cases) |c| {
        const o = cli.run(a, std.fs.cwd(), c.argv);
        try t.expectEqual(@as(u8, 2), o.code);
        try t.expect(std.mem.startsWith(u8, o.stdout, c.first));
    }
}
