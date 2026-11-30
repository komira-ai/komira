//! The common-tasks check of the sql profile (tasks.zig, task_page.zig,
//! sql_statements.zig): a tree whose pages show the two shared files and the
//! steps, and each refusal of them, of the statement rules and of a missing
//! shared file, word for word.

const std = @import("std");
const tasks = @import("tasks.zig");
const include = @import("include.zig");
const profiles = @import("profiles.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

const W = "{\"status\": \"works\"}";
const P = "{\"status\": \"partial\"}";
const NS_SQL = "{\"status\": \"not-shown\", \"reason\": \"no SQL example yet\"}";
const NS_PY = "{\"status\": \"not-shown\", \"reason\": \"no Python example yet\"}";
const NS_TS = "{\"status\": \"not-shown\", \"reason\": \"no TypeScript example yet\"}";
const NS_MOJO = "{\"status\": \"not-shown\", \"reason\": \"no Mojo example yet\"}";

fn forms(comptime sql_form: []const u8, comptime py: []const u8) []const u8 {
    return "\"forms\": {\"sql\": " ++ sql_form ++ ", \"python\": " ++ py ++ ", \"typescript\": " ++ NS_TS ++ ", \"mojo\": " ++ NS_MOJO ++ "}";
}

fn row(comptime rank: []const u8, comptime slug: []const u8, comptime question: []const u8, comptime status: []const u8, comptime f: []const u8) []const u8 {
    return "{\"rank\": " ++ rank ++ ", \"slug\": \"" ++ slug ++ "\", \"category\": \"Read\", \"question\": \"" ++ question ++ "\", \"status\": \"" ++ status ++ "\", " ++ f ++ "}";
}

const GAP3 = "{\"rank\": 3, \"slug\": \"read-excel\", \"category\": \"Read\", \"question\": \"How do I read Excel?\", \"status\": \"gap\", \"issues\": [\"komira-ai/komira#7\"]}";
const Q1 = "How do I read a CSV file?";
const Q2 = "How do I write a CSV file?";
const R2 = row("2", "write-csv", Q2, "partial", forms(NS_SQL, P));

fn catalogue(comptime r1: []const u8) []const u8 {
    return "[\n  " ++ r1 ++ ",\n  " ++ R2 ++ ",\n  " ++ GAP3 ++ "\n]";
}

/// Rank 1 works in SQL; rank 1 partial in SQL.
const CAT_WORKS = catalogue(row("1", "read-csv-file", Q1, "works", forms(W, W)));
const CAT_PARTIAL = catalogue(row("1", "read-csv-file", Q1, "partial", forms(P, NS_PY)));

const RUN_PY = "import komira\nprint(1)\n";
const RUN_TS = "import { Session } from \"@komira-ai/komira\";\nconsole.log(1);\n";

const SHARED = [_]tasks.File{
    .{ .name = "run_sql.py", .data = RUN_PY },
    .{ .name = "run_sql.ts", .data = RUN_TS },
};

// Line 5 is the include of example.sql, 12 that of the output, 17 to 21 the
// steps, 23 the include of run_sql.py (24 its fence) and 29 that of run_sql.ts.
const HEAD = "# How do I read a CSV file?\n\nAnswer.\n\n<!-- include example.sql -->\n```sql\nSELECT 1;\n```\n\nOutput:\n\n<!-- include expected_output.txt -->\n```text\n1\n```\n\n";
const SHOW_PY = "<!-- include run_sql.py -->\n```python\nimport komira\nprint(1)\n```\n";
const SHOW_TS = "<!-- include run_sql.ts -->\n```typescript\nimport { Session } from \"@komira-ai/komira\";\nconsole.log(1);\n```\n";
const GOOD = HEAD ++ profiles.SQL_STEPS ++ "\n" ++ SHOW_PY ++ "\n" ++ SHOW_TS;

const PAGE = "d/1-read-csv-file/page.md";
const HINT = "; " ++ include.TASK_FILL_HINT;

fn sql() *const profiles.Profile {
    return profiles.named("sql").?;
}

/// The directory of rank 1 holding the example `example` and the page `page`.
fn directory(a: std.mem.Allocator, example: []const u8, page: []const u8, extra: []const tasks.File) !tasks.Task {
    const base = [_]tasks.File{
        .{ .name = "example.sql", .data = example },
        .{ .name = "expected_output.txt", .data = "1\n" },
        .{ .name = "page.md", .data = page },
    };
    return .{ .name = "1-read-csv-file", .files = try std.mem.concat(a, tasks.File, &.{ &base, extra }) };
}

fn refusalsOf(a: std.mem.Allocator, cat: []const u8, task: tasks.Task, shared: []const tasks.File) ![]const []const u8 {
    const r = try tasks.check(a, sql(), "d", "c.json", cat, &.{task}, shared);
    return r.refusals;
}

fn expectPageRefused(page: []const u8, want: []const []const u8) !void {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try refusalsOf(a, CAT_WORKS, try directory(a, "SELECT 1;\n", page, &.{}), &SHARED);
    if (got.len != want.len) {
        for (got) |g| std.debug.print("refusal: {s}\n", .{g});
    }
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "a sql tree whose page shows the example, its output, the steps and both shared files passes, and the report names the sql form" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try tasks.check(a, sql(), "d", "c.json", CAT_WORKS, &.{try directory(a, "SELECT 1;\n", GOOD, &.{})}, &SHARED);
    try t.expectEqual(@as(usize, 0), r.refusals.len);
    try t.expectEqualStrings("1-read-csv-file works\n" ++
        "rank 1 read-csv-file: sql works, python works, typescript not-shown, mojo not-shown\n" ++
        "rank 2 write-csv: sql not-shown, python partial, typescript not-shown, mojo not-shown\n" ++
        "sql: works 1, partial 0, not-shown 1, no-tab 0\n" ++
        "python: works 1, partial 1, not-shown 0, no-tab 0\n" ++
        "typescript: works 0, partial 0, not-shown 2, no-tab 0\n" ++
        "mojo: works 0, partial 0, not-shown 2, no-tab 0\n", r.report);
}

test "the sql tree is python/docs/sql_tasks, and the shared files and steps are the design's" {
    try t.expectEqualStrings("python/docs/sql_tasks", sql().tree.?);
    try t.expectEqual(@as(usize, 2), sql().shared.len);
    try t.expectEqualStrings("run_sql.py", sql().shared[0].name);
    try t.expectEqualStrings("python", sql().shared[0].word);
    try t.expectEqualStrings("run_sql.ts", sql().shared[1].name);
    try t.expectEqualStrings("typescript", sql().shared[1].word);
    try t.expect(sql().statements);
    const steps = sql().steps.?;
    try t.expect(std.mem.startsWith(u8, steps, "To run the statements:\n\n1. Save them as `example.sql` in an empty folder.\n2. Python: run `pip install komira`, "));
    try t.expect(std.mem.endsWith(u8, steps, "and run `node run_sql.ts` there.\n"));
    try t.expectEqual(@as(usize, 5), std.mem.count(u8, steps, "\n"));
}

test "a page whose run_sql.py or run_sql.ts fence differs from the file by one byte is stale, naming its line" {
    const py = HEAD ++ profiles.SQL_STEPS ++ "\n<!-- include run_sql.py -->\n```python\nimport komira\nprint(2)\n```\n\n" ++ SHOW_TS;
    try expectPageRefused(py, &.{"d/1-read-csv-file/page.md:26: include run_sql.py is stale: this line is not line 2 of d/1-read-csv-file/run_sql.py" ++ HINT});
    const ts = HEAD ++ profiles.SQL_STEPS ++ "\n" ++ SHOW_PY ++ "\n<!-- include run_sql.ts -->\n```typescript\nimport { Session } from \"@komira-ai/komira\";\nconsole.log(2);\n```\n";
    try expectPageRefused(ts, &.{"d/1-read-csv-file/page.md:32: include run_sql.ts is stale: this line is not line 2 of d/1-read-csv-file/run_sql.ts" ++ HINT});
}

test "a page without the include of run_sql.py or run_sql.ts is refused, naming the file" {
    try expectPageRefused(HEAD ++ profiles.SQL_STEPS ++ "\n" ++ SHOW_PY, &.{
        PAGE ++ ": run_sql.ts is a file every task page shows and no <!-- include run_sql.ts --> shows it",
    });
    try expectPageRefused(HEAD ++ profiles.SQL_STEPS ++ "\n" ++ SHOW_TS, &.{
        PAGE ++ ": run_sql.py is a file every task page shows and no <!-- include run_sql.py --> shows it",
    });
}

test "a shared file is shown in its own fence word" {
    const page = HEAD ++ profiles.SQL_STEPS ++ "\n" ++ SHOW_PY ++ "\n<!-- include run_sql.ts -->\n```python\nimport { Session } from \"@komira-ai/komira\";\nconsole.log(1);\n```\n";
    try expectPageRefused(page, &.{"d/1-read-csv-file/page.md:30: include run_sql.ts is shown in a ```python fence; a .ts file is shown in ```typescript"});
}

test "a tree checked without its shared files is refused at each include of them" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try refusalsOf(a, CAT_WORKS, try directory(a, "SELECT 1;\n", GOOD, &.{}), &.{});
    try t.expectEqual(@as(usize, 2), got.len);
    try t.expectEqualStrings("d/1-read-csv-file/page.md:23: include run_sql.py: the task directory has no run_sql.py", got[0]);
    try t.expectEqualStrings("d/1-read-csv-file/page.md:29: include run_sql.ts: the task directory has no run_sql.ts", got[1]);
}

const NOT_HELD = PAGE ++ ": the page does not hold the steps every sql page shows, word for word (profiles.zig)";
const TWICE = PAGE ++ ": the page holds the steps every sql page shows more than once";

/// The page whose steps are `steps`, between the head and the two shared files.
fn withSteps(a: std.mem.Allocator, steps: []const u8) ![]const u8 {
    return std.mem.concat(a, u8, &.{ HEAD, steps, "\n", SHOW_PY, "\n", SHOW_TS });
}

test "a page that changes one byte of the steps, drops them or breaks them with a line is refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const steps = profiles.SQL_STEPS;
    // One word of step 1.
    try expectPageRefused(try withSteps(a, try std.mem.replaceOwned(u8, a, steps, "in an empty folder", "in an empty directory")), &.{NOT_HELD});
    // One byte: the last full stop.
    try expectPageRefused(try withSteps(a, try std.mem.replaceOwned(u8, a, steps, "run_sql.ts` there.", "run_sql.ts` there")), &.{NOT_HELD});
    // No steps at all.
    try expectPageRefused(try withSteps(a, ""), &.{NOT_HELD});
    // A line between two of its lines.
    const first = std.mem.indexOf(u8, steps, "2. Python").?;
    try expectPageRefused(try withSteps(a, try std.mem.concat(a, u8, &.{ steps[0..first], "\n", steps[first..] })), &.{NOT_HELD});
    // Part of a line: the steps are whole lines.
    try expectPageRefused(try withSteps(a, try std.mem.concat(a, u8, &.{ " ", steps })), &.{NOT_HELD});
}

test "a page that holds the steps twice is refused" {
    try expectPageRefused(HEAD ++ profiles.SQL_STEPS ++ "\n" ++ profiles.SQL_STEPS ++ "\n" ++ SHOW_PY ++ "\n" ++ SHOW_TS, &.{TWICE});
}

test "a page may hold prose around the steps" {
    try expectPageRefused(HEAD ++ "Before.\n\n" ++ profiles.SQL_STEPS ++ "\nAfter.\n\n" ++ SHOW_PY ++ "\n" ++ SHOW_TS, &.{});
}

const EXAMPLE_FILE = "d/1-read-csv-file/example.sql";

/// The page of a directory whose example is `example` (the page shows it).
fn pageFor(a: std.mem.Allocator, example: []const u8) ![]const u8 {
    const body = try std.mem.concat(a, u8, &.{ "# How do I read a CSV file?\n\nAnswer.\n\n<!-- include example.sql -->\n```sql\n", example, "```\n\nOutput:\n\n<!-- include expected_output.txt -->\n```text\n1\n```\n\n", profiles.SQL_STEPS, "\n", SHOW_PY, "\n", SHOW_TS });
    return body;
}

test "an example.sql that breaks a statement rule is refused, naming the file and line, word for word" {
    const cases = [_]struct { example: []const u8, want: []const u8 }{
        .{ .example = "SELECT 1\n", .want = EXAMPLE_FILE ++ ":1: the last line is not a line ended by ; and a line feed: a SQL example ends each statement with ; at the end of a line, and the file with a line feed" },
        .{ .example = "SELECT 'a\nb';\n", .want = EXAMPLE_FILE ++ ":1: a string literal that spans lines: a SQL example keeps each string on one line" },
        .{ .example = "SELECT 1 AS \"a\nb\";\n", .want = EXAMPLE_FILE ++ ":1: a quoted name that spans lines: a SQL example keeps each name on one line" },
        .{ .example = "SELECT 1;\n/* note */\nSELECT 2;\n", .want = EXAMPLE_FILE ++ ":2: a /* */ comment: a SQL example uses -- comments" },
        .{ .example = "-- note;\nSELECT 1;\n", .want = EXAMPLE_FILE ++ ":1: a -- comment that ends its line with ;: a SQL example does not end a comment with ;" },
        .{ .example = "SELECT 1 -- note;\n;\n", .want = EXAMPLE_FILE ++ ":1: a -- comment that ends its line with ;: a SQL example does not end a comment with ;" },
    };
    for (cases) |c| {
        var arena = Arena.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const got = try refusalsOf(a, CAT_WORKS, try directory(a, c.example, try pageFor(a, c.example), &.{}), &SHARED);
        if (got.len != 1) {
            for (got) |g| std.debug.print("refusal: {s}\n", .{g});
        }
        try t.expectEqual(@as(usize, 1), got.len);
        try t.expectEqualStrings(c.want, got[0]);
    }
}

test "a statement that has a semicolon or comment marker inside a string or a quoted name passes" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const example = "SELECT 'a;' AS \"-- x;\", '/* y */' AS z;\n-- done\nSELECT 2;\n";
    const got = try refusalsOf(a, CAT_WORKS, try directory(a, example, try pageFor(a, example), &.{}), &SHARED);
    try t.expectEqual(@as(usize, 0), got.len);
}

test "a probe_<name>.sql is held to the statement rules as example.sql is" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const extra = [_]tasks.File{
        .{ .name = "probe_native.error.txt", .data = "Parse: no\n" },
        .{ .name = "probe_native.sql", .data = "/* c */\nSELECT 1;\n" },
    };
    const got = try refusalsOf(a, CAT_PARTIAL, try directory(a, "SELECT 1;\n", GOOD, &extra), &SHARED);
    try t.expectEqual(@as(usize, 1), got.len);
    try t.expectEqualStrings("d/1-read-csv-file/probe_native.sql:1: a /* */ comment: a SQL example uses -- comments", got[0]);
    // The same probe in a statement-clean file passes.
    const clean = [_]tasks.File{
        .{ .name = "probe_native.error.txt", .data = "Parse: no\n" },
        .{ .name = "probe_native.sql", .data = "-- c\nSELECT 1;\n" },
    };
    const ok = try refusalsOf(a, CAT_PARTIAL, try directory(a, "SELECT 1;\n", GOOD, &clean), &SHARED);
    try t.expectEqual(@as(usize, 0), ok.len);
}

test "a profile other than sql has no shared file, steps or statement rules" {
    for (profiles.PROFILES) |p| {
        if (std.mem.eql(u8, p.name, "sql")) continue;
        try t.expectEqual(@as(usize, 0), p.shared.len);
        try t.expectEqual(@as(?[]const u8, null), p.steps);
        try t.expect(!p.statements);
    }
}
