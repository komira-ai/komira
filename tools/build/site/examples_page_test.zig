//! The examples page and the pages of single examples: the filter, the
//! previews, the words of the code, the gap tags, the links and the
//! breadcrumb.

const std = @import("std");
const site = @import("site.zig");
const sub = @import("subset.zig");
const examples = @import("examples.zig");
const fixture = @import("fixture.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;
const has = fixture.has;

test "the examples page: the title, the filter, a chip per category, and every entry in rank order" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    const html = fixture.fileOf(r, "examples/index.html");
    try has(html, "<title>Examples - komira</title>");
    try has(html, "<link rel=\"canonical\" href=\"https://example.test/examples/\">");
    try has(html, "<a href=\"/examples/\" aria-current=\"page\">Examples</a>");
    try has(html, "<h1>Examples</h1>\n<p>The data-analysis examples people ask for most often");
    try has(html, "<div class=\"filters\" data-filters>\n<input type=\"search\" data-filter placeholder=\"Search examples\" aria-label=\"Search examples\">\n");
    try has(html, "<button type=\"button\" class=\"chip\" data-category=\"\" aria-pressed=\"true\">All</button>\n" ++
        "<button type=\"button\" class=\"chip\" data-category=\"Aggregate\" aria-pressed=\"false\">Aggregate</button>\n" ++
        "<button type=\"button\" class=\"chip\" data-category=\"Nested/JSON\" aria-pressed=\"false\">Nested/JSON</button>\n" ++
        "<button type=\"button\" class=\"chip\" data-category=\"Read\" aria-pressed=\"false\">Read</button>\n" ++
        "<button type=\"button\" class=\"chip\" data-category=\"Write\" aria-pressed=\"false\">Write</button>\n");
    const one = std.mem.indexOf(u8, html, "<span class=\"rank\">1</span>").?;
    const two = std.mem.indexOf(u8, html, "<span class=\"rank\">2</span>").?;
    const three = std.mem.indexOf(u8, html, "<span class=\"rank\">3</span>").?;
    const four = std.mem.indexOf(u8, html, "<span class=\"rank\">4</span>").?;
    try t.expect(one < two and two < three and three < four);
}

test "an entry with a page: its category and status, the words of its code, a preview of the code and of the output, and the link to its page" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    const html = fixture.fileOf(r, "examples/index.html");
    try has(html, "<article class=\"example\" data-example data-category=\"Read\" data-status=\"works\" data-words=\"and as csv df head import komira kpl pl read_csv scan_csv select session sql with\">\n" ++
        "<h2><span class=\"rank\">1</span> <a href=\"/examples/read-csv-file/\">How do I read a CSV file?</a></h2>\n" ++
        "<p class=\"meta\"><span class=\"tag\">Read</span> <span class=\"tag\">works</span></p>\n" ++
        "<div class=\"code preview\"><pre><code class=\"language-python\">import komira\nimport komira.pl as kpl\n");
    try has(html, "kpl.scan_csv(&quot;x&quot;)\n</code></pre></div>\n<div class=\"code preview\"><pre><code class=\"language-text\">[{&#39;a&#39;: 1}]\n</code></pre></div>\n" ++
        "<p><a href=\"/examples/read-csv-file/\">Open the example</a></p>\n</article>\n");
    try has(html, "data-category=\"Write\" data-status=\"partial\" data-words=\"print\"");
    try t.expect(!std.mem.containsAtLeast(u8, html, 1, "class=\"code preview\"><button"));
    try t.expect(!std.mem.containsAtLeast(u8, html, 1, "class=\"cut\""));
}

test "a gap is tagged not yet and specified, links its issues, and has no preview or words" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    const html = fixture.fileOf(r, "examples/index.html");
    try has(html, "<article class=\"example\" data-example data-category=\"Nested/JSON\" data-status=\"gap\">\n<h2><span class=\"rank\">4</span> How do I read nested JSON?</h2>\n" ++
        "<p class=\"meta\"><span class=\"tag\">Nested/JSON</span> <span class=\"tag\">not yet</span> <span class=\"tag\">specified</span> " ++
        "<a href=\"https://github.com/komira-ai/komira/issues/9\">komira-ai/komira#9</a></p>\n</article>\n");
}

test "the twin of the examples page has a section per entry with its fences" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    const md = fixture.fileOf(r, "examples/index.md");
    try has(md, "# Examples\n\nThe data-analysis examples people ask for most often");
    try has(md, "## 1. [How do I read a CSV file?](/examples/read-csv-file/)\n\nRead, works\n\n```python\nimport komira\n");
    try has(md, "```text\n[{'a': 1}]\n```\n\n## 2. [How do I group by a column and sum another column?](/examples/group-by-column-and-sum/)\n");
    try has(md, "## 4. How do I read nested JSON?\n\nNested/JSON, not yet, specified [komira-ai/komira#9](https://github.com/komira-ai/komira/issues/9)\n");
}

test "a long example is cut at the twelfth line and its output at the sixth, each ending in a marked line" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var code = std.ArrayList(u8).empty;
    var output = std.ArrayList(u8).empty;
    for (1..16) |n| try code.appendSlice(a, try std.fmt.allocPrint(a, "line_{d} = {d}\n", .{ n, n }));
    for (1..9) |n| try output.appendSlice(a, try std.fmt.allocPrint(a, "out {d}\n", .{n}));
    const files = [_]sub.File{
        .{ .name = "example.py", .data = code.items },
        .{ .name = "expected_output.txt", .data = output.items },
        .{ .name = "page.md", .data = fixture.GROUP_PAGE },
    };
    var tasks = try a.dupe(site.TaskDir, &fixture.TASKS);
    tasks[1].files = &files;
    var in = fixture.input();
    in.tasks = tasks;
    const r = try fixture.built(a, in);
    const html = fixture.fileOf(r, "examples/index.html");
    try has(html, "line_12 = 12\n<span class=\"cut\">…</span>\n</code></pre></div>\n");
    try has(html, "out 6\n<span class=\"cut\">…</span>\n</code></pre></div>\n");
    try t.expect(!std.mem.containsAtLeast(u8, html, 1, "line_13 = 13"));
    try t.expect(!std.mem.containsAtLeast(u8, html, 1, "out 7"));
    // The words of the whole code are still there for the filter.
    try has(html, " line_13 ");
    const md = fixture.fileOf(r, "examples/index.md");
    try has(md, "line_12 = 12\n…\n```\n\n```text\nout 1\n");
    try has(md, "out 6\n…\n```\n");
    try t.expect(!std.mem.containsAtLeast(u8, md, 1, "line_13"));
    // The whole example is on its own page.
    try has(fixture.fileOf(r, "examples/group-by-column-and-sum/index.html"), "line_15 = 15\n</code>");
}

test "a preview is the first lines at a line boundary, and is cut only when lines remain" {
    const a = examples.preview("a\nb\nc\n", 2);
    try t.expectEqualStrings("a\nb\n", a.body);
    try t.expect(a.cut);
    const b = examples.preview("a\nb\n", 2);
    try t.expectEqualStrings("a\nb\n", b.body);
    try t.expect(!b.cut);
    const c = examples.preview("a\nb", 5);
    try t.expectEqualStrings("a\nb", c.body);
    try t.expect(!c.cut);
    const d = examples.preview("", 3);
    try t.expectEqualStrings("", d.body);
    try t.expect(!d.cut);
    const e = examples.preview("a\nb\nc", 2);
    try t.expectEqualStrings("a\nb\n", e.body);
    try t.expect(e.cut);
}

test "the words of code are lower case, at least two bytes, once each and sorted" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const w = try examples.words(arena.allocator(), "df = Komira.read_csv('a.csv')\nDF.head(x, 10)\n");
    try t.expectEqualStrings("10 csv df head komira read_csv", w);
    try t.expectEqualStrings("", try examples.words(arena.allocator(), "a = 1\n"));
}

test "an example's page has the breadcrumb Examples > category and links to the other examples by their addresses" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    const html = fixture.fileOf(r, "examples/group-by-column-and-sum/index.html");
    try has(html, "<nav class=\"crumbs\" aria-label=\"Breadcrumb\"><a href=\"/examples/\">Examples</a> &gt; <a href=\"/examples/#category=Aggregate\">Aggregate</a></nav>\n");
    try has(fixture.fileOf(r, "examples/read-csv-file/index.html"), "see <a href=\"/examples/group-by-column-and-sum/\">grouping</a>.");
    try has(fixture.fileOf(r, "examples/read-csv-file/index.html"), "<li><a href=\"/examples/group-by-column-and-sum/#notes\">How do I group?</a></li>");
    try t.expect(!std.mem.containsAtLeast(u8, fixture.fileOf(r, "examples/read-csv-file/index.html"), 1, "/tasks/"));
}
