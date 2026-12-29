//! The rules of a task page (task_page.zig), each refusal word for word with
//! its line: the title, the link to every file every page shows (the
//! example, expected_output.txt and the profile's shared files, by their
//! links), a link in code or a code span that names nothing, fences of a
//! code word without `ignore (<reason>)`, near-miss fence words, a text fence
//! right after code, the sql steps held once, and the order of the refusals,
//! for the python, the typescript and the sql profile.

const std = @import("std");
const page = @import("task_page.zig");
const profiles = @import("profiles.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

const Q = "How do I a?";
const EXAMPLE = "import komira\nprint(1)\n";
const EXPECTED = "1\n";
const TS_EXAMPLE = "import { Session } from \"@komira-ai/komira\";\nconsole.log(1);\n";

const FILES = [_]page.File{
    .{ .name = "example.py", .data = EXAMPLE },
    .{ .name = "expected_output.txt", .data = EXPECTED },
    .{ .name = "page.md", .data = "" },
};

const TS_FILES = [_]page.File{
    .{ .name = "example.ts", .data = TS_EXAMPLE },
    .{ .name = "expected_output.txt", .data = EXPECTED },
    .{ .name = "page.md", .data = "" },
};

// Lines 1 to 4; line 5 links both files; a fence after a blank line is on line 7.
const HEAD = "# How do I a?\n\nAnswer.\n\n";
const LINKS = "The program is [example.py](example.py); it prints [expected_output.txt](expected_output.txt).\n";
const GOOD = HEAD ++ LINKS;
const TS_LINKS = "The program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt).\n";
const TS_GOOD = HEAD ++ TS_LINKS;

const UNRUN_TAIL = " fence on a task page: no run backs it, so link the file that is run, or write `ignore (<reason>)` after its word";
const TYPED = "a ```text fence right after code shows output no run printed: link the file the run compares instead, as [expected_output.txt](expected_output.txt)";
const NO_EXAMPLE_PY = "p.md: example.py is a file every task page shows and no link [example.py](example.py) names it";
const NO_EXAMPLE_TS = "p.md: example.ts is a file every task page shows and no link [example.ts](example.ts) names it";
const NO_EXPECTED = "p.md: expected_output.txt is a file every task page shows and no link [expected_output.txt](expected_output.txt) names it";

fn python() *const profiles.Profile {
    return profiles.named("python").?;
}

fn typescript() *const profiles.Profile {
    return profiles.named("typescript").?;
}

fn refusals(a: std.mem.Allocator, profile: *const profiles.Profile, text: []const u8, files: []const page.File) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    try page.check(a, profile, &out, "p.md", Q, text, files);
    return out.items;
}

fn expectRefusalsFor(profile: *const profiles.Profile, text: []const u8, files: []const page.File, want: []const []const u8) !void {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const got = try refusals(arena.allocator(), profile, text, files);
    if (got.len != want.len) {
        for (got) |g| std.debug.print("refusal: {s}\n", .{g});
    }
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

fn expectRefusals(text: []const u8, files: []const page.File, want: []const []const u8) !void {
    try expectRefusalsFor(python(), text, files, want);
}

fn expectOne(text: []const u8, want: []const u8) !void {
    try expectRefusals(text, &FILES, &.{want});
}

fn expectOneTs(text: []const u8, want: []const u8) !void {
    try expectRefusalsFor(typescript(), text, &TS_FILES, &.{want});
}

test "a python page that links its files, and marks the fence it does not run with ignore, passes" {
    try expectRefusals(GOOD, &FILES, &.{});
    try expectRefusals(GOOD ++ "\n```python ignore (needs a Postgres server, which the check does not have)\nimport psycopg\n```\n", &FILES, &.{});
    // The two links in paragraphs of their own, CRLF line ends and a text fence after prose change nothing.
    try expectRefusals(HEAD ++ "See [example.py](example.py).\n\nIt prints [expected_output.txt](expected_output.txt).\n\nA table:\n\n```text\na | b\n```\n", &FILES, &.{});
    try expectRefusals("# How do I a?\r\n\r\nSee [example.py](example.py) and [expected_output.txt](expected_output.txt).\r\n", &FILES, &.{});
}

test "a page whose first line is not the question is refused, and an empty page names every missing link too" {
    try expectOne("# A\n\n" ++ LINKS, "p.md:1: the first line is not \"# How do I a?\"");
    try expectRefusals("", &FILES, &.{
        "p.md:1: the first line is not \"# How do I a?\"",
        NO_EXAMPLE_PY,
        NO_EXPECTED,
    });
}

test "a page names each file it does not link; a link in a code fence or a code span is none" {
    try expectOne(HEAD ++ "The program is [example.py](example.py).\n", NO_EXPECTED);
    try expectOne(HEAD ++ "It prints [expected_output.txt](expected_output.txt).\n", NO_EXAMPLE_PY);
    try expectOne(HEAD ++ "Run `[example.py](example.py)`; it prints [expected_output.txt](expected_output.txt).\n", NO_EXAMPLE_PY);
    try expectOne(HEAD ++ "It prints [expected_output.txt](expected_output.txt).\n\n```text\n[example.py](example.py)\n```\n", NO_EXAMPLE_PY);
    // A link to the file by another path is not a link to the directory's file.
    try expectOne(HEAD ++ "[example.py](./example.py) prints [expected_output.txt](expected_output.txt).\n", NO_EXAMPLE_PY);
    // Links to another page, or a link in a code span, name no file of the directory.
    try expectRefusals(HEAD ++ "See [a](../2-b/page.md), [b](./example.py) and `[c](example.py)`.\n", &FILES, &.{ NO_EXAMPLE_PY, NO_EXPECTED });
}

test "a code fence without ignore is refused for each profile's word, on a python page and on a typescript page" {
    const words = [_][]const u8{ "sql", "python", "typescript", "mojo" };
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (words) |w| {
        const want = try std.fmt.allocPrint(a, "p.md:7: a ```{s}{s}", .{ w, UNRUN_TAIL });
        try expectOne(try std.fmt.allocPrint(a, "{s}\n```{s}\nx\n```\n", .{ GOOD, w }), want);
        try expectOneTs(try std.fmt.allocPrint(a, "{s}\n```{s}\nx\n```\n", .{ TS_GOOD, w }), want);
        // With a reason, the same fence stands.
        try expectRefusals(try std.fmt.allocPrint(a, "{s}\n```{s} ignore (shown, not run)\nx\n```\n", .{ GOOD, w }), &FILES, &.{});
        try expectRefusalsFor(typescript(), try std.fmt.allocPrint(a, "{s}\n```{s} ignore (shown, not run)\nx\n```\n", .{ TS_GOOD, w }), &TS_FILES, &.{});
    }
}

test "an ignore with no reason in parentheses, or one that never closes, is no ignore" {
    try expectOne(GOOD ++ "\n```python ignore\nimport psycopg\n```\n", "p.md:7: a ```python ignore" ++ UNRUN_TAIL);
    try expectOne(GOOD ++ "\n```python ignore (no close\nimport psycopg\n```\n", "p.md:7: a ```python ignore (no close" ++ UNRUN_TAIL);
}

test "a near miss of a profile's fence word is refused by name, naming the word to write, on any task page" {
    const cases = [_]struct { word: []const u8, use: []const u8 }{
        .{ .word = "ts", .use = "typescript" },
        .{ .word = "SQL", .use = "sql" },
        .{ .word = "py", .use = "python" },
        .{ .word = "Mojo", .use = "mojo" },
    };
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (cases) |k| {
        const want = try std.fmt.allocPrint(a, "p.md:7: a ```{s} fence: write ```{s}", .{ k.word, k.use });
        try expectOneTs(try std.fmt.allocPrint(a, "{s}\n```{s}\nx\n```\n", .{ TS_GOOD, k.word }), want);
        try expectOne(try std.fmt.allocPrint(a, "{s}\n```{s}\nx\n```\n", .{ GOOD, k.word }), want);
        // The word alone is named, whatever follows it on the info line.
        try expectOne(try std.fmt.allocPrint(a, "{s}\n```{s} title=\"x\"\nx\n```\n", .{ GOOD, k.word }), want);
    }
}

test "a text fence right after code is refused; one after prose, after an unlabelled fence or after another text fence passes" {
    // After a code fence marked ignore, with only a blank line between.
    try expectOne(GOOD ++ "\n```python ignore (needs a server)\nSELECT 1\n```\n\n```text\n1\n```\n", "p.md:11: " ++ TYPED);
    // With no blank line, and after another profile's word.
    try expectOne(GOOD ++ "\n```sql ignore (shown, not run)\nSELECT 1\n```\n```text\n1\n```\n", "p.md:10: " ++ TYPED);
    // After prose, after an unlabelled fence, after a text fence: the page's own.
    try expectRefusals(GOOD ++ "\nA table:\n\n```text\na | b\n```\n", &FILES, &.{});
    try expectRefusals(GOOD ++ "\n```\nplain\n```\n```text\na\n```\n", &FILES, &.{});
    try expectRefusals(GOOD ++ "\n```text\na\n```\n\n```text\nb\n```\n", &FILES, &.{});
    // Code, then prose, then text: prose lies between.
    try expectRefusals(GOOD ++ "\n```python ignore (needs a server)\nx\n```\n\nPrints:\n\n```text\n1\n```\n", &FILES, &.{});
}

test "refusals come in page order, those with no line last in the order of the files" {
    const swapped = [_]page.File{ FILES[1], FILES[0], FILES[2] };
    try expectRefusalsFor(python(), "# A\n\nAnswer.\n\n\n```python\nx\n```\n\n```py\ny\n```\n", &swapped, &.{
        "p.md:1: the first line is not \"# How do I a?\"",
        "p.md:6: a ```python" ++ UNRUN_TAIL,
        "p.md:10: a ```py fence: write ```python",
        NO_EXPECTED,
        NO_EXAMPLE_PY,
    });
}

test "a probe of the directory may be linked, and need not be; a subdirectory is not required" {
    const files = FILES ++ [_]page.File{ .{ .name = "probe_x.py", .data = "import komira\n" }, .{ .name = "probe_x.error.txt", .data = "ValueError: no\n" } };
    try expectRefusals(GOOD, &files, &.{});
    try expectRefusals(GOOD ++ "\nThe probe is [probe_x.py](probe_x.py).\n", &files, &.{});
    const with_dir = [_]page.File{ .{ .name = "example.py", .data = null }, FILES[1], .{ .name = "sub", .data = null } };
    try expectRefusals(HEAD ++ "It prints [expected_output.txt](expected_output.txt).\n", &with_dir, &.{});
}

test "an sql page links its two shared files by their links, and an old-form link does not count" {
    const sql = profiles.named("sql").?;
    const files = [_]page.File{
        .{ .name = "example.sql", .data = "SELECT 1;\n" },
        .{ .name = "expected_output.txt", .data = EXPECTED },
        .{ .name = "page.md", .data = "" },
        .{ .name = "run_sql.py", .data = EXAMPLE },
        .{ .name = "run_sql.ts", .data = TS_EXAMPLE },
    };
    const head = HEAD ++ "The statements are [example.sql](example.sql); they print [expected_output.txt](expected_output.txt).\n\n";
    const steps_missing = "p.md: the page does not hold the steps every sql page shows, word for word (profiles.zig)";
    // The steps link every file by its link: the page that holds them passes.
    try expectRefusalsFor(sql, head ++ profiles.SQL_STEPS, &files, &.{});
    // Held twice is refused.
    try expectRefusalsFor(sql, head ++ profiles.SQL_STEPS ++ "\n" ++ profiles.SQL_STEPS, &files, &.{
        "p.md: the page holds the steps every sql page shows more than once",
    });
    // The shared files linked by their links, without the steps.
    try expectRefusalsFor(sql, head ++ "[run_sql.py](../run_sql.py) and [run_sql.ts](../../../../node/docs/run_sql.ts).\n", &files, &.{steps_missing});
    // The old form `../run_sql.ts` names nothing.
    try expectRefusalsFor(sql, head ++ "[run_sql.py](../run_sql.py) and [run_sql.ts](../run_sql.ts).\n", &files, &.{
        "p.md: run_sql.ts is a file every task page shows and no link [run_sql.ts](../../../../node/docs/run_sql.ts) names it",
        steps_missing,
    });
    // A page that links neither shared file names both, in the order of the files.
    try expectRefusalsFor(sql, head, &files, &.{
        "p.md: run_sql.py is a file every task page shows and no link [run_sql.py](../run_sql.py) names it",
        "p.md: run_sql.ts is a file every task page shows and no link [run_sql.ts](../../../../node/docs/run_sql.ts) names it",
        steps_missing,
    });
}

// ---- the typescript profile ---------------------------------------------------

test "a typescript page that links example.ts and expected_output.txt passes, with its probes or without" {
    try expectRefusalsFor(typescript(), TS_GOOD, &TS_FILES, &.{});
    try expectRefusalsFor(typescript(), TS_GOOD ++ "\n## Notes\n\n- A note.\n", &TS_FILES, &.{});
    const files = TS_FILES ++ [_]page.File{ .{ .name = "probe_x.ts", .data = "export {};\n" }, .{ .name = "probe_x.error.txt", .data = "Error: no\n" } };
    try expectRefusalsFor(typescript(), TS_GOOD, &files, &.{});
    try expectRefusalsFor(typescript(), TS_GOOD ++ "\nThe probe is [probe_x.ts](probe_x.ts).\n", &files, &.{});
}

test "a typescript page that links one of its files is refused, naming the other and the link to write" {
    try expectOneTs(HEAD ++ "The program is [example.ts](example.ts).\n", NO_EXPECTED);
    try expectOneTs(HEAD ++ "It prints [expected_output.txt](expected_output.txt).\n", NO_EXAMPLE_TS);
    // A link to example.py names nothing on a typescript page.
    try expectOneTs(HEAD ++ "[example.py](example.py) prints [expected_output.txt](expected_output.txt).\n", NO_EXAMPLE_TS);
}

test "a typescript page refuses a text fence right after its code fence" {
    try expectOneTs(TS_GOOD ++ "\n```typescript ignore (shown, not run)\nconst x = 1;\n```\n\n```text\n1\n```\n", "p.md:11: " ++ TYPED);
}
