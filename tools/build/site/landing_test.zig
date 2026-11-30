//! The landing page: the hero, the install box, the buttons, "See it work",
//! the performance section and the first examples, as HTML and as Markdown.

const std = @import("std");
const site = @import("site.zig");
const fixture = @import("fixture.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;
const has = fixture.has;

test "the landing page's head and hero: title, description, canonical and the hero text" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    const html = fixture.fileOf(r, "index.html");
    try has(html, "<title>komira</title>");
    try has(html, "<meta name=\"description\" content=\"SQL and DataFrames over your files, from Python. No server.\">");
    try has(html, "<link rel=\"canonical\" href=\"https://example.test/\">");
    try has(html, "<link rel=\"alternate\" type=\"text/markdown\" href=\"/index.md\">");
    try has(html, "<main id=\"main\">\n<h1>SQL and DataFrames over your files, from Python. No server.</h1>\n<p>Query CSV, JSON and Parquet files in-process.</p>\n");
}

test "the install box is a section with the pip line, its copy button and the platforms, and has no language tab" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    const html = fixture.fileOf(r, "index.html");
    try has(html, "<section class=\"install\">\n<div class=\"code\"><button type=\"button\" data-copy>Copy</button><pre><code class=\"language-sh\">pip install komira\n</code></pre></div>\n" ++
        "<p>Linux x86_64 and macOS arm64, CPython 3.11 to 3.14</p>\n</section>\n");
    const start = std.mem.indexOf(u8, html, "<section class=\"install\">").?;
    const end = std.mem.indexOfPos(u8, html, start, "</section>").?;
    const box = html[start..end];
    try t.expect(!std.mem.containsAtLeast(u8, box, 1, "data-tab"));
    try t.expect(!std.mem.containsAtLeast(u8, box, 1, "role=\"tab"));
    try t.expectEqual(@as(usize, 2), std.mem.count(u8, html, "language-sh"));
}

test "the buttons go to the install page and the examples page" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    try has(fixture.fileOf(r, "index.html"), "<p class=\"buttons\"><a class=\"button primary\" href=\"/install/\">Get started</a> <a class=\"button\" href=\"/examples/\">Browse examples</a></p>\n");
}

test "See it work is three tabs, SQL, pandas and polars, each a whole program with its whole output, then the run note" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    const html = fixture.fileOf(r, "index.html");
    try has(html, "<h2 id=\"see-it-work\">See it work</h2>\n<p>Group by a column and sum another, written as SQL, as pandas and as polars. Each tab is a whole program that makes its own input, with what it prints.</p>\n");
    try has(html, "<div class=\"tabs\" data-tabs>\n<div class=\"tablist\" role=\"tablist\" data-tablist>" ++
        "<button type=\"button\" role=\"tab\" data-tab=\"sql\" aria-selected=\"true\">SQL</button>" ++
        "<button type=\"button\" role=\"tab\" data-tab=\"pandas\" aria-selected=\"false\">pandas</button>" ++
        "<button type=\"button\" role=\"tab\" data-tab=\"polars\" aria-selected=\"false\">polars</button></div>\n");
    try has(html, "<section class=\"tab-panel\" data-panel=\"sql\">\n<h3 id=\"sql\">SQL</h3>\n" ++
        "<div class=\"code\"><button type=\"button\" data-copy>Copy</button><pre><code class=\"language-python\">import komira\nprint(&quot;a &lt; b&quot;)\n</code></pre></div>\n" ++
        "<p>Output:</p>\n<div class=\"code\"><pre><code class=\"language-text\">sql 1\n</code></pre></div>\n</section>\n");
    try has(html, "<section class=\"tab-panel\" data-panel=\"pandas\">\n<h3 id=\"pandas\">pandas</h3>\n");
    try has(html, "<pre><code class=\"language-text\">pandas 2\n</code></pre></div>\n</section>\n");
    try has(html, "<section class=\"tab-panel\" data-panel=\"polars\">\n<h3 id=\"polars\">polars</h3>\n");
    try has(html, "<pre><code class=\"language-text\">polars 3\n</code></pre></div>\n</section>\n</div>\n<p>Run on Linux x86_64 and macOS arm64 by the build of this page.</p>\n");
    // Without a script the three panels are in the page, in this order.
    const sql = std.mem.indexOf(u8, html, "data-panel=\"sql\"").?;
    const pandas = std.mem.indexOf(u8, html, "data-panel=\"pandas\"").?;
    const polars = std.mem.indexOf(u8, html, "data-panel=\"polars\"").?;
    try t.expect(sql < pandas and pandas < polars);
    try t.expectEqual(@as(usize, 5), std.mem.count(u8, html, "data-copy>Copy"));
}

test "the performance section follows See it work and shows the median of each task and library, with a link to the page" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    const html = fixture.fileOf(r, "index.html");
    try has(html, "<h2 id=\"performance\">Performance</h2>\n<p>pandas, polars and komira on the same tasks.</p>\n<p>Median milliseconds over 1000000 rows, run on 2026-11-29.</p>\n");
    try has(html, "<thead><tr><th>Task</th><th>komira</th><th>pandas</th><th>polars</th></tr></thead>\n<tbody>\n<tr><td>Read a CSV file</td><td>1.5</td><td>3.5</td><td>2.5</td></tr>\n");
    try has(html, "<tr><td>Write a Parquet file</td><td>1.5</td><td>3.5</td><td>2.5</td></tr>\n</tbody>\n</table></div>\n<p><a href=\"/performance/\">The method, every number and how to run it again</a></p>\n");
    const see = std.mem.indexOf(u8, html, "id=\"see-it-work\"").?;
    const perf = std.mem.indexOf(u8, html, "id=\"performance\"").?;
    const want = std.mem.indexOf(u8, html, "id=\"what-do-you-want-to-do\"").?;
    try t.expect(see < perf and perf < want);
}

test "without a recorded run the landing page's performance section says so and shows no numbers" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    var in = fixture.input();
    in.results = null;
    const r = try fixture.built(arena.allocator(), in);
    const html = fixture.fileOf(r, "index.html");
    try has(html, "<h2 id=\"performance\">Performance</h2>\n<p>pandas, polars and komira on the same tasks.</p>\n<p>No run is recorded yet, so no numbers are shown.</p>\n<p><a href=\"/performance/\">");
    try t.expect(!std.mem.containsAtLeast(u8, html, 1, "Median milliseconds"));
    try t.expect(!std.mem.containsAtLeast(u8, html, 1, "<table>"));
}

test "the first examples are listed in rank order, only those with a page, then the closing install line" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    const html = fixture.fileOf(r, "index.html");
    try has(html, "<h2 id=\"what-do-you-want-to-do\">What do you want to do?</h2>\n<ul>\n<li><a href=\"/examples/read-csv-file/\">How do I read a CSV file?</a></li>\n<li><a href=\"/examples/group-by-column-and-sum/\">How do I group by a column and sum another column?</a></li>\n<li><a href=\"/examples/write-table-csv-file/\">How do I write a table to a CSV file?</a></li>\n</ul>\n<p><a href=\"/examples/\">All examples</a></p>\n");
    try t.expect(!std.mem.containsAtLeast(u8, html, 1, "read nested JSON"));
    try t.expect(std.mem.endsWith(u8, fixture.fileOf(r, "index.md"), "[All examples](/examples/)\n\n```sh\npip install komira\n```\n"));
}

test "the landing page lists only the first examples of the catalogue that have a page" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var entries = std.ArrayList(u8).empty;
    var folders = std.ArrayList(site.TaskDir).empty;
    try entries.appendSlice(a, "[");
    for (1..11) |n| {
        if (n > 1) try entries.appendSlice(a, ",");
        try entries.appendSlice(a, try std.fmt.allocPrint(a, "{{\"rank\": {d}, \"slug\": \"task-{d}\", \"category\": \"Read\", \"question\": \"Question {d}?\", \"status\": \"works\"}}", .{ n, n, n }));
        const page = try std.fmt.allocPrint(a, "# Question {d}?\n\n<!-- include example.py -->\n```python\nx\n```\n", .{n});
        const files = try a.alloc(@import("subset.zig").File, 3);
        files[0] = .{ .name = "example.py", .data = "print(1)\n" };
        files[1] = .{ .name = "expected_output.txt", .data = "1\n" };
        files[2] = .{ .name = "page.md", .data = page };
        try folders.append(a, .{ .folder = try std.fmt.allocPrint(a, "{d}-task-{d}", .{ n, n }), .files = files });
    }
    try entries.appendSlice(a, "]");
    var in = fixture.input();
    in.catalogue = entries.items;
    in.tasks = folders.items;
    in.install = "# Install\n";
    in.names = "";
    const r = try fixture.built(a, in);
    const home = fixture.fileOf(r, "index.md");
    try has(home, "- [Question 8?](/examples/task-8/)\n");
    try t.expect(!std.mem.containsAtLeast(u8, home, 1, "Question 9?"));
}

test "the landing page's Markdown twin" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    const want = "# SQL and DataFrames over your files, from Python. No server.\n\nQuery CSV, JSON and Parquet files in-process.\n\n" ++
        "```sh\npip install komira\n```\n\nLinux x86_64 and macOS arm64, CPython 3.11 to 3.14\n\n" ++
        "[Get started](/install/) - [Browse examples](/examples/)\n\n## See it work\n\n" ++
        "Group by a column and sum another, written as SQL, as pandas and as polars. Each tab is a whole program that makes its own input, with what it prints.\n\n" ++
        "### SQL\n\n```python\n" ++ fixture.SQL_EXAMPLE ++ "```\n\nOutput:\n\n```text\nsql 1\n```\n\n" ++
        "### pandas\n\n```python\n" ++ fixture.PANDAS_EXAMPLE ++ "```\n\nOutput:\n\n```text\npandas 2\n```\n\n" ++
        "### polars\n\n```python\n" ++ fixture.POLARS_EXAMPLE ++ "```\n\nOutput:\n\n```text\npolars 3\n```\n\n" ++
        "Run on Linux x86_64 and macOS arm64 by the build of this page.\n\n" ++
        "## Performance\n\npandas, polars and komira on the same tasks.\n\nMedian milliseconds over 1000000 rows, run on 2026-11-29.\n\n" ++
        "| Task | komira | pandas | polars |\n| --- | --- | --- | --- |\n| Read a CSV file | 1.5 | 3.5 | 2.5 |\n| Filter rows | 1.5 | 3.5 | 2.5 |\n" ++
        "| Group by a column and sum another | 1.5 | 3.5 | 2.5 |\n| Join two tables on a key | 1.5 | 3.5 | 2.5 |\n| Write a Parquet file | 1.5 | 3.5 | 2.5 |\n\n" ++
        "[The method, every number and how to run it again](/performance/)\n\n## What do you want to do?\n\n" ++
        "- [How do I read a CSV file?](/examples/read-csv-file/)\n- [How do I group by a column and sum another column?](/examples/group-by-column-and-sum/)\n- [How do I write a table to a CSV file?](/examples/write-table-csv-file/)\n\n" ++
        "[All examples](/examples/)\n\n```sh\npip install komira\n```\n";
    try t.expectEqualStrings(want, fixture.fileOf(r, "index.md"));
}
