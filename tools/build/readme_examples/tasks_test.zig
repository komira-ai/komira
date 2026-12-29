//! The common-tasks check (tasks.zig): what passes, its report, and each
//! refusal of the catalogue and of a task directory, word for word, for the
//! python and the typescript profile (the sql profile's are in
//! tasks_sql_test.zig). The fixture pages link their files, as every task
//! page does (task_page.zig); the page rules themselves are held in
//! task_page_test.zig, and here only what the directory check reports of a
//! page: its refusals, named by the page, and that a file the directory lacks
//! is refused once, by the directory.

const std = @import("std");
const tasks = @import("tasks.zig");
const profiles = @import("profiles.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

// ---- the catalogues --------------------------------------------------------

const W = "{\"status\": \"works\"}";
const P = "{\"status\": \"partial\"}";
const NS_SQL = "{\"status\": \"not-shown\", \"reason\": \"no SQL example yet\"}";
const NS_PY = "{\"status\": \"not-shown\", \"reason\": \"no Python example yet\"}";
const NS_TS = "{\"status\": \"not-shown\", \"reason\": \"no TypeScript example yet\"}";
const NS_MOJO = "{\"status\": \"not-shown\", \"reason\": \"no Mojo library a user can install runs a query yet\"}";
const NT_SQL = "{\"status\": \"no-tab\", \"reason\": \"it stores rows in a database, which SQL cannot write\"}";

/// The `forms` member of an entry: one value per profile, in the profiles' order.
fn forms(comptime sql: []const u8, comptime py: []const u8, comptime ts: []const u8, comptime mj: []const u8) []const u8 {
    return "\"forms\": {\"sql\": " ++ sql ++ ", \"python\": " ++ py ++ ", \"typescript\": " ++ ts ++ ", \"mojo\": " ++ mj ++ "}";
}

/// A `forms` member that is valid for an entry whose status is works.
const OKF = forms(NS_SQL, W, NS_TS, NS_MOJO);

const Q1 = "How do I read a CSV file?";
const Q2 = "How do I write a CSV file?";

/// One entry on one line, so that `withFirst` finds where it ends.
fn row(comptime rank: []const u8, comptime slug: []const u8, comptime question: []const u8, comptime status: []const u8, comptime f: []const u8) []const u8 {
    return "{\"rank\": " ++ rank ++ ", \"slug\": \"" ++ slug ++ "\", \"category\": \"Read\", \"question\": \"" ++ question ++ "\", \"status\": \"" ++ status ++ "\", " ++ f ++ "}";
}

const GAP3 = "{\"rank\": 3, \"slug\": \"read-excel\", \"category\": \"Read\", \"question\": \"How do I read Excel?\", \"status\": \"gap\", \"issues\": [\"komira-ai/komira#7\", \"komira-ai/kbf#30\"]}";

fn catalogue(comptime r1: []const u8, comptime r2: []const u8) []const u8 {
    return "[\n  " ++ r1 ++ ",\n  " ++ r2 ++ ",\n  " ++ GAP3 ++ "\n]";
}

// Rank 1 read-csv-file, works in Python; rank 2 write-csv, partial in TypeScript only.
const R1_PY = row("1", "read-csv-file", Q1, "works", forms(NS_SQL, W, NS_TS, NS_MOJO));
const R2_TS_PARTIAL = row("2", "write-csv", Q2, "partial", forms(NS_SQL, NS_PY, P, NS_MOJO));
const CATALOGUE = catalogue(R1_PY, R2_TS_PARTIAL);

// Rank 2 partial in Python.
const R2_PY = row("2", "write-csv", Q2, "partial", forms(NS_SQL, P, NS_TS, NS_MOJO));
const CAT_BOTH = catalogue(R1_PY, R2_PY);

// Rank 1 not shown in Python (works in TypeScript), rank 2 partial in Python.
const R1_TS = row("1", "read-csv-file", Q1, "works", forms(NS_SQL, NS_PY, W, NS_MOJO));
const CAT_P2 = catalogue(R1_TS, R2_PY);

// Rank 1 works in Python and TypeScript; rank 2 is partial in Python and works in TypeScript.
const R1_BOTH = row("1", "read-csv-file", Q1, "works", forms(NS_SQL, W, W, NS_MOJO));
const R2_PY_PARTIAL_TS_WORKS = row("2", "write-csv", Q2, "works", forms(NS_SQL, P, W, NS_MOJO));
const CAT_TS = catalogue(R1_BOTH, R2_PY_PARTIAL_TS_WORKS);

// Rank 1 works in Python and TypeScript; rank 2 is partial in Python and not shown in TypeScript.
const CAT_TS_ONE = catalogue(R1_BOTH, R2_PY);

// ---- the task directories --------------------------------------------------

const EXAMPLE = "import komira\nprint(1)\n";
const EXPECTED = "1\n";
const LINK_EXAMPLE_PY = "[example.py](example.py)";
const LINK_EXAMPLE_TS = "[example.ts](example.ts)";
const LINK_EXPECTED = "[expected_output.txt](expected_output.txt)";

/// A page of a task directory that links `example` and expected_output.txt.
fn page(comptime question: []const u8, comptime example: []const u8) []const u8 {
    return "# " ++ question ++ "\n\nAnswer.\n\nThe program: " ++ example ++ "\n\nWhat it prints: " ++ LINK_EXPECTED ++ "\n";
}

const PAGE = page(Q1, LINK_EXAMPLE_PY);
const PAGE2 = page(Q2, LINK_EXAMPLE_PY);

const TS_EXAMPLE = "import { Session } from \"@komira-ai/komira\";\nconsole.log(1);\n";
const TS_PAGE = page(Q1, LINK_EXAMPLE_TS);
const TS_PAGE2 = page(Q2, LINK_EXAMPLE_TS);

const FILES = [_]tasks.File{
    .{ .name = "example.py", .data = EXAMPLE },
    .{ .name = "expected_output.txt", .data = EXPECTED },
    .{ .name = "page.md", .data = PAGE },
};

const PARTIAL = [_]tasks.File{
    .{ .name = "example.py", .data = EXAMPLE },
    .{ .name = "expected_output.txt", .data = EXPECTED },
    .{ .name = "page.md", .data = PAGE2 },
};

const TS_FILES = [_]tasks.File{
    .{ .name = "example.ts", .data = TS_EXAMPLE },
    .{ .name = "expected_output.txt", .data = EXPECTED },
    .{ .name = "page.md", .data = TS_PAGE },
};

const TS_FILES2 = [_]tasks.File{
    .{ .name = "example.ts", .data = TS_EXAMPLE },
    .{ .name = "expected_output.txt", .data = EXPECTED },
    .{ .name = "page.md", .data = TS_PAGE2 },
};

fn good(name: []const u8) tasks.Task {
    return .{ .name = name, .files = &FILES };
}

/// A task directory `name` holding `files`.
fn holding(name: []const u8, files: []const tasks.File) tasks.Task {
    return .{ .name = name, .files = files };
}

/// The directory of rank 1 that CATALOGUE asks the python tree for.
const ONE = good("1-read-csv-file");

fn python() *const profiles.Profile {
    return profiles.named("python").?;
}

fn typescript() *const profiles.Profile {
    return profiles.named("typescript").?;
}

fn mojo() *const profiles.Profile {
    return profiles.named("mojo").?;
}

/// The refusals of `cat` with `list`, checked as the tree of `profile`, under the display `d`.
fn refusalsFor(a: std.mem.Allocator, profile: *const profiles.Profile, cat: []const u8, list: []const tasks.Task) ![]const []const u8 {
    const r = try tasks.check(a, profile, "d", "c.json", cat, list, &.{});
    return r.refusals;
}

fn expectOnlyFor(profile: *const profiles.Profile, cat: []const u8, list: []const tasks.Task, want: []const u8) !void {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const got = try refusalsFor(arena.allocator(), profile, cat, list);
    if (got.len != 1) {
        for (got) |g| std.debug.print("refusal: {s}\n", .{g});
        return error.TestExpectedOneRefusal;
    }
    try t.expectEqualStrings(want, got[0]);
}

/// That `cat` against `list` as the python tree gives exactly `want`.
fn expectOnly(cat: []const u8, list: []const tasks.Task, want: []const u8) !void {
    try expectOnlyFor(python(), cat, list, want);
}

/// That the catalogue `cat` alone is refused once, as `want`. The mojo
/// profile has no tree, so no directory is asked for.
fn expectCatalogueRefused(cat: []const u8, want: []const u8) !void {
    try expectOnlyFor(mojo(), cat, &.{}, want);
}

/// That the catalogue `cat` alone is refused as exactly `want`, in order.
fn expectCatalogueAll(cat: []const u8, want: []const []const u8) !void {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const got = try refusalsFor(arena.allocator(), mojo(), cat, &.{});
    if (got.len != want.len) {
        for (got) |g| std.debug.print("refusal: {s}\n", .{g});
    }
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

/// CATALOGUE with the entry of rank 1 replaced by `entry`.
fn withFirst(a: std.mem.Allocator, entry: []const u8) ![]const u8 {
    const start = std.mem.indexOf(u8, CATALOGUE, "{\"rank\": 1").?;
    const end = std.mem.indexOfPos(u8, CATALOGUE, start, "},\n").? + 1;
    return std.mem.concat(a, u8, &.{ CATALOGUE[0..start], entry, CATALOGUE[end..] });
}

fn expectFirstRefused(entry: []const u8, want: []const u8) !void {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const cat = try withFirst(arena.allocator(), entry);
    try expectCatalogueRefused(cat, want);
}

/// An entry of rank 1 with the fields `fields` and no forms.
fn bare(comptime fields: []const u8) []const u8 {
    return "{\"rank\": 1, " ++ fields ++ "}";
}

const A = "\"slug\": \"a\", \"category\": \"Read\", \"question\": \"How do I a?\"";

/// An entry of rank 1 whose status is `status` and whose forms are `f`.
fn withForms(comptime status: []const u8, comptime f: []const u8) []const u8 {
    return bare(A ++ ", \"status\": \"" ++ status ++ "\", " ++ f);
}

/// A `forms` member whose entries are `inner` (the text between the braces).
fn rawForms(comptime inner: []const u8) []const u8 {
    return "\"forms\": {" ++ inner ++ "}";
}

// ---- passing -----------------------------------------------------------------

test "a catalogue and task directories that agree pass, and the report names each directory, each entry's forms and each form's counts" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const two = holding("2-write-csv", &.{
        .{ .name = "example.py", .data = EXAMPLE },
        .{ .name = "expected_output.txt", .data = EXPECTED },
        .{ .name = "page.md", .data = PAGE2 },
        .{ .name = "probe_native.error.txt", .data = "ParseError: no\n" },
        .{ .name = "probe_native.py", .data = "raise SystemExit\n" },
    });
    const r = try tasks.check(arena.allocator(), python(), "d", "c.json", CAT_BOTH, &.{ ONE, two }, &.{});
    try t.expectEqual(@as(usize, 0), r.refusals.len);
    try t.expectEqualStrings("1-read-csv-file works\n2-write-csv partial\n" ++
        "rank 1 read-csv-file: sql not-shown, python works, typescript not-shown, mojo not-shown\n" ++
        "rank 2 write-csv: sql not-shown, python partial, typescript not-shown, mojo not-shown\n" ++
        "sql: works 0, partial 0, not-shown 2, no-tab 0\n" ++
        "python: works 1, partial 1, not-shown 0, no-tab 0\n" ++
        "typescript: works 0, partial 0, not-shown 2, no-tab 0\n" ++
        "mojo: works 0, partial 0, not-shown 2, no-tab 0\n", r.report);
}

test "a typescript tree passes, and the report names each directory by its typescript status" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try tasks.check(arena.allocator(), typescript(), "d", "c.json", CAT_TS_ONE, &.{holding("1-read-csv-file", &TS_FILES)}, &.{});
    try t.expectEqual(@as(usize, 0), r.refusals.len);
    try t.expectEqualStrings("1-read-csv-file works\n" ++
        "rank 1 read-csv-file: sql not-shown, python works, typescript works, mojo not-shown\n" ++
        "rank 2 write-csv: sql not-shown, python partial, typescript not-shown, mojo not-shown\n" ++
        "sql: works 0, partial 0, not-shown 2, no-tab 0\n" ++
        "python: works 1, partial 1, not-shown 0, no-tab 0\n" ++
        "typescript: works 1, partial 0, not-shown 1, no-tab 0\n" ++
        "mojo: works 0, partial 0, not-shown 2, no-tab 0\n", r.report);
}

test "a form with no tab counts as its own status and shows no folder" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const cat = comptime catalogue(row("1", "read-csv-file", Q1, "works", forms(NT_SQL, W, NS_TS, NS_MOJO)), R2_PY);
    const r = try tasks.check(arena.allocator(), python(), "d", "c.json", cat, &.{ ONE, holding("2-write-csv", &PARTIAL) }, &.{});
    try t.expectEqual(@as(usize, 0), r.refusals.len);
    try t.expect(std.mem.indexOf(u8, r.report, "rank 1 read-csv-file: sql no-tab, python works, typescript not-shown, mojo not-shown\n") != null);
    try t.expect(std.mem.indexOf(u8, r.report, "sql: works 0, partial 0, not-shown 1, no-tab 1\n") != null);
}

test "a profile with no tree and no task directory passes with the report of the entries and counts alone" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try tasks.check(arena.allocator(), mojo(), "d", "c.json", CATALOGUE, &.{}, &.{});
    try t.expectEqual(@as(usize, 0), r.refusals.len);
    try t.expectEqualStrings("rank 1 read-csv-file: sql not-shown, python works, typescript not-shown, mojo not-shown\n" ++
        "rank 2 write-csv: sql not-shown, python not-shown, typescript partial, mojo not-shown\n" ++
        "sql: works 0, partial 0, not-shown 2, no-tab 0\n" ++
        "python: works 1, partial 0, not-shown 1, no-tab 0\n" ++
        "typescript: works 0, partial 1, not-shown 1, no-tab 0\n" ++
        "mojo: works 0, partial 0, not-shown 2, no-tab 0\n", r.report);
}

test "a python partial folder with probes passes while its entry works through typescript" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const two = holding("2-write-csv", &.{
        .{ .name = "example.py", .data = EXAMPLE },
        .{ .name = "expected_output.txt", .data = EXPECTED },
        .{ .name = "page.md", .data = PAGE2 },
        .{ .name = "probe_native.error.txt", .data = "ParseError: no\n" },
        .{ .name = "probe_native.py", .data = "raise SystemExit\n" },
    });
    const r = try tasks.check(arena.allocator(), python(), "d", "c.json", CAT_TS, &.{ ONE, two }, &.{});
    try t.expectEqual(@as(usize, 0), r.refusals.len);
    try t.expect(std.mem.startsWith(u8, r.report, "1-read-csv-file works\n2-write-csv partial\n"));
    try t.expect(std.mem.indexOf(u8, r.report, "rank 2 write-csv: sql not-shown, python partial, typescript works, mojo not-shown\n") != null);
}

// ---- the catalogue -------------------------------------------------------------

test "a catalogue that is not JSON, not an array or empty is refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const got = try refusalsFor(arena.allocator(), mojo(), "[{", &.{});
    try t.expectEqual(@as(usize, 1), got.len);
    try t.expect(std.mem.startsWith(u8, got[0], "c.json: not JSON: "));
    try expectCatalogueRefused("{\"rank\": 1}", "c.json: not a non-empty JSON array");
    try expectCatalogueRefused("[]", "c.json: not a non-empty JSON array");
}

test "an entry that is not an object is refused" {
    try expectFirstRefused("7", "c.json: entry 1 is not an object");
}

test "entries out of rank order, or with a rank that is not an integer, are refused" {
    try expectFirstRefused(
        "{\"rank\": 4, " ++ A ++ ", \"status\": \"works\", " ++ OKF ++ "}",
        "c.json: entry 1 does not have \"rank\": 1 (the entries are in rank order from 1)",
    );
    try expectFirstRefused(
        "{\"rank\": \"1\", " ++ A ++ ", \"status\": \"works\", " ++ OKF ++ "}",
        "c.json: entry 1 does not have \"rank\": 1 (the entries are in rank order from 1)",
    );
    try expectFirstRefused(
        "{" ++ A ++ ", \"status\": \"works\", " ++ OKF ++ "}",
        "c.json: entry 1 does not have \"rank\": 1 (the entries are in rank order from 1)",
    );
}

test "an unknown key is refused by name" {
    try expectFirstRefused(
        bare(A ++ ", \"status\": \"works\", " ++ OKF ++ ", \"isues\": []"),
        "c.json: rank 1: unknown key \"isues\"",
    );
}

test "a missing, empty or non-string field is refused by name" {
    try expectFirstRefused(
        "{\"rank\": 1, \"category\": \"Read\", \"question\": \"How do I a?\", \"status\": \"works\", " ++ OKF ++ "}",
        "c.json: rank 1: no \"slug\"",
    );
    try expectFirstRefused(
        "{\"rank\": 1, \"slug\": \"a\", \"category\": \"\", \"question\": \"How do I a?\", \"status\": \"works\", " ++ OKF ++ "}",
        "c.json: rank 1: \"category\" is not a non-empty string",
    );
    try expectFirstRefused(
        "{\"rank\": 1, \"slug\": \"a\", \"category\": \"Read\", \"question\": 5, \"status\": \"works\", " ++ OKF ++ "}",
        "c.json: rank 1: \"question\" is not a non-empty string",
    );
    // No status: the forms are not judged against it.
    try expectFirstRefused(
        "{\"rank\": 1, \"slug\": \"a\", \"category\": \"Read\", \"question\": \"How do I a?\", " ++ OKF ++ "}",
        "c.json: rank 1: no \"status\"",
    );
}

test "a slug that is not lowercase letters, digits and single hyphens is refused" {
    const bad = [_][]const u8{ "Read-csv", "read--csv", "-read", "read-", "read_csv", "read csv" };
    for (bad) |s| {
        var arena = Arena.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const entry = try std.fmt.allocPrint(a, "{{\"rank\": 1, \"slug\": \"{s}\", \"category\": \"Read\", \"question\": \"How do I a?\", \"status\": \"works\", {s}}}", .{ s, OKF });
        const want = try std.fmt.allocPrint(a, "c.json: rank 1: slug \"{s}\" is not lowercase letters, digits and single hyphens", .{s});
        try expectCatalogueRefused(try withFirst(a, entry), want);
    }
}

test "two entries with one slug are refused, naming the first" {
    const cat = comptime "[\n  " ++ row("1", "x", "How do I a?", "works", OKF) ++ ",\n  " ++ row("2", "x", "How do I b?", "works", OKF) ++ "\n]";
    try expectCatalogueRefused(cat, "c.json: rank 2: slug \"x\" is also rank 1's");
}

test "a question that is not How do I ...? is refused" {
    try expectFirstRefused(
        "{\"rank\": 1, \"slug\": \"a\", \"category\": \"Read\", \"question\": \"Read a CSV file\", \"status\": \"works\", " ++ OKF ++ "}",
        "c.json: rank 1: the question does not start \"How do I \" and end \"?\"",
    );
    try expectFirstRefused(
        "{\"rank\": 1, \"slug\": \"a\", \"category\": \"Read\", \"question\": \"How do I read a CSV file\", \"status\": \"works\", " ++ OKF ++ "}",
        "c.json: rank 1: the question does not start \"How do I \" and end \"?\"",
    );
}

test "a status other than works, partial or gap is refused" {
    try expectFirstRefused(
        withForms("done", OKF),
        "c.json: rank 1: status \"done\" is not works, partial or gap",
    );
}

test "a gap with no issues is refused" {
    try expectFirstRefused(
        bare(A ++ ", \"status\": \"gap\""),
        "c.json: rank 1: a gap names the issues that block it in \"issues\"",
    );
}

test "issues that are empty, not an array, or not komira-ai/<repo>#<n> are refused" {
    try expectFirstRefused(
        bare(A ++ ", \"status\": \"gap\", \"issues\": []"),
        "c.json: rank 1: \"issues\" is not a non-empty array",
    );
    try expectFirstRefused(
        bare(A ++ ", \"status\": \"gap\", \"issues\": \"komira-ai/komira#1\""),
        "c.json: rank 1: \"issues\" is not a non-empty array",
    );
    const bad = [_][]const u8{ "#12", "komira#12", "komira-ai/komira#", "komira-ai/komira#012", "komira-ai/#12", "komira-ai/Komira#12", "komira-ai/komira#1a", "other/komira#12", "komira-ai/komira" };
    for (bad) |s| {
        var arena = Arena.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const entry = try std.fmt.allocPrint(a, "{{\"rank\": 1, \"slug\": \"a\", \"category\": \"Read\", \"question\": \"How do I a?\", \"status\": \"gap\", \"issues\": [\"{s}\"]}}", .{s});
        try expectCatalogueRefused(try withFirst(a, entry), "c.json: rank 1: an issue is not komira-ai/<repo>#<n>");
    }
    try expectFirstRefused(
        bare(A ++ ", \"status\": \"gap\", \"issues\": [3]"),
        "c.json: rank 1: an issue is not komira-ai/<repo>#<n>",
    );
}

// ---- forms ---------------------------------------------------------------------

test "a non-gap entry with no forms, or with forms that are not an object, is refused" {
    try expectFirstRefused(bare(A ++ ", \"status\": \"works\""), "c.json: rank 1: no \"forms\"");
    try expectFirstRefused(withForms("works", "\"forms\": [\"python\"]"), "c.json: rank 1: \"forms\" is not an object");
    try expectFirstRefused(withForms("works", "\"forms\": null"), "c.json: rank 1: \"forms\" is not an object");
}

test "a gap has no forms" {
    try expectFirstRefused(
        bare(A ++ ", \"status\": \"gap\", \"issues\": [\"komira-ai/komira#1\"], " ++ OKF),
        "c.json: rank 1: a gap has no forms",
    );
}

test "a non-gap entry with no form for a profile is refused, naming the profile" {
    const profile_names = [_][]const u8{ "sql", "python", "typescript", "mojo" };
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (profile_names) |missing| {
        var inner = std.ArrayList(u8).empty;
        for (profile_names) |n| {
            if (std.mem.eql(u8, n, missing)) continue;
            if (inner.items.len > 0) try inner.appendSlice(a, ", ");
            const value = if (std.mem.eql(u8, n, "python")) W else NS_TS;
            try inner.writer(a).print("\"{s}\": {s}", .{ n, value });
        }
        const entry = try std.fmt.allocPrint(a, "{{\"rank\": 1, {s}, \"status\": \"works\", \"forms\": {{{s}}}}}", .{ A, inner.items });
        const want = try std.fmt.allocPrint(a, "c.json: rank 1: forms has no \"{s}\"", .{missing});
        try expectCatalogueRefused(try withFirst(a, entry), want);
    }
}

test "forms that is empty is refused once for each profile" {
    try expectEntryAll(withForms("works", rawForms("")), &.{
        "c.json: rank 1: forms has no \"sql\"",
        "c.json: rank 1: forms has no \"python\"",
        "c.json: rank 1: forms has no \"typescript\"",
        "c.json: rank 1: forms has no \"mojo\"",
    });
}

/// That CATALOGUE with the entry of rank 1 replaced by `entry` is refused as exactly `want`, in order.
fn expectEntryAll(entry: []const u8, want: []const []const u8) !void {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    try expectCatalogueAll(try withFirst(arena.allocator(), entry), want);
}

test "a key no profile names is refused by name" {
    const f = comptime forms(NS_SQL, W, NS_TS, NS_MOJO);
    const entry = comptime bare(A ++ ", \"status\": \"works\", " ++ f[0 .. f.len - 1] ++ ", \"go\": {\"status\": \"works\"}}");
    try expectFirstRefused(entry, "c.json: rank 1: forms: no profile is named \"go\"");
    // A profile's name with another case is no profile's name either.
    const cased = comptime bare(A ++ ", \"status\": \"works\", " ++ f[0 .. f.len - 1] ++ ", \"Python\": {\"status\": \"works\"}}");
    try expectFirstRefused(cased, "c.json: rank 1: forms: no profile is named \"Python\"");
}

test "a form that is not an object, or has an unknown key or no usable status, is refused by name" {
    try expectFirstRefused(
        withForms("works", forms(NS_SQL, "\"works\"", NS_TS, NS_MOJO)),
        "c.json: rank 1: forms.python is not an object",
    );
    try expectFirstRefused(
        withForms("works", forms(NS_SQL, "{\"status\": \"works\", \"note\": \"x\"}", NS_TS, NS_MOJO)),
        "c.json: rank 1: forms.python: unknown key \"note\"",
    );
    try expectFirstRefused(
        withForms("works", forms(NS_SQL, "{}", NS_TS, NS_MOJO)),
        "c.json: rank 1: forms.python: no \"status\"",
    );
    try expectFirstRefused(
        withForms("works", forms(NS_SQL, "{\"status\": 1}", NS_TS, NS_MOJO)),
        "c.json: rank 1: forms.python: \"status\" is not a string",
    );
    try expectFirstRefused(
        withForms("works", forms(NS_SQL, "{\"status\": \"done\"}", NS_TS, NS_MOJO)),
        "c.json: rank 1: forms.python: status \"done\" is not works, partial, not-shown or no-tab",
    );
    // A status is exact: not "not_shown" or "Works".
    try expectFirstRefused(
        withForms("works", forms(NS_SQL, W, "{\"status\": \"not_shown\", \"reason\": \"x\"}", NS_MOJO)),
        "c.json: rank 1: forms.typescript: status \"not_shown\" is not works, partial, not-shown or no-tab",
    );
}

test "a not-shown or no-tab form with no reason is refused" {
    try expectFirstRefused(
        withForms("works", forms("{\"status\": \"not-shown\"}", W, NS_TS, NS_MOJO)),
        "c.json: rank 1: forms.sql: a not-shown form names why in \"reason\"",
    );
    try expectFirstRefused(
        withForms("works", forms("{\"status\": \"no-tab\"}", W, NS_TS, NS_MOJO)),
        "c.json: rank 1: forms.sql: a no-tab form names why in \"reason\"",
    );
}

test "a reason that is empty, blank, over two lines or not a string is refused" {
    const bad = [_][]const u8{ "\"\"", "\"  \"", "\"\\t\"", "\"one\\ntwo\"", "\"one\\r\"", "\"one\\r\\ntwo\"", "5", "null", "[\"x\"]" };
    for (bad) |r| {
        var arena = Arena.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const value = try std.fmt.allocPrint(a, "{{\"status\": \"not-shown\", \"reason\": {s}}}", .{r});
        const f = try std.fmt.allocPrint(a, "\"forms\": {{\"sql\": {s}, \"python\": {s}, \"typescript\": {s}, \"mojo\": {s}}}", .{ value, W, NS_TS, NS_MOJO });
        const entry = try std.fmt.allocPrint(a, "{{\"rank\": 1, {s}, \"status\": \"works\", {s}}}", .{ A, f });
        try expectCatalogueRefused(try withFirst(a, entry), "c.json: rank 1: forms.sql: \"reason\" is not a non-empty single line");
    }
    // A reason with a space inside, or a tab, is one line.
    try expectEntryAll(withForms("works", forms("{\"status\": \"no-tab\", \"reason\": \"a b\\tc\"}", W, NS_TS, NS_MOJO)), &.{});
}

test "a works or partial form with a reason is refused" {
    try expectFirstRefused(
        withForms("works", forms(NS_SQL, "{\"status\": \"works\", \"reason\": \"x\"}", NS_TS, NS_MOJO)),
        "c.json: rank 1: forms.python: a works form has no \"reason\"",
    );
    try expectFirstRefused(
        withForms("partial", forms(NS_SQL, "{\"status\": \"partial\", \"reason\": \"x\"}", NS_TS, NS_MOJO)),
        "c.json: rank 1: forms.python: a partial form has no \"reason\"",
    );
}

test "a form's issues are the entry's kind of issue: a non-empty array of komira-ai/<repo>#<n>, or refused" {
    try expectEntryAll(withForms("works", forms("{\"status\": \"not-shown\", \"reason\": \"x\", \"issues\": [\"komira-ai/komira#12\"]}", W, NS_TS, NS_MOJO)), &.{});
    try expectFirstRefused(
        withForms("works", forms("{\"status\": \"not-shown\", \"reason\": \"x\", \"issues\": []}", W, NS_TS, NS_MOJO)),
        "c.json: rank 1: forms.sql: \"issues\" is not a non-empty array",
    );
    try expectFirstRefused(
        withForms("works", forms("{\"status\": \"not-shown\", \"reason\": \"x\", \"issues\": [\"#12\"]}", W, NS_TS, NS_MOJO)),
        "c.json: rank 1: forms.sql: an issue is not komira-ai/<repo>#<n>",
    );
}

test "every refusal of a form is reported, each naming its form" {
    try expectEntryAll(withForms("works", forms("{\"status\": \"not-shown\"}", "{\"status\": \"works\", \"reason\": \"x\"}", "5", NS_MOJO)), &.{
        "c.json: rank 1: forms.sql: a not-shown form names why in \"reason\"",
        "c.json: rank 1: forms.python: a works form has no \"reason\"",
        "c.json: rank 1: forms.typescript is not an object",
    });
}

test "status works with every form partial, or partial with a form that works, is refused: the status is the best of the forms" {
    try expectFirstRefused(
        withForms("works", forms(NS_SQL, P, P, NS_MOJO)),
        "c.json: rank 1: status \"works\" is not the best of its forms, \"partial\"",
    );
    try expectFirstRefused(
        withForms("partial", forms(NS_SQL, P, W, NS_MOJO)),
        "c.json: rank 1: status \"partial\" is not the best of its forms, \"works\"",
    );
    // A no-tab form never counts toward the best.
    try expectFirstRefused(
        withForms("works", forms(NT_SQL, P, NS_TS, NS_MOJO)),
        "c.json: rank 1: status \"works\" is not the best of its forms, \"partial\"",
    );
    // A partial entry whose best form is partial passes.
    try expectEntryAll(withForms("partial", forms(NT_SQL, P, NS_TS, NS_MOJO)), &.{});
}

test "an entry whose every form is not-shown or no-tab is refused as a gap in disguise" {
    try expectFirstRefused(
        withForms("works", forms(NS_SQL, NS_PY, NS_TS, NS_MOJO)),
        "c.json: rank 1: no form works or is partial, so it is a gap and not \"works\"",
    );
    try expectFirstRefused(
        withForms("partial", forms(NT_SQL, NS_PY, NT_SQL, NS_MOJO)),
        "c.json: rank 1: no form works or is partial, so it is a gap and not \"partial\"",
    );
}

test "a form that works or is partial while its profile has no tree is refused, in every tree's run" {
    const entry = withForms("works", forms(NS_SQL, W, NS_TS, "{\"status\": \"partial\"}"));
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const cat = try withFirst(arena.allocator(), entry);
    const want = "c.json: rank 1: mojo partial, but the mojo profile has no tree yet, so no example of it runs";
    try expectCatalogueRefused(cat, want);
    // The python tree's run refuses it too.
    const got = try refusalsFor(arena.allocator(), python(), cat, &.{});
    try t.expectEqual(@as(usize, 1), got.len);
    try t.expectEqualStrings(want, got[0]);
    // The sql profile has a tree: a sql form that works is no refusal of the catalogue.
    const sql_works = try withFirst(arena.allocator(), withForms("works", forms(W, W, NS_TS, NS_MOJO)));
    try t.expectEqual(@as(usize, 0), (try refusalsFor(arena.allocator(), mojo(), sql_works, &.{})).len);
}

// ---- directories against the catalogue ---------------------------------------

test "a directory not named <rank>-<slug> is refused" {
    const bad = [_][]const u8{ "read-csv-file", "01-read-csv-file", "1", "x1-read", "-read" };
    for (bad) |name| {
        var arena = Arena.init(t.allocator);
        defer arena.deinit();
        const want = try std.fmt.allocPrint(arena.allocator(), "d/{s}: a task directory is named <rank>-<slug>", .{name});
        try expectOnly(CATALOGUE, &.{ good(name), ONE }, want);
    }
}

test "a directory whose slug the catalogue does not have is refused" {
    try expectOnly(CATALOGUE, &.{ good("1-read-csv"), ONE }, "d/1-read-csv: the catalogue has no slug \"read-csv\"");
}

test "a directory whose rank is not its slug's is refused, naming the slug's rank" {
    try expectOnly(CATALOGUE, &.{ good("4-read-csv-file"), ONE }, "d/4-read-csv-file: slug \"read-csv-file\" is rank 1 in the catalogue");
    try expectOnly(CATALOGUE, &.{ good("2-read-csv-file"), ONE }, "d/2-read-csv-file: slug \"read-csv-file\" is rank 1 in the catalogue");
}

test "a directory of a gap is refused" {
    try expectOnly(CATALOGUE, &.{ ONE, good("3-read-excel") }, "d/3-read-excel: rank 3 is a gap, which has no example");
}

test "a directory of a refused entry is named only by the catalogue's refusal" {
    // The entry is refused for its status; its slug still finds it.
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const cat = try withFirst(arena.allocator(), "{\"rank\": 1, \"slug\": \"read-csv-file\", \"category\": \"Read\", \"question\": \"How do I a?\", \"status\": \"maybe\"}");
    try expectOnly(cat, &.{ONE}, "c.json: rank 1: status \"maybe\" is not works, partial or gap");
}

test "a directory of an entry whose form in this tree is not-shown or no-tab is refused, naming the form's status" {
    // Rank 2 is not-shown in Python: its directory is refused in the python tree.
    try expectOnly(CATALOGUE, &.{ ONE, holding("2-write-csv", &PARTIAL) }, "d/2-write-csv: rank 2 is not-shown in python, which has no example");
    // Rank 1 has no tab in Python.
    const cat = comptime catalogue(row("1", "read-csv-file", Q1, "works", forms(NS_SQL, "{\"status\": \"no-tab\", \"reason\": \"it needs a database\"}", W, NS_MOJO)), R2_TS_PARTIAL);
    try expectOnly(cat, &.{ONE}, "d/1-read-csv-file: rank 1 is no-tab in python, which has no example");
    // Typescript not-shown in the typescript tree.
    try expectOnlyFor(typescript(), CAT_BOTH, &.{holding("1-read-csv-file", &TS_FILES)}, "d/1-read-csv-file: rank 1 is not-shown in typescript, which has no example");
}

test "an entry that works or is partial in this tree with no directory is refused, naming the catalogue, the rank, the form and the directory" {
    try expectOnly(CATALOGUE, &.{}, "c.json: rank 1: python works, and d has no directory 1-read-csv-file");
    try expectOnlyFor(typescript(), CAT_TS_ONE, &.{}, "c.json: rank 1: typescript works, and d has no directory 1-read-csv-file");
    try expectOnlyFor(typescript(), CAT_TS, &.{holding("1-read-csv-file", &TS_FILES)}, "c.json: rank 2: typescript works, and d has no directory 2-write-csv");
    try expectOnly(CAT_BOTH, &.{ONE}, "c.json: rank 2: python partial, and d has no directory 2-write-csv");
    // A directory of the right slug and another rank is no directory of the entry.
    try expectAll(&.{good("2-read-csv-file")}, &.{
        "d/2-read-csv-file: slug \"read-csv-file\" is rank 1 in the catalogue",
        "c.json: rank 1: python works, and d has no directory 1-read-csv-file",
    });
}

test "a file or subdirectory other than the three and probes is refused" {
    try expectOnly(CATALOGUE, &.{holding("1-read-csv-file", &(FILES ++ [_]tasks.File{.{ .name = "data.csv", .data = "a\n" }}))}, "d/1-read-csv-file/data.csv: a task directory holds only example.py, expected_output.txt, page.md and probe_<name>.py with probe_<name>.error.txt");
    try expectOnly(CATALOGUE, &.{holding("1-read-csv-file", &(FILES ++ [_]tasks.File{.{ .name = "out", .data = null }}))}, "d/1-read-csv-file/out/: a task directory holds no directory");
    // A probe name with a capital or a hyphen is no probe.
    try expectOnly(CATALOGUE, &.{holding("1-read-csv-file", &(FILES ++ [_]tasks.File{.{ .name = "probe_Native.py", .data = "x\n" }}))}, "d/1-read-csv-file/probe_Native.py: a task directory holds only example.py, expected_output.txt, page.md and probe_<name>.py with probe_<name>.error.txt");
    try expectOnly(CATALOGUE, &.{holding("1-read-csv-file", &(FILES ++ [_]tasks.File{.{ .name = "probe_.py", .data = "x\n" }}))}, "d/1-read-csv-file/probe_.py: a task directory holds only example.py, expected_output.txt, page.md and probe_<name>.py with probe_<name>.error.txt");
}

test "a file of another tree's profile is an extra file: a .py in the node tree, an example.ts in the python tree" {
    try expectOnlyFor(typescript(), CAT_TS_ONE, &.{holding("1-read-csv-file", &(TS_FILES ++ [_]tasks.File{.{ .name = "example.py", .data = EXAMPLE }}))}, "d/1-read-csv-file/example.py: a task directory holds only example.ts, expected_output.txt, page.md and probe_<name>.ts with probe_<name>.error.txt");
    try expectOnlyFor(typescript(), CAT_TS_ONE, &.{holding("1-read-csv-file", &(TS_FILES ++ [_]tasks.File{.{ .name = "probe_x.py", .data = "x\n" }}))}, "d/1-read-csv-file/probe_x.py: a task directory holds only example.ts, expected_output.txt, page.md and probe_<name>.ts with probe_<name>.error.txt");
    try expectOnly(CATALOGUE, &.{holding("1-read-csv-file", &(FILES ++ [_]tasks.File{.{ .name = "example.ts", .data = TS_EXAMPLE }}))}, "d/1-read-csv-file/example.ts: a task directory holds only example.py, expected_output.txt, page.md and probe_<name>.py with probe_<name>.error.txt");
    try expectOnly(CATALOGUE, &.{holding("1-read-csv-file", &(FILES ++ [_]tasks.File{.{ .name = "probe_x.ts", .data = "x\n" }}))}, "d/1-read-csv-file/probe_x.ts: a task directory holds only example.py, expected_output.txt, page.md and probe_<name>.py with probe_<name>.error.txt");
}

/// That the refusals of `list` against CATALOGUE as the python tree are exactly `want`, in order.
fn expectAll(list: []const tasks.Task, want: []const []const u8) !void {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const got = try refusalsFor(arena.allocator(), python(), CATALOGUE, list);
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "each missing file is refused by the directory alone: the page that links it raises no refusal of its own" {
    try expectOnly(CATALOGUE, &.{holding("1-read-csv-file", &.{ FILES[1], FILES[2] })}, "d/1-read-csv-file: no example.py");
    try expectOnly(CATALOGUE, &.{holding("1-read-csv-file", &.{ FILES[0], FILES[2] })}, "d/1-read-csv-file: no expected_output.txt");
    try expectOnly(CATALOGUE, &.{holding("1-read-csv-file", &.{ FILES[0], FILES[1] })}, "d/1-read-csv-file: no page.md");
}

test "a typescript directory with no expected_output.txt, or no example.ts, is refused by the directory alone" {
    try expectOnlyFor(typescript(), CAT_TS_ONE, &.{holding("1-read-csv-file", &.{ TS_FILES[0], TS_FILES[2] })}, "d/1-read-csv-file: no expected_output.txt");
    try expectOnlyFor(typescript(), CAT_TS_ONE, &.{holding("1-read-csv-file", &.{ TS_FILES[1], TS_FILES[2] })}, "d/1-read-csv-file: no example.ts");
}

test "a typescript page that does not link example.ts is refused, naming the link to write" {
    const no_link = "# How do I read a CSV file?\n\nAnswer.\n\nWhat it prints: " ++ LINK_EXPECTED ++ "\n";
    try expectOnlyFor(typescript(), CAT_TS_ONE, &.{holding("1-read-csv-file", &.{ TS_FILES[0], TS_FILES[1], .{ .name = "page.md", .data = no_link } })}, "d/1-read-csv-file/page.md: example.ts is a file every task page shows and no link [example.ts](example.ts) names it");
}

test "a python page whose only mention of expected_output.txt is in a code span or a fence is refused" {
    const spanned = "# How do I read a CSV file?\n\nAnswer " ++ LINK_EXAMPLE_PY ++ " and `" ++ LINK_EXPECTED ++ "`.\n\n```\n" ++ LINK_EXPECTED ++ "\n```\n";
    try expectOnly(CATALOGUE, &.{holding("1-read-csv-file", &.{ FILES[0], FILES[1], .{ .name = "page.md", .data = spanned } })}, "d/1-read-csv-file/page.md: expected_output.txt is a file every task page shows and no link [expected_output.txt](expected_output.txt) names it");
}

test "a typescript page with a python or sql fence that says no ignore is refused, as is a python page with a typescript one" {
    const with_python = TS_PAGE ++ "\n```python\nimport komira\n```\n";
    try expectOnlyFor(typescript(), CAT_TS_ONE, &.{holding("1-read-csv-file", &.{ TS_FILES[0], TS_FILES[1], .{ .name = "page.md", .data = with_python } })}, "d/1-read-csv-file/page.md:9: a ```python fence on a task page: no run backs it, so link the file that is run, or write `ignore (<reason>)` after its word");
    const with_sql = TS_PAGE ++ "\n```sql\nselect 1;\n```\n";
    try expectOnlyFor(typescript(), CAT_TS_ONE, &.{holding("1-read-csv-file", &.{ TS_FILES[0], TS_FILES[1], .{ .name = "page.md", .data = with_sql } })}, "d/1-read-csv-file/page.md:9: a ```sql fence on a task page: no run backs it, so link the file that is run, or write `ignore (<reason>)` after its word");
    const with_ts = PAGE ++ "\n```typescript\nconsole.log(1);\n```\n";
    try expectOnly(CATALOGUE, &.{holding("1-read-csv-file", &.{ FILES[0], FILES[1], .{ .name = "page.md", .data = with_ts } })}, "d/1-read-csv-file/page.md:9: a ```typescript fence on a task page: no run backs it, so link the file that is run, or write `ignore (<reason>)` after its word");
}

test "a fence of another profile's word that says ignore with a reason passes" {
    const ignored = TS_PAGE ++ "\n```python ignore (the Python form is on its own page)\nimport komira\n```\n";
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const got = try refusalsFor(arena.allocator(), typescript(), CAT_TS_ONE, &.{holding("1-read-csv-file", &.{ TS_FILES[0], TS_FILES[1], .{ .name = "page.md", .data = ignored } })});
    try t.expectEqual(@as(usize, 0), got.len);
}

test "a probe without its error line, or an error line without its probe, is refused" {
    try expectOnly(CAT_P2, &.{holding("2-write-csv", &(PARTIAL ++ [_]tasks.File{.{ .name = "probe_native.py", .data = "x\n" }}))}, "d/2-write-csv/probe_native.py: no probe_native.error.txt, the line the probe must fail with");
    try expectOnly(CAT_P2, &.{holding("2-write-csv", &(PARTIAL ++ [_]tasks.File{.{ .name = "probe_native.error.txt", .data = "E: x\n" }}))}, "d/2-write-csv/probe_native.error.txt: no probe_native.py, the probe it is the failure of");
    // In the typescript tree the program is a .ts.
    const ts_partial = comptime catalogue(row("1", "read-csv-file", Q1, "works", forms(NS_SQL, NS_PY, W, NS_MOJO)), row("2", "write-csv", Q2, "partial", forms(NS_SQL, NS_PY, P, NS_MOJO)));
    try expectOnlyFor(typescript(), ts_partial, &.{ holding("1-read-csv-file", &TS_FILES), holding("2-write-csv", &(TS_FILES2 ++ [_]tasks.File{.{ .name = "probe_native.ts", .data = "x\n" }})) }, "d/2-write-csv/probe_native.ts: no probe_native.error.txt, the line the probe must fail with");
    try expectOnlyFor(typescript(), ts_partial, &.{ holding("1-read-csv-file", &TS_FILES), holding("2-write-csv", &(TS_FILES2 ++ [_]tasks.File{.{ .name = "probe_native.error.txt", .data = "E: x\n" }})) }, "d/2-write-csv/probe_native.error.txt: no probe_native.ts, the probe it is the failure of");
}

test "an error line that is not one line ended by a line feed is refused" {
    const bad = [_][]const u8{ "E: x", "E: x\ny\n", "\n", "", "E: x\r\n" };
    inline for (bad) |d| {
        try expectOnly(CAT_P2, &.{holding("2-write-csv", &(PARTIAL ++ [_]tasks.File{
            .{ .name = "probe_native.error.txt", .data = d },
            .{ .name = "probe_native.py", .data = "x\n" },
        }))}, "d/2-write-csv/probe_native.error.txt: not one line ended by a line feed");
    }
}

test "a probe in a form that works is refused" {
    try expectOnly(CATALOGUE, &.{holding("1-read-csv-file", &(FILES ++ [_]tasks.File{
        .{ .name = "probe_native.error.txt", .data = "E: x\n" },
        .{ .name = "probe_native.py", .data = "x\n" },
    }))}, "d/1-read-csv-file: rank 1 works in python, and a probe is for a partial form (what komira cannot do yet)");
    // In the typescript tree too, though rank 2 is partial in Python.
    try expectOnlyFor(typescript(), CAT_TS, &.{ holding("1-read-csv-file", &TS_FILES), holding("2-write-csv", &(TS_FILES2 ++ [_]tasks.File{
        .{ .name = "probe_native.error.txt", .data = "E: x\n" },
        .{ .name = "probe_native.ts", .data = "x\n" },
    })) }, "d/2-write-csv: rank 2 works in typescript, and a probe is for a partial form (what komira cannot do yet)");
}

test "the page's own refusals are reported, named by the page" {
    const wrong_title = "# Reading CSV\n\n" ++ LINK_EXAMPLE_PY ++ "\n\n" ++ LINK_EXPECTED ++ "\n";
    try expectOnly(CATALOGUE, &.{holding("1-read-csv-file", &.{ FILES[0], FILES[1], .{ .name = "page.md", .data = wrong_title } })}, "d/1-read-csv-file/page.md:1: the first line is not \"# How do I read a CSV file?\"");
}

test "every refusal is reported, and a refused check reports no directory" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const no_link = "# How do I read a CSV file?\n\nWhat it prints: " ++ LINK_EXPECTED ++ "\n";
    const one = holding("1-read-csv-file", &.{ FILES[0], FILES[1], .{ .name = "page.md", .data = no_link } });
    const r = try tasks.check(arena.allocator(), python(), "d", "c.json", CATALOGUE, &.{ one, good("3-read-excel") }, &.{});
    try t.expectEqual(@as(usize, 2), r.refusals.len);
    try t.expectEqualStrings("d/1-read-csv-file/page.md: example.py is a file every task page shows and no link [example.py](example.py) names it", r.refusals[0]);
    try t.expectEqualStrings("d/3-read-excel: rank 3 is a gap, which has no example", r.refusals[1]);
    try t.expectEqualStrings("", r.report);
}
