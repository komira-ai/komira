//! The site's text for machines: every file it writes from a small
//! catalogue and tree, byte for byte, and each refusal by its whole line.

const std = @import("std");
const st = @import("site_text.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

const HEAD = "# komira\n\n> DataFrames over your files, from Python.\n\nInstall: `pip install komira`.\n\n\n";

// Rank 1 works, rank 2 is partial with an issue of its Python form, rank 3
// is a gap, rank 4 works in another form only.
const CATALOGUE =
    \\[
    \\  {"rank": 1, "slug": "read-csv", "category": "Read", "question": "How do I read a CSV file?", "status": "works",
    \\   "forms": {"python": {"status": "works"}}},
    \\  {"rank": 2, "slug": "write-csv", "category": "Write", "question": "How do I write a CSV file?", "status": "partial",
    \\   "forms": {"python": {"status": "partial", "issues": ["komira-ai/komira#7"]}}},
    \\  {"rank": 3, "slug": "read-excel", "category": "Read", "question": "How do I read an Excel file?", "status": "gap",
    \\   "issues": ["komira-ai/komira#9", "komira-ai/komira#11"]},
    \\  {"rank": 4, "slug": "ts-only", "category": "Read", "question": "How do I do it in TypeScript?", "status": "works",
    \\   "forms": {"python": {"status": "not-shown", "reason": "no example yet"}, "typescript": {"status": "works"}}}
    \\]
;

/// The include marker's opening, which no page carries any more, spelt in
/// two halves so no line here holds it (//tools/build/readme_examples:no_include_marker_support_remains).
const RETIRED_INCLUDE = "<!-" ++ "- include";

const PAGE_1 =
    \\# How do I read a CSV file?
    \\
    \\Read it with `komira.read_csv`, or see
    \\[writing one](../2-write-csv/page.md).
    \\
    \\```python
    \\# a comment, not a heading
    \\print("[x](../9-none/page.md)")
    \\```
    \\
    \\Output:
    \\
    \\```text
    \\[x](../9-none/page.md)
    \\```
    \\
    \\## Notes
    \\
    \\- A span `[a](../9-none/page.md)` is code; [the spec](https://example.com/s) and [below](#notes) stay.
    \\
    \\```python ignore (needs a server, which the check does not have)
    \\connect()
    \\```
    \\
    \\## Related
    \\
    \\- [How do I write a CSV file?](../2-write-csv/page.md) (rank 2, partial)
    \\
;

const PAGE_2 =
    \\# How do I write a CSV file?
    \\
    \\Call `write_csv`.
    \\
    \\```python ignore (a fragment.)
    \\df.write_csv("out.csv")
    \\```
    \\
;

const COPY_1 =
    \\# How do I read a CSV file?
    \\
    \\Read it with `komira.read_csv`, or see
    \\[writing one](https://komira.dev/tasks/write-csv/).
    \\
    \\```python
    \\# a comment, not a heading
    \\print("[x](../9-none/page.md)")
    \\```
    \\
    \\Output:
    \\
    \\```text
    \\[x](../9-none/page.md)
    \\```
    \\
    \\## Notes
    \\
    \\- A span `[a](../9-none/page.md)` is code; [the spec](https://example.com/s) and [below](#notes) stay.
    \\
    \\Not run by komira's tests: needs a server, which the check does not have.
    \\```python
    \\connect()
    \\```
    \\
    \\## Related
    \\
    \\- [How do I write a CSV file?](https://komira.dev/tasks/write-csv/) (rank 2, partial)
    \\
;

const COPY_2 =
    \\# How do I write a CSV file?
    \\
    \\Call `write_csv`.
    \\
    \\Not run by komira's tests: a fragment.
    \\```python
    \\df.write_csv("out.csv")
    \\```
    \\
;

const LLMS =
    \\# komira
    \\
    \\> DataFrames over your files, from Python.
    \\
    \\Install: `pip install komira`.
    \\
    \\## Tasks
    \\
    \\- [How do I read a CSV file?](https://komira.dev/tasks/read-csv/index.md): Read it with `komira.read_csv`, or see [writing one](https://komira.dev/tasks/write-csv/).
    \\- [How do I write a CSV file?](https://komira.dev/tasks/write-csv/index.md): Call `write_csv`. Part of this works today; the page says which.
    \\
    \\## Not yet
    \\
    \\- [How do I read an Excel file?](https://github.com/komira-ai/komira/issues/9): not in komira yet (specified); komira-ai/komira#9, komira-ai/komira#11
    \\- How do I do it in TypeScript?: not in the Python package yet (specified)
    \\
;

const FULL =
    \\# komira
    \\
    \\> DataFrames over your files, from Python.
    \\
    \\Install: `pip install komira`.
    \\
    \\## How do I read a CSV file?
    \\
    \\Page: https://komira.dev/tasks/read-csv/
    \\
    \\Read it with `komira.read_csv`, or see
    \\[writing one](https://komira.dev/tasks/write-csv/).
    \\
    \\```python
    \\# a comment, not a heading
    \\print("[x](../9-none/page.md)")
    \\```
    \\
    \\Output:
    \\
    \\```text
    \\[x](../9-none/page.md)
    \\```
    \\
    \\### Notes
    \\
    \\- A span `[a](../9-none/page.md)` is code; [the spec](https://example.com/s) and [below](#notes) stay.
    \\
    \\Not run by komira's tests: needs a server, which the check does not have.
    \\```python
    \\connect()
    \\```
    \\
    \\### Related
    \\
    \\- [How do I write a CSV file?](https://komira.dev/tasks/write-csv/) (rank 2, partial)
    \\
    \\## How do I write a CSV file?
    \\
    \\Page: https://komira.dev/tasks/write-csv/
    \\
    \\Call `write_csv`.
    \\
    \\Not run by komira's tests: a fragment.
    \\```python
    \\df.write_csv("out.csv")
    \\```
    \\
;

const SITEMAP =
    \\<?xml version="1.0" encoding="UTF-8"?>
    \\<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
    \\  <url><loc>https://komira.dev/</loc></url>
    \\  <url><loc>https://komira.dev/install/</loc></url>
    \\  <url><loc>https://komira.dev/tasks/read-csv/</loc></url>
    \\  <url><loc>https://komira.dev/tasks/write-csv/</loc></url>
    \\</urlset>
    \\
;

const ROBOTS = "User-agent: *\nAllow: /\n\nSitemap: https://komira.dev/sitemap.xml\n";

/// The tree of ranks 1 and 2 with these pages (its files in the arena, so
/// they outlive this call).
fn tree(a: std.mem.Allocator, page1: []const u8, page2: []const u8) ![2]st.Task {
    return .{
        .{ .name = "1-read-csv", .files = try a.dupe(st.File, &.{
            .{ .name = "example.py", .data = "print(1)\n" },
            .{ .name = "page.md", .data = page1 },
        }) },
        .{ .name = "2-write-csv", .files = try a.dupe(st.File, &.{.{ .name = "page.md", .data = page2 }}) },
    };
}

const PAGES = [_][]const u8{ "/", "/install/" };

fn inputs(tasks: []const st.Task) st.Inputs {
    return .{
        .base = "https://komira.dev",
        .pages = &PAGES,
        .head = HEAD,
        .head_display = "python/docs/tasks/llms_head.md",
        .catalogue = CATALOGUE,
        .catalogue_display = "docs/tasks/catalogue.json",
        .tree_display = "python/docs/tasks",
        .tasks = tasks,
    };
}

fn output(r: st.Result, path: []const u8) ![]const u8 {
    for (r.outputs) |o| {
        if (std.mem.eql(u8, o.path, path)) return o.data;
    }
    return error.NoSuchOutput;
}

/// The one refusal of building `in`.
fn refusal(a: std.mem.Allocator, in: st.Inputs) ![]const u8 {
    const r = try st.build(a, in);
    try t.expectEqual(@as(usize, 0), r.outputs.len);
    try t.expectEqual(@as(usize, 1), r.refusals.len);
    return r.refusals[0];
}

test "writes the copies, llms.txt, llms-full.txt, the sitemap and robots.txt, in that order" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tasks = try tree(a, PAGE_1, PAGE_2);
    const r = try st.build(a, inputs(&tasks));
    try t.expectEqual(@as(usize, 0), r.refusals.len);
    const paths = [_][]const u8{ "tasks/read-csv/index.md", "tasks/write-csv/index.md", "llms.txt", "llms-full.txt", "sitemap.xml", "robots.txt" };
    try t.expectEqual(paths.len, r.outputs.len);
    for (paths, r.outputs) |p, o| try t.expectEqualStrings(p, o.path);
    try t.expectEqualStrings(COPY_1, try output(r, "tasks/read-csv/index.md"));
    try t.expectEqualStrings(COPY_2, try output(r, "tasks/write-csv/index.md"));
    try t.expectEqualStrings(LLMS, try output(r, "llms.txt"));
    try t.expectEqualStrings(FULL, try output(r, "llms-full.txt"));
    try t.expectEqualStrings(SITEMAP, try output(r, "sitemap.xml"));
    try t.expectEqualStrings(ROBOTS, try output(r, "robots.txt"));
}

test "a catalogue with every entry shown has no Not yet section" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tasks = [_]st.Task{.{ .name = "1-read-csv", .files = &.{.{ .name = "page.md", .data = "# How do I read a CSV file?\n\nOne line.\n" }} }};
    var in = inputs(&tasks);
    in.catalogue =
        \\[{"rank": 1, "slug": "read-csv", "question": "How do I read a CSV file?", "status": "works", "forms": {"python": {"status": "works"}}}]
    ;
    in.pages = &.{};
    const r = try st.build(a, in);
    try t.expectEqual(@as(usize, 0), r.refusals.len);
    try t.expectEqualStrings("# komira\n\n> DataFrames over your files, from Python.\n\nInstall: `pip install komira`.\n\n## Tasks\n\n" ++
        "- [How do I read a CSV file?](https://komira.dev/tasks/read-csv/index.md): One line.\n", try output(r, "llms.txt"));
    try t.expectEqualStrings("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n" ++
        "  <url><loc>https://komira.dev/tasks/read-csv/</loc></url>\n</urlset>\n", try output(r, "sitemap.xml"));
}

test "a page with Windows line endings is copied with \\n" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tasks = try tree(a, PAGE_1, "# How do I write a CSV file?\r\n\r\nCall it.\r\n");
    const r = try st.build(a, inputs(&tasks));
    try t.expectEqual(@as(usize, 0), r.refusals.len);
    try t.expectEqualStrings("# How do I write a CSV file?\n\nCall it.\n", try output(r, "tasks/write-csv/index.md"));
}

test "refuses a base that is not https://<host>" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tasks = try tree(a, PAGE_1, PAGE_2);
    // The malformed hosts are written after the scheme's "//" apart, so that
    // no line of this file holds them as a URL.
    const S = "https:" ++ "//";
    for ([_][]const u8{ "http://komira.dev", "https://komira.dev/", "https://Komira.dev", "https://komira.dev:443", S, S ++ ".komira.dev", S ++ "komira..dev", S ++ "komira.dev-" }) |base| {
        var in = inputs(&tasks);
        in.base = base;
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "--base: {s} is not https://<host> (lowercase, no port, no path)", .{base}), try refusal(a, in));
    }
}

test "refuses a page path that does not start and end with /" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tasks = try tree(a, PAGE_1, PAGE_2);
    for ([_][]const u8{ "install/", "/install", "//", "/a b/", "/Install/" }) |p| {
        var in = inputs(&tasks);
        const pages = [_][]const u8{p};
        in.pages = &pages;
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "--page: {s} is not a path that starts and ends with /", .{p}), try refusal(a, in));
    }
}

test "refuses a head without its title or its summary line" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tasks = try tree(a, PAGE_1, PAGE_2);
    for ([_][]const u8{ "", "komira\n\n> s\n", "# \n\n> s\n", "## komira\n\n> s\n" }) |head| {
        var in = inputs(&tasks);
        in.head = head;
        try t.expectEqualStrings("python/docs/tasks/llms_head.md:1: the first line is not `# ` and the site's name", try refusal(a, in));
    }
    for ([_][]const u8{ "# komira\n", "# komira\n\n>no space\n", "# komira\n\n> \n", "> s\n# komira\n" }) |head| {
        var in = inputs(&tasks);
        in.head = head;
        const want = if (head[0] == '>') "python/docs/tasks/llms_head.md:1: the first line is not `# ` and the site's name" else "python/docs/tasks/llms_head.md: no `> ` summary line";
        try t.expectEqualStrings(want, try refusal(a, in));
    }
}

test "refuses a catalogue it cannot read the entries of" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tasks = [_]st.Task{};
    const cases = [_][2][]const u8{
        .{ "[", "docs/tasks/catalogue.json: not JSON" },
        .{ "{}", "docs/tasks/catalogue.json: not a JSON array of entries" },
        .{ "[1]", "docs/tasks/catalogue.json: entry 1: not an object" },
        .{ "[{\"rank\": 2}]", "docs/tasks/catalogue.json: entry 1: \"rank\" is not 1" },
        .{ "[{\"rank\": \"1\"}]", "docs/tasks/catalogue.json: entry 1: \"rank\" is not 1" },
        .{ "[{\"rank\": 1, \"slug\": \"Read\"}]", "docs/tasks/catalogue.json: rank 1: \"slug\" is not lowercase letters, digits and single hyphens" },
        .{ "[{\"rank\": 1, \"slug\": \"a--b\"}]", "docs/tasks/catalogue.json: rank 1: \"slug\" is not lowercase letters, digits and single hyphens" },
        .{ "[{\"rank\": 1, \"slug\": \"-a\"}]", "docs/tasks/catalogue.json: rank 1: \"slug\" is not lowercase letters, digits and single hyphens" },
        .{ "[{\"rank\": 1}]", "docs/tasks/catalogue.json: rank 1: \"slug\" is not lowercase letters, digits and single hyphens" },
        .{ "[{\"rank\": 1, \"slug\": \"a\"}]", "docs/tasks/catalogue.json: rank 1: no \"question\"" },
        .{ "[{\"rank\": 1, \"slug\": \"a\", \"question\": \"Q?\"}]", "docs/tasks/catalogue.json: rank 1: no \"status\"" },
        .{ "[{\"rank\": 1, \"slug\": \"a\", \"question\": \"How do I use [x]?\"}]", "docs/tasks/catalogue.json: rank 1: the question holds `[` or `]`, which a link's text cannot" },
        .{ "[{\"rank\": 1, \"slug\": \"a\", \"question\": \"Q?\", \"status\": \"gap\", \"issues\": [\"bug 12\"]}]", "docs/tasks/catalogue.json: rank 1: the issue bug 12 is not komira-ai/<repo>#<n>" },
        .{ "[{\"rank\": 1, \"slug\": \"a\", \"question\": \"Q?\", \"status\": \"gap\", \"issues\": [\"komira-ai/Komira#1\"]}]", "docs/tasks/catalogue.json: rank 1: the issue komira-ai/Komira#1 is not komira-ai/<repo>#<n>" },
        .{ "[{\"rank\": 1, \"slug\": \"a\", \"question\": \"Q?\", \"status\": \"gap\", \"issues\": [\"komira-ai/komira#01\"]}]", "docs/tasks/catalogue.json: rank 1: the issue komira-ai/komira#01 is not komira-ai/<repo>#<n>" },
        .{ "[{\"rank\": 1, \"slug\": \"a\", \"question\": \"Q?\", \"status\": \"works\", \"forms\": {\"python\": {\"status\": \"not-shown\", \"issues\": [\"#4\"]}}}]", "docs/tasks/catalogue.json: rank 1: the issue #4 is not komira-ai/<repo>#<n>" },
        .{ "[{\"rank\": 1, \"slug\": \"a\", \"question\": \"Q?\", \"status\": \"gap\", \"issues\": \"x\"}]", "docs/tasks/catalogue.json: rank 1: \"issues\" is not an array of strings" },
        .{ "[{\"rank\": 1, \"slug\": \"a\", \"question\": \"Q?\", \"status\": \"gap\", \"issues\": [1]}]", "docs/tasks/catalogue.json: rank 1: \"issues\" is not an array of strings" },
        .{ "[{\"rank\": 1, \"slug\": \"a\", \"question\": \"Q?\", \"status\": \"works\"}]", "docs/tasks/catalogue.json: rank 1: no \"forms\".\"python\".\"status\"" },
        .{ "[{\"rank\": 1, \"slug\": \"a\", \"question\": \"Q?\", \"status\": \"works\", \"forms\": {\"python\": 1}}]", "docs/tasks/catalogue.json: rank 1: no \"forms\".\"python\".\"status\"" },
        .{ "[{\"rank\": 1, \"slug\": \"a\", \"question\": \"Q?\", \"status\": \"works\", \"forms\": {\"python\": {\"status\": \"works\", \"issues\": {}}}}]", "docs/tasks/catalogue.json: rank 1: \"forms\".\"python\".\"issues\" is not an array of strings" },
    };
    for (cases) |c| {
        var in = inputs(&tasks);
        in.catalogue = c[0];
        try t.expectEqualStrings(c[1], try refusal(a, in));
    }
}

test "refuses a task directory not named after an entry with a Python page" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const page = [_]st.File{.{ .name = "page.md", .data = PAGE_2 }};
    for ([_][]const u8{ "+1-read-csv", "3-read-excel", "4-ts-only", "5-write-csv", "write-csv", "02-write-csv", "x-write-csv", "2-", "-2" }) |extra| {
        const two = try tree(a, PAGE_1, PAGE_2);
        const tasks = [_]st.Task{ two[0], two[1], .{ .name = extra, .files = &page } };
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "python/docs/tasks/{s}: not named <rank>-<slug> after a catalogue entry whose Python form works or is partial", .{extra}), try refusal(a, inputs(&tasks)));
    }
}

test "refuses an entry with a Python page whose directory is missing, or a directory without page.md" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const two = try tree(a, PAGE_1, PAGE_2);
    const one = [_]st.Task{two[0]};
    try t.expectEqualStrings("docs/tasks/catalogue.json: rank 2 write-csv: its Python form is shown, and python/docs/tasks has no 2-write-csv/", try refusal(a, inputs(&one)));
    const no_page = [_]st.Task{ two[0], .{ .name = "2-write-csv", .files = &.{.{ .name = "example.py", .data = "" }} } };
    try t.expectEqualStrings("python/docs/tasks/2-write-csv: no page.md", try refusal(a, inputs(&no_page)));
}

test "refuses a page whose title is not the question, or with no answer under it" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_][2][]const u8{
        .{ "", "python/docs/tasks/2-write-csv/page.md:1: the title is not \"# How do I write a CSV file?\", the catalogue's question" },
        .{ "# How do I write CSV?\n\nA.\n", "python/docs/tasks/2-write-csv/page.md:1: the title is not \"# How do I write a CSV file?\", the catalogue's question" },
        .{ "# How do I write a CSV file?\n", "python/docs/tasks/2-write-csv/page.md:2: no answer paragraph under the title" },
        .{ "# How do I write a CSV file?\n\n\n", "python/docs/tasks/2-write-csv/page.md:4: no answer paragraph under the title" },
        .{ "# How do I write a CSV file?\n\n## Notes\n", "python/docs/tasks/2-write-csv/page.md:3: no answer paragraph under the title" },
        .{ "# How do I write a CSV file?\n\n```python\n```\n", "python/docs/tasks/2-write-csv/page.md:3: no answer paragraph under the title" },
        .{ "# How do I write a CSV file?\n\n- a list\n", "python/docs/tasks/2-write-csv/page.md:3: no answer paragraph under the title" },
        .{ "# How do I write a CSV file?\n\n* a list\n", "python/docs/tasks/2-write-csv/page.md:3: no answer paragraph under the title" },
        .{ "# How do I write a CSV file?\n\n12. a list\n", "python/docs/tasks/2-write-csv/page.md:3: no answer paragraph under the title" },
        .{ "# How do I write a CSV file?\n\n> a quote\n", "python/docs/tasks/2-write-csv/page.md:3: no answer paragraph under the title" },
        .{ "# How do I write a CSV file?\n\n| a | table |\n", "python/docs/tasks/2-write-csv/page.md:3: no answer paragraph under the title" },
        .{ "# How do I write a CSV file?\n\n    indented\n", "python/docs/tasks/2-write-csv/page.md:3: no answer paragraph under the title" },
    };
    for (cases) |c| {
        const tasks = try tree(a, PAGE_1, c[0]);
        try t.expectEqualStrings(c[1], try refusal(a, inputs(&tasks)));
    }
}

test "refuses a comment, a reference definition or a link the copy cannot carry" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const top = "# How do I write a CSV file?\n\nAnswer.\n\n";
    const cases = [_][2][]const u8{
        .{ "<!-- a note -->\n", "python/docs/tasks/2-write-csv/page.md:5: an HTML comment the copy cannot carry: <!-- a note -->" },
        // The markers of the retired include model are comments like any other.
        .{ "<!-- not-tested: why -->\n", "python/docs/tasks/2-write-csv/page.md:5: an HTML comment the copy cannot carry: <!-- not-tested: why -->" },
        .{ RETIRED_INCLUDE ++ " example.py -->\n", "python/docs/tasks/2-write-csv/page.md:5: an HTML comment the copy cannot carry: " ++ RETIRED_INCLUDE ++ " example.py -->" },
        .{ RETIRED_INCLUDE ++ "\nexample.py -->\n", "python/docs/tasks/2-write-csv/page.md:5: an HTML comment over more than one line" },
        .{ "<!-- open\n", "python/docs/tasks/2-write-csv/page.md:5: an HTML comment over more than one line" },
        .{ "[r]: ../1-read-csv/page.md\n", "python/docs/tasks/2-write-csv/page.md:5: a reference definition (write the link inline)" },
        .{ "- [x](../1-read-csv/example.py)\n", "python/docs/tasks/2-write-csv/page.md:5: the link ../1-read-csv/example.py is neither a task page of python/docs/tasks at its rank nor a file of the page's own directory" },
        .{ "- [x](../9-read-csv/page.md)\n", "python/docs/tasks/2-write-csv/page.md:5: the link ../9-read-csv/page.md is neither a task page of python/docs/tasks at its rank nor a file of the page's own directory" },
        .{ "- [x](../3-read-excel/page.md)\n", "python/docs/tasks/2-write-csv/page.md:5: the link ../3-read-excel/page.md is neither a task page of python/docs/tasks at its rank nor a file of the page's own directory" },
        .{ "- [x](../page.md)\n", "python/docs/tasks/2-write-csv/page.md:5: the link ../page.md is neither a task page of python/docs/tasks at its rank nor a file of the page's own directory" },
        .{ "- [x](../1-nothing/page.md)\n", "python/docs/tasks/2-write-csv/page.md:5: the link ../1-nothing/page.md is neither a task page of python/docs/tasks at its rank nor a file of the page's own directory" },
        .{ "- [x](<../1-read-csv/page.md>)\n", "python/docs/tasks/2-write-csv/page.md:5: the link ../1-read-csv/page.md is not written `](../1-read-csv/page.md` once per link on its line (no `<...>`, no space after `(`, no code span with the same text)" },
        .{ "A `[y](../1-read-csv/page.md)` span and [x](../1-read-csv/page.md).\n", "python/docs/tasks/2-write-csv/page.md:5: the link ../1-read-csv/page.md is not written `](../1-read-csv/page.md` once per link on its line (no `<...>`, no space after `(`, no code span with the same text)" },
        .{ "- [x](../../docs/install.md)\n", "python/docs/tasks/2-write-csv/page.md:5: the link ../../docs/install.md is neither a task page of python/docs/tasks at its rank nor a file of the page's own directory" },
    };
    for (cases) |c| {
        const tasks = try tree(a, PAGE_1, try std.mem.concat(a, u8, &.{ top, c[0] }));
        try t.expectEqualStrings(c[1], try refusal(a, inputs(&tasks)));
    }
}

test "every refusal of every page is reported, and nothing is written" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tasks = try tree(a, "# Wrong\n", "# How do I write a CSV file?\n\nA [x](y.md) and [z](w.md).\n");
    var in = inputs(&tasks);
    in.head = "no title\n";
    const r = try st.build(a, in);
    try t.expectEqual(@as(usize, 0), r.outputs.len);
    const want = [_][]const u8{
        "python/docs/tasks/llms_head.md:1: the first line is not `# ` and the site's name",
        "python/docs/tasks/1-read-csv/page.md:1: the title is not \"# How do I read a CSV file?\", the catalogue's question",
        "python/docs/tasks/2-write-csv/page.md:3: the link y.md is neither a task page of python/docs/tasks at its rank nor a file of the page's own directory",
        "python/docs/tasks/2-write-csv/page.md:3: the link w.md is neither a task page of python/docs/tasks at its rank nor a file of the page's own directory",
    };
    try t.expectEqual(want.len, r.refusals.len);
    for (want, r.refusals) |w, got| try t.expectEqualStrings(w, got);
}

// Rank 1's page in the form docblocks reads: it links its own files, and a
// fence it does not run says `ignore (<why>)`.
const PAGE_LINKED =
    \\# How do I read a CSV file?
    \\
    \\Read it with `komira.read_csv`.
    \\
    \\The program is [example.py](example.py); it prints
    \\[expected_output.txt](expected_output.txt) and [example.py](example.py) again.
    \\
    \\## Notes
    \\
    \\- See [the program](example.py) and [writing one](../2-write-csv/page.md).
    \\
    \\```python ignore (needs a server, which the check does not have)
    \\connect()
    \\```
    \\
;

const COPY_LINKED =
    \\# How do I read a CSV file?
    \\
    \\Read it with `komira.read_csv`.
    \\
    \\The program is [example.py](https://komira.dev/tasks/read-csv/example.py); it prints
    \\[expected_output.txt](https://komira.dev/tasks/read-csv/expected_output.txt) and [example.py](https://komira.dev/tasks/read-csv/example.py) again.
    \\
    \\````python
    \\print("```")
    \\````
    \\
    \\```text
    \\1
    \\```
    \\
    \\## Notes
    \\
    \\- See [the program](https://komira.dev/tasks/read-csv/example.py) and [writing one](https://komira.dev/tasks/write-csv/).
    \\
    \\````python
    \\print("```")
    \\````
    \\
    \\Not run by komira's tests: needs a server, which the check does not have.
    \\```python
    \\connect()
    \\```
    \\
;

test "a page that links its files: each link is the file's URL, the file follows its block, and the files are written beside the copy" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const example = "print(\"```\")\n";
    const tasks = [_]st.Task{
        .{ .name = "1-read-csv", .files = &.{
            .{ .name = "example.py", .data = example },
            .{ .name = "expected_output.txt", .data = "1\n" },
            .{ .name = "page.md", .data = PAGE_LINKED },
        } },
        .{ .name = "2-write-csv", .files = &.{.{ .name = "page.md", .data = PAGE_2 }} },
    };
    const r = try st.build(a, inputs(&tasks));
    try t.expectEqual(@as(usize, 0), r.refusals.len);
    const paths = [_][]const u8{ "tasks/read-csv/index.md", "tasks/read-csv/example.py", "tasks/read-csv/expected_output.txt", "tasks/write-csv/index.md", "llms.txt", "llms-full.txt", "sitemap.xml", "robots.txt" };
    try t.expectEqual(paths.len, r.outputs.len);
    for (paths, r.outputs) |p, o| try t.expectEqualStrings(p, o.path);
    // The first block links example.py twice and shows it once; a fence
    // holding a run of three backticks is four long.
    const copy = try output(r, "tasks/read-csv/index.md");
    try t.expectEqualStrings(COPY_LINKED, copy);
    try t.expectEqualStrings(example, try output(r, "tasks/read-csv/example.py"));
    try t.expectEqualStrings("1\n", try output(r, "tasks/read-csv/expected_output.txt"));
    // The answer is the first paragraph, and the sitemap names pages alone.
    const llms = try output(r, "llms.txt");
    try t.expect(std.mem.indexOf(u8, llms, "- [How do I read a CSV file?](https://komira.dev/tasks/read-csv/index.md): Read it with `komira.read_csv`.\n") != null);
    try t.expectEqualStrings(SITEMAP, try output(r, "sitemap.xml"));
    // llms-full.txt carries the copy, the files in it.
    try t.expect(std.mem.indexOf(u8, try output(r, "llms-full.txt"), "```text\n1\n```\n\n### Notes\n") != null);
}

test "a link to page.md, to a file the directory does not hold, or to a file of another directory is refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const top = "# How do I read a CSV file?\n\nAnswer.\n\n";
    const cases = [_][2][]const u8{
        .{ "[me](page.md)\n", "python/docs/tasks/1-read-csv/page.md:5: the link page.md is neither a task page of python/docs/tasks at its rank nor a file of the page's own directory" },
        .{ "[out](expected_output.txt)\n", "python/docs/tasks/1-read-csv/page.md:5: the link expected_output.txt is neither a task page of python/docs/tasks at its rank nor a file of the page's own directory" },
        .{ "[it](./example.py)\n", "python/docs/tasks/1-read-csv/page.md:5: the link ./example.py is neither a task page of python/docs/tasks at its rank nor a file of the page's own directory" },
        .{ "[it](<example.py>)\n", "python/docs/tasks/1-read-csv/page.md:5: the link example.py is not written `](example.py` once per link on its line (no `<...>`, no space after `(`, no code span with the same text)" },
    };
    for (cases) |c| {
        const tasks = try tree(a, try std.mem.concat(a, u8, &.{ top, c[0] }), PAGE_2);
        try t.expectEqualStrings(c[1], try refusal(a, inputs(&tasks)));
    }
}

test "a fence whose ignore has no reason in parentheses, and a file with no final line feed, are copied as they are" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tasks = [_]st.Task{
        .{ .name = "1-read-csv", .files = &.{
            .{ .name = "example.py", .data = "print(1)" },
            .{ .name = "page.md", .data = "# How do I read a CSV file?\n\nSee [example.py](example.py)\n```python ignore\nx\n```\n```text x) ignore (\ny\n```\n```text ignore (no close\nz\n```\n" },
        } },
        .{ .name = "2-write-csv", .files = &.{.{ .name = "page.md", .data = PAGE_2 }} },
    };
    const r = try st.build(a, inputs(&tasks));
    try t.expectEqual(@as(usize, 0), r.refusals.len);
    try t.expectEqualStrings("# How do I read a CSV file?\n\nSee [example.py](https://komira.dev/tasks/read-csv/example.py)\n\n```python\nprint(1)\n```\n```python ignore\nx\n```\n```text x) ignore (\ny\n```\n```text ignore (no close\nz\n```\n", try output(r, "tasks/read-csv/index.md"));
}

test "the fence word of a linked file comes from its extension" {
    try t.expectEqualStrings("python", st.fenceWord("example.py"));
    try t.expectEqualStrings("sql", st.fenceWord("example.sql"));
    try t.expectEqualStrings("typescript", st.fenceWord("example.ts"));
    try t.expectEqualStrings("mojo", st.fenceWord("example.mojo"));
    try t.expectEqualStrings("text", st.fenceWord("expected_output.txt"));
    try t.expectEqualStrings("text", st.fenceWord("data.csv"));
}

test "a link with a title, two links to one page, and an answer opening with a number are carried" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tasks = try tree(a, PAGE_1, "# How do I write a CSV file?\n\n12 rows: see [a](../1-read-csv/page.md \"t\") and [b](../1-read-csv/page.md).\n");
    const r = try st.build(a, inputs(&tasks));
    try t.expectEqual(@as(usize, 0), r.refusals.len);
    try t.expectEqualStrings("# How do I write a CSV file?\n\n12 rows: see [a](https://komira.dev/tasks/read-csv/ \"t\") and [b](https://komira.dev/tasks/read-csv/).\n", try output(r, "tasks/write-csv/index.md"));
}

test "baseOk, pageOk and slugOk" {
    try t.expect(st.baseOk("https://komira.dev"));
    try t.expect(st.baseOk("https://docs-1.komira.dev"));
    try t.expect(!st.baseOk("https://komira.dev/x"));
    try t.expect(st.pageOk("/"));
    try t.expect(st.pageOk("/reference/python-3/"));
    try t.expect(!st.pageOk(""));
    try t.expect(st.slugOk("a1-b2"));
    try t.expect(!st.slugOk(""));
    try t.expect(!st.slugOk("a-"));
    try t.expect(!st.slugOk("a_b"));
}
