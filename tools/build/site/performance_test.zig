//! The performance page: the method, the machine and versions, a table per
//! task, the command; and the page when no run is recorded.

const std = @import("std");
const fixture = @import("fixture.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;
const has = fixture.has;

test "the performance page has the method, then the machine and versions of the run, then a table per task with the three libraries" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    const html = fixture.fileOf(r, "performance/index.html");
    try has(html, "<title>Performance - komira</title>");
    try has(html, "<link rel=\"canonical\" href=\"https://example.test/performance/\">");
    try has(html, "<a href=\"/performance/\" aria-current=\"page\">Performance</a>");
    try has(html, "<h1>Performance</h1>\n<p>Each task runs five times over the same input.</p>\n<h2 id=\"results\">Results</h2>\n<ul>\n");
    try has(html, "<li>Machine: Test CPU, 8 cores, 32 GiB of memory, Linux 6.1</li>\n");
    try has(html, "<li>Versions: CPython 3.12.1, komira 0.1.2, pandas 3.0.6, polars 1.44.2</li>\n");
    try has(html, "<li>Input: 1000000 rows, made by the benchmark</li>\n<li>Date: 2026-11-29</li>\n</ul>\n");
    try has(html, "<h3 id=\"read-a-csv-file\">Read a CSV file</h3>\n<div class=\"table\"><table>\n<thead><tr><th>Library</th><th>Median ms</th><th>Min ms</th><th>Max ms</th><th>Runs</th></tr></thead>\n<tbody>\n" ++
        "<tr><td>komira</td><td>1.5</td><td>1.0</td><td>2.0</td><td>5</td></tr>\n<tr><td>pandas</td><td>3.5</td><td>3.0</td><td>4.0</td><td>5</td></tr>\n<tr><td>polars</td><td>2.5</td><td>2.0</td><td>3.0</td><td>5</td></tr>\n</tbody>\n</table></div>\n");
    try has(html, "<h3 id=\"filter-rows\">Filter rows</h3>\n");
    try has(html, "<h3 id=\"group-by-a-column-and-sum-another\">Group by a column and sum another</h3>\n");
    try has(html, "<h3 id=\"join-two-tables-on-a-key\">Join two tables on a key</h3>\n");
    try has(html, "<h3 id=\"write-a-parquet-file\">Write a Parquet file</h3>\n");
    try t.expectEqual(@as(usize, 5), std.mem.count(u8, html, "<table>"));
}

test "the performance page ends with the command that runs the benchmark again, with a copy button" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    try has(fixture.fileOf(r, "performance/index.html"), "<h2 id=\"run-it-again\">Run it again</h2>\n<div class=\"code\"><button type=\"button\" data-copy>Copy</button><pre><code class=\"language-sh\">./buck2 build //python/bench/site_compare:run --show-output\n</code></pre></div>\n</main>");
    try has(fixture.fileOf(r, "performance/index.md"), "## Run it again\n\n```sh\n./buck2 build //python/bench/site_compare:run --show-output\n```\n");
}

test "the performance page's Markdown twin holds the method, the machine and the tables" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    const md = fixture.fileOf(r, "performance/index.md");
    try t.expect(std.mem.startsWith(u8, md, "# Performance\n\nEach task runs five times over the same input.\n\n## Results\n\n- Machine: Test CPU, 8 cores, 32 GiB of memory, Linux 6.1\n"));
    try has(md, "### Filter rows\n\n| Library | Median ms | Min ms | Max ms | Runs |\n| --- | --- | --- | --- | --- |\n| komira | 1.5 | 1.0 | 2.0 | 5 |\n| pandas | 3.5 | 3.0 | 4.0 | 5 |\n| polars | 2.5 | 2.0 | 3.0 | 5 |\n");
}

test "with no results the page says no run is recorded, shows no table and no numbers, and still has the method and the command" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    var in = fixture.input();
    in.results = null;
    const r = try fixture.built(arena.allocator(), in);
    const html = fixture.fileOf(r, "performance/index.html");
    try has(html, "<h2 id=\"results\">Results</h2>\n<p>No run is recorded yet, so no numbers are shown.</p>\n<h2 id=\"run-it-again\">Run it again</h2>\n");
    try has(html, "<p>Each task runs five times over the same input.</p>");
    try has(html, "./buck2 build //python/bench/site_compare:run --show-output");
    try t.expect(!std.mem.containsAtLeast(u8, html, 1, "<table>"));
    try t.expect(!std.mem.containsAtLeast(u8, html, 1, "Machine:"));
}

test "a performance.md that does not start with a heading is refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const site = @import("site.zig");
    var in = fixture.input();
    in.performance = "Just text.\n";
    var r = try site.build(a, in);
    try t.expectEqual(@as(usize, 1), r.refusals.len);
    try t.expectEqualStrings("performance.md:1: the first block is not a # heading, the title of the page", r.refusals[0]);
    in.performance = "";
    r = try site.build(a, in);
    try t.expectEqualStrings("performance.md:1: the first block is not a # heading, the title of the page", r.refusals[0]);
    in.performance = "# Performance\n\n<b>x</b>\n";
    r = try site.build(a, in);
    try t.expectEqualStrings("performance.md:3: raw HTML is outside the Markdown subset", r.refusals[0]);
}
