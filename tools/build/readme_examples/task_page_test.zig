//! The rules of a task page (task_page.zig, the task rows of include.zig):
//! includes, fences that show no file, near-miss fence words, the title, and
//! a page that links its files instead of including them, each refusal word
//! for word with its line, for the python and the typescript profile (and the
//! sql profile's shared files, which such a page links beside its directory).

const std = @import("std");
const page = @import("task_page.zig");
const include = @import("include.zig");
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

// Line 5 is the first marker, line 6 its fence; line 11 the second, 12 its fence.
const HEAD = "# How do I a?\n\nAnswer.\n\n";
const SHOW_EXAMPLE = "<!-- include example.py -->\n```python\nimport komira\nprint(1)\n```\n";
const SHOW_EXPECTED = "<!-- include expected_output.txt -->\n```text\n1\n```\n";
const GOOD = HEAD ++ SHOW_EXAMPLE ++ "\n" ++ SHOW_EXPECTED;

const TS_SHOW_EXAMPLE = "<!-- include example.ts -->\n```typescript\nimport { Session } from \"@komira-ai/komira\";\nconsole.log(1);\n```\n";
const TS_GOOD = HEAD ++ TS_SHOW_EXAMPLE ++ "\n" ++ SHOW_EXPECTED;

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

test "a page that includes both files, each in its fence, passes" {
    try expectRefusals(GOOD, &FILES, &.{});
    // Prose between the code and its output, and CRLF line ends, change nothing.
    try expectRefusals(HEAD ++ SHOW_EXAMPLE ++ "\nPrints:\n\n" ++ SHOW_EXPECTED, &FILES, &.{});
    try expectRefusals("# How do I a?\r\n\r\n<!-- include example.py -->\r\n```python\r\nimport komira\r\nprint(1)\r\n```\r\n<!-- include expected_output.txt -->\r\n```text\r\n1\r\n```\r\n", &FILES, &.{});
}

const HINT = "; " ++ include.TASK_FILL_HINT;
const NOT_A_FILE = " a task page shows <name>.py or <name>.txt, a file beside it named alone";
const PYTHON_UNSHOWN = "a ```python fence that shows no file: put <!-- include <file> --> or <!-- not-tested: <reason> --> on the line before it";
const TS_UNSHOWN = "a ```typescript fence that shows no file: put <!-- include <file> --> or <!-- not-tested: <reason> --> on the line before it";
const SQL_UNSHOWN = "a ```sql fence that shows no file: put <!-- include <file> --> or <!-- not-tested: <reason> --> on the line before it";
const TYPED = "a ```text fence right after code shows output no run printed: include its file, or put <!-- not-tested: <reason> --> on the line before it";

test "a page whose first line is not the question is refused" {
    try expectOne("# A\n\n" ++ SHOW_EXAMPLE ++ SHOW_EXPECTED, "p.md:1: the first line is not \"# How do I a?\"");
    try expectRefusals("", &FILES, &.{
        "p.md:1: the first line is not \"# How do I a?\"",
        "p.md: example.py is a file every task page shows and no <!-- include example.py --> shows it",
        "p.md: expected_output.txt is a file every task page shows and no <!-- include expected_output.txt --> shows it",
    });
}

test "an include whose fence differs from the file by one byte is stale, naming the first differing line" {
    try expectOne(HEAD ++ "<!-- include example.py -->\n```python\nimport komira\nprint(2)\n```\n\n" ++ SHOW_EXPECTED, "p.md:8: include example.py is stale: this line is not line 2 of example.py" ++ HINT);
    try expectOne(HEAD ++ SHOW_EXAMPLE ++ "\n<!-- include expected_output.txt -->\n```text\n1\n2\n```\n", "p.md:14: include expected_output.txt is stale: this line is not line 2 of expected_output.txt" ++ HINT);
    // An empty fence against a file of one line: stale at its closing fence.
    try expectOne(HEAD ++ SHOW_EXAMPLE ++ "\n<!-- include expected_output.txt -->\n```text\n```\n", "p.md:13: include expected_output.txt is stale: this line is not line 1 of expected_output.txt" ++ HINT);
}

test "a file without a final line feed may not be shown" {
    const files = [_]page.File{ .{ .name = "example.py", .data = "import komira\nprint(1)" }, FILES[1] };
    try expectRefusals(GOOD, &files, &.{"p.md:5: include example.py: example.py does not end in a line feed"});
}

test "an include in a fence of another word is refused, naming the word its extension needs" {
    try expectOne(HEAD ++ "<!-- include example.py -->\n```py\nimport komira\nprint(1)\n```\n\n" ++ SHOW_EXPECTED, "p.md:6: include example.py is shown in a ```py fence; a .py file is shown in ```python");
    try expectOne(HEAD ++ SHOW_EXAMPLE ++ "\n<!-- include expected_output.txt -->\n```output\n1\n```\n", "p.md:12: include expected_output.txt is shown in a ```output fence; a .txt file is shown in ```text");
}

test "an include of a path, a missing file, a directory or another extension is refused" {
    const extra = FILES ++ [_]page.File{ .{ .name = "data.csv", .data = "a\n" }, .{ .name = "sub", .data = null } };
    const cases = [_]struct { marker: []const u8, want: []const u8 }{
        .{ .marker = "<!-- include ../example.py -->", .want = "p.md:16: include \"../example.py\":" ++ NOT_A_FILE },
        .{ .marker = "<!-- include /etc/example.py -->", .want = "p.md:16: include \"/etc/example.py\":" ++ NOT_A_FILE },
        .{ .marker = "<!-- include .. -->", .want = "p.md:16: include \"..\":" ++ NOT_A_FILE },
        .{ .marker = "<!-- include  -->", .want = "p.md:16: include \"\":" ++ NOT_A_FILE },
        .{ .marker = "<!-- include gone.py -->", .want = "p.md:16: include gone.py: the task directory has no gone.py" },
        .{ .marker = "<!-- include sub -->", .want = "p.md:16: include \"sub\":" ++ NOT_A_FILE },
        .{ .marker = "<!-- include data.csv -->", .want = "p.md:16: include \"data.csv\":" ++ NOT_A_FILE },
    };
    inline for (cases) |k| {
        try expectRefusals(GOOD ++ "\n" ++ k.marker ++ "\n```python\nx\n```\n", &extra, &.{k.want});
    }
}

test "an include before an indented fence, a file shown twice, or a fence left open, is refused" {
    try expectRefusals(GOOD ++ "\n<!-- include example.py -->\n  ```python\n  import komira\n  ```\n", &FILES, &.{
        "p.md:16: include example.py: line 5 shows it already; each file is shown once",
        "p.md:17: include example.py: the fence after it does not start its line",
    });
    try expectOne(HEAD ++ SHOW_EXAMPLE ++ "\n<!-- include expected_output.txt -->\n```text\n1\n", "p.md:12: include expected_output.txt: the fence is never closed");
}

test "an included file with a carriage return is refused" {
    const files = [_]page.File{ FILES[0], .{ .name = "expected_output.txt", .data = "1\r\n" } };
    try expectRefusals(GOOD, &files, &.{"p.md:11: include expected_output.txt: expected_output.txt holds a carriage return"});
}

test "a marker that is not alone on its line, or not at its start, is no marker, and is named" {
    try expectRefusals(HEAD ++ " <!-- include example.py -->\n```python\nimport komira\nprint(1)\n```\n\n" ++ SHOW_EXPECTED, &FILES, &.{
        "p.md:5: `<!-- include example.py -->` is not a marker: an include is the whole line `<!-- include <file> -->` and a reason the whole line `<!-- not-tested: <reason> -->`, each at the start of its line",
        "p.md:6: " ++ PYTHON_UNSHOWN,
        "p.md: example.py is a file every task page shows and no <!-- include example.py --> shows it",
    });
    // A blank line between the marker and the fence breaks the pair too.
    try expectRefusals(HEAD ++ "<!-- include example.py -->\n\n```python\nimport komira\nprint(1)\n```\n\n" ++ SHOW_EXPECTED, &FILES, &.{
        "p.md:5: the include of example.py is not on the line just before a fence",
        "p.md:7: " ++ PYTHON_UNSHOWN,
        "p.md: example.py is a file every task page shows and no <!-- include example.py --> shows it",
    });
}

test "a python fence that shows no file needs a not-tested reason" {
    try expectOne(GOOD ++ "\n```python\nimport psycopg\n```\n", "p.md:16: " ++ PYTHON_UNSHOWN);
    try expectRefusals(GOOD ++ "\n<!-- not-tested: no Postgres in the check -->\n```python\nimport psycopg\n```\n", &FILES, &.{});
    try expectOne(GOOD ++ "\n<!-- not-tested:  -->\n```python\nimport psycopg\n```\n", "p.md:16: a not-tested marker gives no reason");
}

test "hand-typed output after code or an include is refused; elsewhere a text fence is the page's own" {
    // Directly after the included program, with only a blank line between.
    try expectOne(HEAD ++ SHOW_EXAMPLE ++ "\n```text\n1\n```\n\n" ++ SHOW_EXPECTED, "p.md:11: " ++ TYPED);
    // After an untested sql fence.
    try expectOne(GOOD ++ "\n<!-- not-tested: shown, not run -->\n```sql\nSELECT 1\n```\n```text\n1\n```\n", "p.md:20: " ++ TYPED);
    // After an include of a text file: the text fence that follows it is the same rule.
    try expectOne(GOOD ++ "\n```text\n2\n```\n", "p.md:16: " ++ TYPED);
    // Marked, or after prose, or after an unlabelled fence: allowed.
    try expectRefusals(GOOD ++ "\n<!-- not-tested: Postgres prints this -->\n```text\nINSERT 0 4\n```\n", &FILES, &.{});
    try expectRefusals(GOOD ++ "\nA table:\n\n```text\na | b\n```\n", &FILES, &.{});
    try expectRefusals(GOOD ++ "\n```\nplain\n```\n```text\na\n```\n", &FILES, &.{});
}

test "a probe of the directory may be shown, and need not be" {
    const files = FILES ++ [_]page.File{ .{ .name = "probe_x.py", .data = "import komira\n" }, .{ .name = "probe_x.error.txt", .data = "ValueError: no\n" } };
    try expectRefusals(GOOD, &files, &.{});
    try expectRefusals(GOOD ++ "\n<!-- include probe_x.py -->\n```python\nimport komira\n```\n", &files, &.{});
}

// ---- a page that links its files ------------------------------------------------

// Line 5 links both files; a page with no include marker that links a file
// of its directory is held this way.
const LINKS = "The program is [example.py](example.py); it prints [expected_output.txt](expected_output.txt).\n";
const LINKED = HEAD ++ LINKS;
const LINKED_UNRUN = "a ```python fence on a page that links its files: no run backs it, so link the file that is run, or write `ignore (<reason>)` after its word";

test "a page that links its files, and marks the fence it does not run with ignore, passes" {
    try expectRefusals(LINKED, &FILES, &.{});
    try expectRefusals(LINKED ++ "\n```python ignore (needs a Postgres server, which the check does not have)\nimport psycopg\n```\n", &FILES, &.{});
    // The two links in paragraphs of their own, and a ```text fence of the
    // page's own after prose.
    try expectRefusals(HEAD ++ "See [example.py](example.py).\n\nIt prints [expected_output.txt](expected_output.txt).\n\nA table:\n\n```text\na | b\n```\n", &FILES, &.{});
    // fill writes such a page as it is.
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try include.check(a, include.taskKind(python()), LINKED, "p.md", try page.listed(a, &FILES));
    try t.expect(r.fillable);
    try t.expectEqualStrings(LINKED, r.filled);
    try t.expectEqual(@as(usize, 2), r.shown);
}

test "a page that links its files names each file it does not link; a link in code or a code span is none" {
    try expectOne(HEAD ++ "The program is [example.py](example.py).\n", "p.md: expected_output.txt is a file every task page shows and no link [expected_output.txt](expected_output.txt) names it");
    try expectOne(HEAD ++ "Run `[example.py](example.py)`; it prints [expected_output.txt](expected_output.txt).\n", "p.md: example.py is a file every task page shows and no link [example.py](example.py) names it");
    try expectOne(HEAD ++ "It prints [expected_output.txt](expected_output.txt).\n\n```text\n[example.py](example.py)\n```\n", "p.md: example.py is a file every task page shows and no link [example.py](example.py) names it");
    // A link to the file by another path is not a link to the directory's file.
    try expectOne(HEAD ++ "[example.py](./example.py) prints [expected_output.txt](expected_output.txt).\n", "p.md: example.py is a file every task page shows and no link [example.py](example.py) names it");
}

test "a page that links its files refuses a code fence with no ignore, a not-tested marker and output typed after code" {
    try expectOne(LINKED ++ "\n```python\nimport psycopg\n```\n", "p.md:7: " ++ LINKED_UNRUN);
    // `ignore` with no reason in parentheses is no ignore.
    try expectOne(LINKED ++ "\n```python ignore\nimport psycopg\n```\n", "p.md:7: a ```python ignore fence on a page that links its files: no run backs it, so link the file that is run, or write `ignore (<reason>)` after its word");
    // An `ignore (` that never closes is no ignore either.
    try expectOne(LINKED ++ "\n```python ignore (no close\nimport psycopg\n```\n", "p.md:7: a ```python ignore (no close fence on a page that links its files: no run backs it, so link the file that is run, or write `ignore (<reason>)` after its word");
    // Another form's code word is code on every page too.
    try expectOne(LINKED ++ "\n```sql\nSELECT 1\n```\n", "p.md:7: a ```sql fence on a page that links its files: no run backs it, so link the file that is run, or write `ignore (<reason>)` after its word");
    try expectOne(LINKED ++ "\n<!-- not-tested: no Postgres in the check -->\n```python ignore (no Postgres in the check)\nimport psycopg\n```\n", "p.md:7: a not-tested marker on a page that links its files: write `ignore (<reason>)` after the word of the fence's info string instead, where docblocks reads it");
    try expectOne(LINKED ++ "\n```python ignore (needs a Postgres server)\nimport psycopg\n```\n\n```text\nINSERT 0 4\n```\n", "p.md:11: a ```text fence right after code shows output no run printed: link the file the run compares instead, as [expected_output.txt](expected_output.txt)");
    // A near miss of a code word is named as on any page.
    try expectOne(LINKED ++ "\n```py\nx\n```\n", "p.md:7: a ```py fence: write ```python");
}

test "a page with one include marker, or no link to a file of its directory, is held by the include rules" {
    try expectOne(HEAD ++ LINKS ++ "\n" ++ SHOW_EXPECTED, "p.md: example.py is a file every task page shows and no <!-- include example.py --> shows it");
    // Links to another page, to a file by another path, or in a code span
    // name no file of the directory.
    try expectRefusals(HEAD ++ "See [a](../2-b/page.md), [b](./example.py) and `[c](example.py)`.\n", &FILES, &.{
        "p.md: example.py is a file every task page shows and no <!-- include example.py --> shows it",
        "p.md: expected_output.txt is a file every task page shows and no <!-- include expected_output.txt --> shows it",
    });
}

test "an sql page that links its files links the shared files beside its directory, ../<name>" {
    const sql = profiles.named("sql").?;
    const files = [_]page.File{
        .{ .name = "example.sql", .data = "SELECT 1;\n" },
        .{ .name = "expected_output.txt", .data = EXPECTED },
        .{ .name = "page.md", .data = "" },
        .{ .name = "run_sql.py", .data = EXAMPLE },
        .{ .name = "run_sql.ts", .data = TS_EXAMPLE },
    };
    const body = HEAD ++ "The statements are [example.sql](example.sql); they print [expected_output.txt](expected_output.txt).\n\n" ++ profiles.SQL_STEPS ++ "\n";
    try expectRefusalsFor(sql, body ++ "[run_sql.py](../run_sql.py) and [run_sql.ts](../run_sql.ts).\n", &files, &.{});
    try expectRefusalsFor(sql, body ++ "[run_sql.py](../run_sql.py) and [run_sql.ts](run_sql.ts).\n", &files, &.{
        "p.md: run_sql.ts is a file every task page shows and no link [run_sql.ts](../run_sql.ts) names it",
    });
}

test "the marker words are spelled in one place" {
    try t.expectEqualStrings("<!-- ", page.MARKERS.open);
    try t.expectEqualStrings("include ", page.MARKERS.include);
    try t.expectEqualStrings("not-tested: ", page.MARKERS.not_tested);
    try t.expectEqualStrings(" -->", page.MARKERS.close);
}

// ---- the typescript profile ---------------------------------------------------

test "a typescript page that includes example.ts and its output, each in its fence, passes" {
    try expectRefusalsFor(typescript(), TS_GOOD, &TS_FILES, &.{});
    // A typescript probe of the directory may be shown, and need not be.
    const files = TS_FILES ++ [_]page.File{ .{ .name = "probe_x.ts", .data = "export {};\n" }, .{ .name = "probe_x.error.txt", .data = "Error: no\n" } };
    try expectRefusalsFor(typescript(), TS_GOOD, &files, &.{});
    try expectRefusalsFor(typescript(), TS_GOOD ++ "\n<!-- include probe_x.ts -->\n```typescript\nexport {};\n```\n", &files, &.{});
}

test "a typescript page's example is held byte for byte: one changed byte is stale at its line" {
    try expectOneTs(HEAD ++ "<!-- include example.ts -->\n```typescript\nimport { Session } from \"@komira-ai/komira\";\nconsole.log(2);\n```\n\n" ++ SHOW_EXPECTED, "p.md:8: include example.ts is stale: this line is not line 2 of example.ts" ++ HINT);
}

test "a typescript page names example.ts as the file every task page shows, and refuses an include of example.py" {
    try expectRefusalsFor(typescript(), HEAD ++ SHOW_EXPECTED, &TS_FILES, &.{
        "p.md: example.ts is a file every task page shows and no <!-- include example.ts --> shows it",
    });
    try expectRefusalsFor(typescript(), TS_GOOD ++ "\n<!-- include example.py -->\n```python\nx\n```\n", &TS_FILES, &.{
        "p.md:16: include \"example.py\": a task page shows <name>.ts or <name>.txt, a file beside it named alone",
    });
    try expectOneTs(HEAD ++ "<!-- include example.ts -->\n```ts\nimport { Session } from \"@komira-ai/komira\";\nconsole.log(1);\n```\n\n" ++ SHOW_EXPECTED, "p.md:6: include example.ts is shown in a ```ts fence; a .ts file is shown in ```typescript");
}

test "an unmarked typescript fence is refused, and a not-tested reason lets it stand" {
    try expectOneTs(TS_GOOD ++ "\n```typescript\nconst x = 1;\n```\n", "p.md:16: " ++ TS_UNSHOWN);
    try expectRefusalsFor(typescript(), TS_GOOD ++ "\n<!-- not-tested: needs a bucket -->\n```typescript\nconst x = 1;\n```\n", &TS_FILES, &.{});
}

test "an unmarked python fence on a typescript page is refused" {
    try expectOneTs(TS_GOOD ++ "\n```python\nimport komira\n```\n", "p.md:16: " ++ PYTHON_UNSHOWN);
    try expectRefusalsFor(typescript(), TS_GOOD ++ "\n<!-- not-tested: the same in Python -->\n```python\nimport komira\n```\n", &TS_FILES, &.{});
}

test "an unmarked sql fence on a python page is refused, and a not-tested reason lets it stand" {
    try expectOne(GOOD ++ "\n```sql\nSELECT 1;\n```\n", "p.md:16: " ++ SQL_UNSHOWN);
    try expectRefusals(GOOD ++ "\n<!-- not-tested: the engine's own SQL -->\n```sql\nSELECT 1;\n```\n", &FILES, &.{});
}

test "an unmarked mojo fence is refused on a page of either profile" {
    const mojo = "a ```mojo fence that shows no file: put <!-- include <file> --> or <!-- not-tested: <reason> --> on the line before it";
    try expectOne(GOOD ++ "\n```mojo\ndef main():\n    pass\n```\n", "p.md:16: " ++ mojo);
    try expectOneTs(TS_GOOD ++ "\n```mojo\ndef main():\n    pass\n```\n", "p.md:16: " ++ mojo);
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
        const text = try std.fmt.allocPrint(a, "{s}\n```{s}\nx\n```\n", .{ TS_GOOD, k.word });
        const want = try std.fmt.allocPrint(a, "p.md:16: a ```{s} fence: write ```{s}", .{ k.word, k.use });
        try expectOneTs(text, want);
        const on_python = try std.fmt.allocPrint(a, "{s}\n```{s}\nx\n```\n", .{ GOOD, k.word });
        try expectOne(on_python, want);
        // The word alone is named, whatever follows it on the info line.
        const titled = try std.fmt.allocPrint(a, "{s}\n```{s} title=\"x\"\nx\n```\n", .{ GOOD, k.word });
        try expectOne(titled, want);
    }
    // The same words are no near miss when an include shows the file: the include's own rule speaks.
    try expectOneTs(HEAD ++ "<!-- include example.ts -->\n```ts\nimport { Session } from \"@komira-ai/komira\";\nconsole.log(1);\n```\n\n" ++ SHOW_EXPECTED, "p.md:6: include example.ts is shown in a ```ts fence; a .ts file is shown in ```typescript");
    // The exact word is the profile's own, not a near miss.
    try expectRefusalsFor(typescript(), TS_GOOD ++ "\n<!-- not-tested: shown only -->\n```typescript\nx\n```\n", &TS_FILES, &.{});
}

test "a typescript page's text fence after code needs an include or a reason, as a python page's does" {
    try expectOneTs(HEAD ++ TS_SHOW_EXAMPLE ++ "\n```text\n1\n```\n\n" ++ SHOW_EXPECTED, "p.md:11: " ++ TYPED);
}

// ---- a typescript page that links its files -----------------------------------

const TS_LINKED = HEAD ++ "The program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt).\n\n## Notes\n\n- A note.\n";

test "a typescript page that links example.ts and expected_output.txt passes, with its probes or without" {
    try expectRefusalsFor(typescript(), TS_LINKED, &TS_FILES, &.{});
    const files = TS_FILES ++ [_]page.File{ .{ .name = "probe_x.ts", .data = "export {};\n" }, .{ .name = "probe_x.error.txt", .data = "Error: no\n" } };
    try expectRefusalsFor(typescript(), TS_LINKED, &files, &.{});
}

test "a typescript page that links one of its files is refused, naming the other and the link to write" {
    try expectRefusalsFor(typescript(), HEAD ++ "The program is [example.ts](example.ts).\n", &TS_FILES, &.{
        "p.md: expected_output.txt is a file every task page shows and no link [expected_output.txt](expected_output.txt) names it",
    });
    try expectRefusalsFor(typescript(), HEAD ++ "It prints [expected_output.txt](expected_output.txt).\n", &TS_FILES, &.{
        "p.md: example.ts is a file every task page shows and no link [example.ts](example.ts) names it",
    });
}
