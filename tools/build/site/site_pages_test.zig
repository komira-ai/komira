//! The pages of the site, as HTML and as their Markdown twins.

const std = @import("std");
const site = @import("site.zig");
const fixture = @import("fixture.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;
const has = fixture.has;

test "the home page: the hero, the install line with its platforms, the buttons, the example and its output, the first tasks, the closing install line" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try fixture.built(a, fixture.input());
    const html = fixture.fileOf(r, "index.html");
    try has(html, "<title>komira</title>");
    try has(html, "<meta name=\"description\" content=\"SQL and DataFrames over your files, from Python. No server.\">");
    try has(html, "<link rel=\"canonical\" href=\"https://example.test/\">");
    try has(html, "<link rel=\"alternate\" type=\"text/markdown\" href=\"/index.md\">");
    try has(html, "<main id=\"main\">\n<h1>SQL and DataFrames over your files, from Python. No server.</h1>\n<p>Query CSV, JSON and Parquet files in-process.</p>\n");
    try has(html, "<div class=\"code\"><button type=\"button\" data-copy>Copy</button><pre><code class=\"language-sh\">pip install komira\n</code></pre></div>\n<p>Linux x86_64 and macOS arm64, CPython 3.11 to 3.14</p>\n");
    try has(html, "<p class=\"buttons\"><a class=\"button primary\" href=\"/install/\">Get started</a> <a class=\"button\" href=\"/tasks/\">Browse tasks</a></p>\n");
    try has(html, "<h2 id=\"see-it-work\">See it work</h2>\n<p>One program, and what it prints.</p>\n<p><a href=\"/tasks/read-csv-file/\">How do I read a CSV file?</a></p>\n");
    try has(html, "<pre><code class=\"language-python\">import komira\nimport komira.pl as kpl\n");
    try has(html, "s.sql(&quot;select 1 &lt; 2 and &#39;a&amp;b&#39;&quot;)");
    try has(html, "<p>Output:</p>\n<div class=\"code\"><button type=\"button\" data-copy>Copy</button><pre><code class=\"language-text\">[{&#39;a&#39;: 1}]\n</code></pre></div>\n");
    try has(html, "<p>Run on Linux x86_64 and macOS arm64 by the build of this page.</p>\n");
    try has(html, "<h2 id=\"what-do-you-want-to-do\">What do you want to do?</h2>\n<ul>\n<li><a href=\"/tasks/read-csv-file/\">How do I read a CSV file?</a></li>\n<li><a href=\"/tasks/group-by-column-and-sum/\">How do I group by a column and sum another column?</a></li>\n<li><a href=\"/tasks/write-table-csv-file/\">How do I write a table to a CSV file?</a></li>\n</ul>\n<p><a href=\"/tasks/\">All tasks</a></p>\n");
    try t.expect(!std.mem.containsAtLeast(u8, html, 1, "read nested JSON"));
    try t.expectEqual(@as(usize, 2), std.mem.count(u8, html, "language-sh"));
}

test "the home page's Markdown twin" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try fixture.built(a, fixture.input());
    const want = "# SQL and DataFrames over your files, from Python. No server.\n\nQuery CSV, JSON and Parquet files in-process.\n\n" ++
        "```sh\npip install komira\n```\n\nLinux x86_64 and macOS arm64, CPython 3.11 to 3.14\n\n" ++
        "[Get started](/install/) - [Browse tasks](/tasks/)\n\n## See it work\n\nOne program, and what it prints.\n\n" ++
        "[How do I read a CSV file?](/tasks/read-csv-file/)\n\n```python\n" ++ fixture.READ_CSV_EXAMPLE ++ "```\n\nOutput:\n\n```text\n[{'a': 1}]\n```\n\n" ++
        "Run on Linux x86_64 and macOS arm64 by the build of this page.\n\n## What do you want to do?\n\n" ++
        "- [How do I read a CSV file?](/tasks/read-csv-file/)\n- [How do I group by a column and sum another column?](/tasks/group-by-column-and-sum/)\n- [How do I write a table to a CSV file?](/tasks/write-table-csv-file/)\n\n" ++
        "[All tasks](/tasks/)\n\n```sh\npip install komira\n```\n";
    try t.expectEqualStrings(want, fixture.fileOf(r, "index.md"));
}

test "the home page lists only the first tasks of the catalogue that have a page" {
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
    in.home = "# Hero\n\nsee-it-work: task-1\n";
    in.install = "# Install\n";
    in.names = "";
    const r = try fixture.built(a, in);
    const home = fixture.fileOf(r, "index.md");
    try has(home, "- [Question 8?](/tasks/task-8/)\n");
    try t.expect(!std.mem.containsAtLeast(u8, home, 1, "Question 9?"));
}

test "the install page: its text, the example where the line stands, and the platform table" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try fixture.built(a, fixture.input());
    const html = fixture.fileOf(r, "install/index.html");
    try has(html, "<title>Install - komira</title>");
    try has(html, "<link rel=\"canonical\" href=\"https://example.test/install/\">");
    try has(html, "<a href=\"/install/\" aria-current=\"page\">Install</a>");
    try has(html, "<h1>Install</h1>\n<div class=\"code\"><pre><code class=\"language-sh\">pip install komira\n</code></pre></div>\n<p><a href=\"/tasks/read-csv-file/\">How do I read a CSV file?</a></p>\n");
    try has(html, "<p>Run on Linux x86_64 and macOS arm64 by the build of this page.</p>\n<div class=\"table\"><table>\n<thead><tr><th>Platform</th><th>Python</th></tr></thead>\n");
    try has(html, "<tr><td>macOS arm64</td><td>3.11 to 3.14</td></tr>\n");
    const md = fixture.fileOf(r, "install/index.md");
    try has(md, "# Install\n\n```sh\npip install komira\n```\n\n[How do I read a CSV file?](/tasks/read-csv-file/)\n\n```python\nimport komira\n");
    try has(md, "| Platform | Python |\n| --- | --- |\n| Linux x86_64 | 3.11 to 3.14 |\n");
}

test "an install page with no see-it-work line is its text alone" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var in = fixture.input();
    in.install = "# Install\n\nRun `pip install komira`.\n";
    const r = try fixture.built(a, in);
    try t.expectEqualStrings("# Install\n\nRun `pip install komira`.\n", fixture.fileOf(r, "install/index.md"));
}

test "the catalogue page: the filter, a chip per category, every task in rank order, a gap tagged not yet and specified with its issue" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try fixture.built(a, fixture.input());
    const html = fixture.fileOf(r, "tasks/index.html");
    try has(html, "<title>Common tasks - komira</title>");
    try has(html, "<div class=\"filters\" data-filters>\n<input type=\"search\" data-filter placeholder=\"Filter tasks\" aria-label=\"Filter tasks\">\n");
    try has(html, "<button type=\"button\" class=\"chip\" data-category=\"\" aria-pressed=\"true\">All</button>\n" ++
        "<button type=\"button\" class=\"chip\" data-category=\"Aggregate\" aria-pressed=\"false\">Aggregate</button>\n" ++
        "<button type=\"button\" class=\"chip\" data-category=\"Nested/JSON\" aria-pressed=\"false\">Nested/JSON</button>\n" ++
        "<button type=\"button\" class=\"chip\" data-category=\"Read\" aria-pressed=\"false\">Read</button>\n" ++
        "<button type=\"button\" class=\"chip\" data-category=\"Write\" aria-pressed=\"false\">Write</button>\n");
    try has(html, "<table data-catalogue>\n<thead><tr><th>Rank</th><th>Task</th><th>Category</th><th>Status</th></tr></thead>\n<tbody>\n");
    try has(html, "<tr data-category=\"Read\" data-status=\"works\"><td>1</td><td><a href=\"/tasks/read-csv-file/\">How do I read a CSV file?</a></td><td>Read</td><td>works</td></tr>\n");
    try has(html, "<tr data-category=\"Write\" data-status=\"partial\"><td>3</td><td><a href=\"/tasks/write-table-csv-file/\">How do I write a table to a CSV file?</a></td><td>Write</td><td>partial " ++
        "<a href=\"https://github.com/komira-ai/komira/issues/2374\">komira-ai/komira#2374</a> <a href=\"https://github.com/komira-ai/komira/issues/2322\">komira-ai/komira#2322</a></td></tr>\n");
    try has(html, "<tr data-category=\"Nested/JSON\" data-status=\"gap\"><td>4</td><td>How do I read nested JSON?</td><td>Nested/JSON</td>" ++
        "<td><span class=\"tag\">not yet</span> <span class=\"tag\">specified</span> <a href=\"https://github.com/komira-ai/komira/issues/9\">komira-ai/komira#9</a></td></tr>\n");
    const md = fixture.fileOf(r, "tasks/index.md");
    try has(md, "# Common tasks\n\nThe data-analysis tasks people do most often");
    try has(md, "| Rank | Task | Category | Status |\n| --- | --- | --- | --- |\n| 1 | [How do I read a CSV file?](/tasks/read-csv-file/) | Read | works |\n");
    try has(md, "| 4 | How do I read nested JSON? | Nested/JSON | not yet, specified [komira-ai/komira#9](https://github.com/komira-ai/komira/issues/9) |\n");
}

test "a task page: breadcrumb, the question, the files' bytes with copy buttons, the run note, the uses, notes with a table of contents, related tasks" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try fixture.built(a, fixture.input());
    const html = fixture.fileOf(r, "tasks/read-csv-file/index.html");
    try has(html, "<title>How do I read a CSV file? - komira</title>");
    try has(html, "<meta name=\"description\" content=\"Call komira.read_csv(path); to group it, see grouping.\">");
    try has(html, "<link rel=\"canonical\" href=\"https://example.test/tasks/read-csv-file/\">");
    try has(html, "<link rel=\"alternate\" type=\"text/markdown\" href=\"/tasks/read-csv-file/index.md\">");
    try has(html, "<a href=\"/tasks/\" aria-current=\"page\">Tasks</a>");
    try has(html, "<main id=\"main\">\n<nav class=\"crumbs\" aria-label=\"Breadcrumb\"><a href=\"/tasks/\">Tasks</a> &gt; <a href=\"/tasks/#category=Read\">Read</a></nav>\n<h1>How do I read a CSV file?</h1>\n");
    try has(html, "<p>Call <code>komira.read_csv(path)</code>; to group it, see <a href=\"/tasks/group-by-column-and-sum/\">grouping</a>.</p>\n");
    try has(html, "<div class=\"code\"><button type=\"button\" data-copy>Copy</button><pre><code class=\"language-python\">import komira\nimport komira.pl as kpl\n");
    try has(html, "<p>Output:</p>\n<div class=\"code\"><button type=\"button\" data-copy>Copy</button><pre><code class=\"language-text\">[{&#39;a&#39;: 1}]\n</code></pre></div>\n" ++
        "<p>Run on Linux x86_64 and macOS arm64 by the build of this page.</p>\n");
    try has(html, "<p class=\"uses\">Uses: " ++
        "<a href=\"/reference/api/session.html#komira.Session\"><code>komira.Session</code></a>, " ++
        "<a href=\"/reference/api/session.html#komira.Session.sql\"><code>komira.Session.sql</code></a>, " ++
        "<a href=\"/reference/api/pl.html#komira.pl.scan_csv\"><code>komira.pl.scan_csv</code></a>, " ++
        "<a href=\"/reference/api/io.html#komira.read_csv\"><code>komira.read_csv</code></a></p>\n");
    try has(html, "<div class=\"code\"><pre><code class=\"language-python\">df.head()\n</code></pre></div>\n");
    try has(html, "<nav class=\"toc\" aria-label=\"On this page\"><ol>\n<li><a href=\"#notes\">Notes</a></li>\n<li><a href=\"#related\">Related</a></li>\n</ol></nav>\n<h2 id=\"notes\">Notes</h2>\n");
    try has(html, "<li>A <strong>strong</strong> word, <em>emphasis</em>, <em>more</em> and a <a href=\"https://example.test/x?a=1&amp;b=2\">link</a>.</li>\n<li>A second item\nthat continues.</li>\n");
    try has(html, "<ol>\n<li><a href=\"/tasks/group-by-column-and-sum/#notes\">How do I group?</a></li>\n<li>A task with no page yet</li>\n</ol>\n");
    try t.expectEqual(@as(usize, 2), std.mem.count(u8, html, "data-copy"));
}

test "a task page's Markdown twin has the included bytes, the note, the uses and the notes" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try fixture.built(a, fixture.input());
    const md = fixture.fileOf(r, "tasks/read-csv-file/index.md");
    try t.expect(std.mem.startsWith(u8, md, "[Tasks](/tasks/) > [Read](/tasks/#category=Read)\n\n# How do I read a CSV file?\n\n" ++
        "Call `komira.read_csv(path)`; to group it, see [grouping](/tasks/group-by-column-and-sum/).\n\n```python\n" ++ fixture.READ_CSV_EXAMPLE ++ "```\n\nOutput:\n\n```text\n[{'a': 1}]\n```\n\n"));
    try has(md, "Run on Linux x86_64 and macOS arm64 by the build of this page.\n\nUses: [`komira.Session`](/reference/api/session.html#komira.Session), [`komira.Session.sql`](/reference/api/session.html#komira.Session.sql), " ++
        "[`komira.pl.scan_csv`](/reference/api/pl.html#komira.pl.scan_csv), [`komira.read_csv`](/reference/api/io.html#komira.read_csv)\n\n```python\ndf.head()\n```\n\n");
    try has(md, "## Notes\n\n- A **strong** word, *emphasis*, *more* and a [link](https://example.test/x?a=1&b=2).\n- A second item\n  that continues.\n\n" ++
        "## Related\n\n1. [How do I group?](/tasks/group-by-column-and-sum/#notes)\n2. A task with no page yet\n");
    try t.expect(std.mem.endsWith(u8, md, "2. A task with no page yet\n"));
}

test "a task page with no names in its example has no uses line, and one section has no table of contents" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try fixture.built(a, fixture.input());
    const html = fixture.fileOf(r, "tasks/group-by-column-and-sum/index.html");
    try t.expect(!std.mem.containsAtLeast(u8, html, 1, "class=\"uses\""));
    try t.expect(!std.mem.containsAtLeast(u8, html, 1, "class=\"toc\""));
    try has(html, "<meta name=\"description\" content=\"Group with SQL.\">");
    try has(html, "<nav class=\"crumbs\" aria-label=\"Breadcrumb\"><a href=\"/tasks/\">Tasks</a> &gt; <a href=\"/tasks/#category=Aggregate\">Aggregate</a></nav>\n");
    try has(html, "<pre><code class=\"language-text\">1\n</code></pre></div>\n<p>Run on Linux x86_64 and macOS arm64 by the build of this page.</p>\n");
    const md = fixture.fileOf(r, "tasks/group-by-column-and-sum/index.md");
    try t.expect(!std.mem.containsAtLeast(u8, md, 1, "Uses:"));
}

test "a task page whose first block is not a paragraph has the question as its description" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tasks = try a.dupe(site.TaskDir, &fixture.TASKS);
    tasks[2].files = &.{
        .{ .name = "example.py", .data = "print(2)\n" },
        .{ .name = "expected_output.txt", .data = "2\n" },
        .{ .name = "page.md", .data = "# How do I write a table to a CSV file?\n\n<!-- include example.py -->\n```python\n```\n\n## One\n\n## One\n" },
    };
    var in = fixture.input();
    in.tasks = tasks;
    const r = try fixture.built(a, in);
    const html = fixture.fileOf(r, "tasks/write-table-csv-file/index.html");
    try has(html, "<meta name=\"description\" content=\"How do I write a table to a CSV file?\">");
    try has(html, "<li><a href=\"#one\">One</a></li>\n<li><a href=\"#one-2\">One</a></li>\n");
}

test "the releases page is the changelog" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try fixture.built(a, fixture.input());
    const html = fixture.fileOf(r, "releases/index.html");
    try has(html, "<title>Releases - komira</title>");
    try has(html, "<h1>Changelog</h1>\n<h2 id=\"0-1-2\">0.1.2</h2>\n<ul>\n<li><strong>A change.</strong> Text with <code>code</code>.</li>\n</ul>\n");
    try has(html, "<a href=\"/releases/\" aria-current=\"page\">Releases</a>");
    try t.expectEqualStrings("# Changelog\n\n## 0.1.2\n\n- **A change.** Text with `code`.\n", fixture.fileOf(r, "releases/index.md"));
}

test "every page has the five navigation items and the search input the script wires" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try fixture.built(a, fixture.input());
    const html = fixture.fileOf(r, "index.html");
    try has(html, "<nav aria-label=\"Main\"><a href=\"/install/\">Install</a><a href=\"/tasks/\">Tasks</a><a href=\"/reference/\">Reference</a><a href=\"/releases/\">Releases</a><a href=\"https://github.com/komira-ai/komira\">GitHub</a></nav>");
    try has(html, "<input type=\"search\" data-search placeholder=\"Search\" aria-label=\"Search tasks and reference\" autocomplete=\"off\"><ul class=\"results\" data-search-results hidden></ul>");
    try has(html, "<link rel=\"stylesheet\" href=\"/site.css\">");
    try has(html, "<script src=\"/site.js\" defer></script>");
    try has(html, "<a href=\"/index.md\">This page as Markdown</a>");
}
